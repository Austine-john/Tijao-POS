# Tijao POS: deployment guide

How the backend is built, deployed and operated in production, and how to recover it.
It contains **no secrets**. Names of secrets and settings are listed; their values live
in GitHub (Actions secrets) and on the server (`/opt/tijao-pos/.env`).

## 1. Architecture

```
Staff browser
   |  https://<project>.vercel.app/pos
   v
Vercel  (React SPA, repo: Tijao-POS-frontend)
   |  rewrites /api/*, /files/*, /private/*  ->  https://api.13-140-164-68.sslip.io
   v
VPS (Contabo, Ubuntu 24.04)  /opt/tijao-pos
   Caddy :80/:443  (automatic Let's Encrypt TLS)
     |-- /api /files /private /assets  -> backend:8000          (public)
     |-- /app /login /update-password /desk  -> backend:8000    (only ADMIN_IPS)
     `-- everything else                -> 404
   backend (gunicorn)  queue (worker)  scheduler
   db (MariaDB 10.6)   redis-cache     redis-queue
   monitoring: prometheus, grafana, alertmanager, blackbox, node/cadvisor/mysqld exporters
```

| Part | Where it lives |
|---|---|
| Backend code and deploy files | GitHub repo `Austine-john/Tijao-POS` (the `tijao_pos` Frappe app) |
| Frontend code | GitHub repo `Austine-john/Tijao-POS-frontend`, deployed by Vercel's Git integration |
| Backend image | `ghcr.io/austine-john/tijao-pos-backend` (GitHub Container Registry) |
| Production server | VPS at `13.140.164.68`, stack in `/opt/tijao-pos` |
| API hostname | `api.13-140-164-68.sslip.io` (free wildcard DNS that resolves to the IP in the name) |

The image is Frappe 15 + ERPNext 15 + `tijao_pos` (see `Dockerfile`). One image runs as
several services (gunicorn, worker, scheduler). The frontend is **not** in that image.

## 2. Repository files that matter

| File | Purpose |
|---|---|
| `Dockerfile` | Builds the backend image on `frappe/erpnext:v15` |
| `.github/workflows/ci.yml` | Test, build and push image, deploy |
| `deploy/compose.yaml` | Production stack (copied to `/opt/tijao-pos` on every deploy) |
| `deploy/Caddyfile` | TLS, routing, admin-IP rule |
| `deploy/monitoring/` | Optional Prometheus/Grafana/Alertmanager stack |
| `tijao_pos/setup/install.py` | `bootstrap` (POS settings) and `import_from_path` (products) |

The root `compose.yaml` of the monorepo is an all-in-one stack for local Docker use (with
the frontend in nginx). It is **not** what production runs.

## 3. CI/CD

Workflow "Backend CI/CD" (`.github/workflows/ci.yml`):

| Event | test | image | deploy |
|---|---|---|---|
| Pull request | yes | built, **not pushed** | no |
| Push/merge to `main` | yes | built and pushed (`latest`, `sha-<commit>`) | **yes** |
| Tag `v*` | yes | built and pushed (version tag) | no |

The deploy job (environment `POS-tijao`) does this over SSH:
1. Copies `deploy/compose.yaml`, `deploy/Caddyfile`, `deploy/monitoring/` to `/opt/tijao-pos`.
2. Runs `docker login ghcr.io` with the pull token.
3. `docker compose -f compose.yaml -f monitoring/compose.yaml pull` then `up -d --remove-orphans`.
4. Prunes old images.

Every merge to `main` rebuilds and redeploys, including docs-only changes. The backend,
queue and scheduler restart for a few seconds. `create-site` runs `bench migrate` on
each deploy, so doctype changes and patches apply automatically.

### GitHub Actions secrets

Create these under **Settings > Secrets and variables > Actions > Secrets** (repository
secrets, or environment secrets in `POS-tijao`). They must be **Secrets**, not Variables:
the workflow reads `secrets.*`, and Variables are visible in plain text.

| Secret | Value |
|---|---|
| `VPS_HOST` | server IP |
| `VPS_USER` | `root` |
| `VPS_SSH_KEY` | private key of a **passphrase-free** deploy key (public half in the server's `authorized_keys`) |
| `VPS_KNOWN_HOSTS` | one line from `ssh-keyscan -t ed25519 <ip>`: `<ip> ssh-ed25519 AAAA...` |
| `GHCR_PULL_TOKEN` | personal access token (classic) with only `read:packages` |

Names must match exactly (a missing "S" in `VPS_KNOWN_HOSTS` once caused a blank value).
Never put secret values in Variables or in the repo: the repository is public.

## 4. Server layout

| Path | Contents |
|---|---|
| `/opt/tijao-pos/compose.yaml`, `Caddyfile`, `monitoring/` | Written by CI. Do not hand-edit; changes are overwritten on the next deploy |
| `/opt/tijao-pos/.env` | Server-only settings (below). Mode 600 |
| `/var/backups/tijao/` | Nightly backups (see section 7) |
| `/usr/local/bin/tijao-backup.sh` | The backup script, run by root's cron at 02:30 |

`.env` keys: `API_DOMAIN`, `SITE_NAME` (`tijao.local`), `DB_ROOT_PASSWORD`,
`ADMIN_PASSWORD`, `GHCR_OWNER`, `IMAGE_TAG` (`latest`), `GRAFANA_ADMIN_PASSWORD`,
`EXPORTER_DB_PASSWORD`, `ADMIN_IPS`.

Docker volumes (all state lives here): `db-data`, `redis-queue-data`, `sites` (site files,
uploads, config), `logs`, `caddy-data` (TLS certificates), plus the monitoring volumes.

Firewall (UFW): only 22, 80 and 443 are open. Grafana listens on `127.0.0.1:3000`.

## 5. First-time setup (from a blank server)

1. **DNS/hostname.** Pick `API_DOMAIN`. For a bare IP use `api.<ip-with-dashes>.sslip.io`.
2. **Server.** Ubuntu 24.04. Install Docker (`curl -fsSL https://get.docker.com | sh`).
   Firewall: `ufw allow OpenSSH && ufw allow 80 && ufw allow 443 && ufw enable`.
3. **Deploy key.** `ssh-keygen -t ed25519 -N "" -f github_actions` and append the `.pub`
   to `/root/.ssh/authorized_keys`. Test: `ssh -i github_actions root@<ip> true`.
4. **GitHub secrets** from section 3.
5. **`/opt/tijao-pos/.env`** with the keys listed above (generate passwords with
   `openssl rand -hex 16`). `ADMIN_IPS` is the public IP(s) allowed to open the Frappe desk.
6. **Run the pipeline** by merging to `main`. The first run creates the site
   (`bench new-site`, installs ERPNext and `tijao_pos`).
7. **ERPNext company.** Finish the setup wizard (company, chart of accounts, KES,
   `Africa/Nairobi`). Then bootstrap the POS:
   ```
   cd /opt/tijao-pos
   docker compose exec backend bench --site tijao.local execute tijao_pos.setup.install.bootstrap
   ```
   It is idempotent and only fills blank settings (warehouse, price lists, Cash and M-Pesa
   modes of payment, POS Profile, walk-in customer, opening-stock account).
8. **Backups.** Install `tijao-backup.sh` (section 7) and the cron line.
9. **Enable the scheduler** (`new-site` leaves it off):
   `docker compose exec backend bench --site tijao.local enable-scheduler`.
10. **Frontend.** In the frontend repo's `vercel.json`, point the three rewrites
    (`/api`, `/files`, `/private`) at `https://<API_DOMAIN>`, merge to `main`, and let
    Vercel deploy. Turn off *Vercel Authentication* (Deployment Protection) for the
    production URL if staff must reach it without a Vercel login.

## 6. Everyday operations

Run these on the server in `/opt/tijao-pos`. Shortcut: `alias dc='docker compose -f compose.yaml -f monitoring/compose.yaml'`.

| Task | Command |
|---|---|
| Status | `dc ps` |
| Logs | `dc logs -f backend` (also `caddy`, `queue`, `scheduler`, `db`) |
| Health check | `curl https://<API_DOMAIN>/api/method/ping` returns `{"message":"pong"}` |
| Run migrate by hand | `dc exec backend bench --site tijao.local migrate` |
| Frappe shell | `dc exec backend bench --site tijao.local console` |
| Scheduler/worker health | `dc exec backend bench --site tijao.local doctor` |
| Restart a service | `dc restart backend` |
| Change admin password | `dc exec backend bench --site tijao.local set-admin-password '<new>'` |

### Deploying a change
Open a PR, wait for the `test` and `image` checks, merge to `main`. CI does the rest.
Check the run on GitHub Actions, then `ping` the API.

### Rolling back
Every build is tagged `sha-<commit>`.
1. In `/opt/tijao-pos/.env` set `IMAGE_TAG=sha-<last good commit>`.
2. `dc up -d`.
3. Revert the bad commit on `main`, then set `IMAGE_TAG=latest` again, or the next deploy
   keeps running the pinned tag.
Database migrations that already ran are **not** undone: restore a backup if a migration
was destructive.

### Admin desk (`/app`)
Reachable only from the IPs in `ADMIN_IPS`; everyone else gets a blank 404. Login:
`https://<API_DOMAIN>/login` as `Administrator`. If your IP changes:
```
cd /opt/tijao-pos
sed -i 's/^ADMIN_IPS=.*/ADMIN_IPS=<ip1> <ip2>/' .env
docker compose -f compose.yaml -f monitoring/compose.yaml up -d --no-deps caddy
```
To close the desk entirely set `ADMIN_IPS=127.0.0.1`.
Cashier/Owner users should hold only `Tijao Cashier` / `Tijao Owner` (no desk roles).

### Users
Create users in the desk (`/app/user`) and give them only `Tijao Cashier` and/or
`Tijao Owner`. Staff sign in through the POS app on Vercel, not the desk.

### Products
Fill the Excel master-data template, copy it into the container, dry-run, then import:
```
docker compose exec -T backend sh -c 'cat > /tmp/items.xlsx' < items.xlsx
docker compose exec backend bench --site tijao.local execute \
  tijao_pos.setup.install.import_from_path \
  --kwargs '{"path":"/tmp/items.xlsx","dry_run":1}'
# if errors == [], repeat with "dry_run":0
```
The dry run writes nothing. A real import is idempotent; opening stock is posted only for
items with no stock history, as a Stock Reconciliation against the opening-stock account.

### Monitoring
Grafana is not public. Tunnel to it: `ssh -L 3000:localhost:3000 <server>` then open
`http://localhost:3000` (user `admin`, password `GRAFANA_ADMIN_PASSWORD`). Alert rules are in
`deploy/monitoring/alerts.yml` (app down/slow, 5xx rate, DB down/connections/slow queries,
disk, memory, restarting containers). Alertmanager's receiver is `none`: set an email,
Telegram or Slack receiver in `alertmanager.yml` to actually be notified.

## 7. Backups and restore

`/usr/local/bin/tijao-backup.sh` (cron `30 2 * * *`, log `/var/log/tijao-backup.log`):
runs `bench backup --with-files`, copies the result from the container to
`/var/backups/tijao/`, prunes container copies older than 3 days and host copies older
than 14 days.

**These backups sit on the same disk as the data.** Copy `/var/backups/tijao/` off the
server (object storage, `rsync` to another machine) so a disk loss does not lose both.

Restore (stop traffic first):
```
cd /opt/tijao-pos
docker compose cp /var/backups/tijao/<stamp>-tijao_local-database.sql.gz backend:/tmp/
docker compose cp /var/backups/tijao/<stamp>-tijao_local-files.tar backend:/tmp/
docker compose cp /var/backups/tijao/<stamp>-tijao_local-private-files.tar backend:/tmp/
docker compose exec backend bench --site tijao.local restore \
  /tmp/<stamp>-tijao_local-database.sql.gz \
  --with-public-files /tmp/<stamp>-tijao_local-files.tar \
  --with-private-files /tmp/<stamp>-tijao_local-private-files.tar \
  --db-root-password "$DB_ROOT_PASSWORD"
```
Test a restore on a spare machine at least once; an untested backup is a hope.

## 8. Known issues we hit (and why the files look the way they do)

| Symptom | Cause | Fix in the repo |
|---|---|---|
| `db` restarts: "unknown option --skip-innodb-read-only-compatibility" | flag is not valid on MariaDB 10.6 | removed from compose |
| configurator: `No module named 'erpnexttijao_pos'` | `apps.txt` had no trailing newline before the app name | Dockerfile and configurator use `printf '\n...'` |
| Login/desk unstyled, assets and `/files` 404 | gunicorn (`frappe.app:application`) never serves `/assets` or `/files`; only `bench serve` does | `backend` starts gunicorn with `frappe.app:application_with_statics()` |
| Deploy: `docker compose $F` "no such file" | root's login shell on the VPS is zsh, which does not word-split `$F` | explicit `-f` flags, no variable |
| Deploy: ssh usage error / host key failed / permission denied | empty or misnamed secrets, wrong key, `VPS_KNOWN_HOSTS` missing | secret table in section 3 |
| `pull` says "not found" for the image | package private and the server's registry login missing or lacking `read:packages` | CI logs the server in each deploy |
| `/app` or `/login` returns 404 for you | your public IP changed, so you are no longer in `ADMIN_IPS` | update `ADMIN_IPS` (section 6) |

## 9. Security checklist

- [ ] Disable SSH password login (`PasswordAuthentication no`) once key login is confirmed.
- [ ] Rotate any password or token that was ever pasted into a chat, issue or screenshot.
- [ ] Keep `GHCR_PULL_TOKEN` to `read:packages` only, with an expiry; renew before it lapses.
- [ ] Deploy key has no passphrase by design: keep it only in the GitHub secret, scope it to this server.
- [ ] Copy backups off the server (section 7).
- [ ] Keep `ADMIN_IPS` short; set it to `127.0.0.1` when not onboarding.
- [ ] Consider a real domain (instead of sslip.io) so the API hostname is under your control.
- [ ] Turn on Vercel's protection only if you want staff to hit a Vercel login first.

## 10. Not built yet / limits

- **M-Pesa:** manual only (the cashier keys the confirmation code). Daraja STK Push/C2B is
  not implemented.
- **No websocket service** in the production stack (realtime/socket.io events are off).
- **Single server, single shop.** No failover. Kubernetes tools such as Rancher do not
  manage Compose stacks and would need a rewrite of this stack; they only pay off with
  several servers or shops. A lightweight UI such as Portainer can manage Compose directly
  (bind it to `127.0.0.1` and tunnel, since it is effectively root on the host).
- **The opening-stock account** (`Temporary Opening - <abbr>`) still needs to be closed
  against a real equity account by your accountant.
