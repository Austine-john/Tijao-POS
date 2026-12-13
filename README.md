# Tijao POS

Point-of-sale and inventory management for a single-outlet retail shop. A [Frappe](https://frappeframework.com) / [ERPNext](https://erpnext.com) v15 custom app that provides the backend for the Tijao POS touch-screen register: selling, receiving stock, stock counts, cash-drawer shifts, reporting and master-data import.

Shop staff never use the ERPNext desk — they use the companion React frontend (repo `Tijao-POS-frontend`, see `frontend/README.md`), which calls this app over `/api/method/tijao_pos.api.*`.

## Requirements

- Frappe Bench v15 / ERPNext v15 (installed and managed by `bench`)
- Python 3.10+

## Installation

```bash
bench get-app <this-repo-url> --branch develop
bench --site <site> install-app tijao_pos
```

`after_install` creates the `Tijao Cashier` and `Tijao Owner` roles and bootstraps defaults.

## Bootstrap & configuration

All configuration lives in the **Tijao POS Settings** single DocType (company, warehouse, POS Profile, walk-in customer, default supplier, price lists, modes of payment, low-stock thresholds, receipt header/footer). Nothing is hardcoded.

```bash
# Idempotent: only fills blank settings, never overrides what an owner changed.
bench --site <site> execute tijao_pos.setup.install.bootstrap

# Master-data import from the command line (dry run first):
bench --site <site> execute tijao_pos.setup.install.import_from_path \
    --kwargs "{'path': '/path/master_data.xlsx', 'dry_run': 1}"
```

## Architecture

Layered so each concern has exactly one home:

```
api/         thin @frappe.whitelist endpoints: role gate + parse/validate input only
  ▼
services/    business logic per domain
  ▼
ERPNext doctypes
utils/       settings, permissions, errors, elevate, pure line/UOM maths, template parsing
setup/       install hooks, bootstrap, CLI import
```

Rules: `api/` never touches documents directly; `services/` never check roles (the API gate is the single security boundary); services write with `ignore_permissions=True` inside `@writes_as_system`.

### Modules

| Area | Modules | Notes |
|---|---|---|
| `api/` | `auth`, `catalog`, `sales`, `stock`, `shift`, `dashboard` | Whitelisted HTTP endpoints |
| `services/` | `catalog_service`, `sales_service`, `stock_service`, `count_service`, `shift_service`, `report_service`, `import_service` | Business logic |
| `utils/` | `settings`, `permissions`, `errors`, `elevate`, `lines`, `template` | `lines`/`template` are frappe-free (pure pytest) |
| `setup/install.py` | `after_install`, `after_migrate`, `bootstrap`, `import_from_path` | Idempotent bootstrap |

## Roles

- `Tijao Cashier` — sell, view products/stock/recent sales, count stock, run shifts.
- `Tijao Owner` — everything, plus receive stock, approve/reject counts, void, reports, import, settings.
- Both roles have `desk_access = 0`.

## Data model

Custom DocTypes: `Tijao POS Settings` (Single), `Tijao Shift` (cash-drawer shift), `Tijao Shift Payout` (child table).

Custom fields (via fixtures — ERPNext core is never edited): `Sales Invoice.tijao_client_ref` (unique idempotency key) and `Sales Invoice.tijao_shift`; `Stock Reconciliation` count-workflow fields (`tijao_status`, `tijao_reason`, `tijao_notes`, `tijao_counted_at`, `tijao_approved_by`, `tijao_review_note`); `Stock Reconciliation Item.tijao_counted_qty` / `tijao_system_qty`.

## API

Base URL: `/api/method/tijao_pos.api.<module>.<fn>`

| Module | Endpoints |
|---|---|
| `auth` | `me` |
| `catalog` | `get_products`, `import_master_data` |
| `sales` | `make_sale`, `recent_sales`, `get_sale`, `void_sale` |
| `stock` | `get_stock_levels`, `receive_stock`, `get_buying_prices`, `save_stock_count`, `list_stock_counts`, `get_stock_count`, `approve_stock_count`, `reject_stock_count` |
| `shift` | `current`, `open_shift`, `add_payout`, `close_shift`, `list_shifts`, `get_shift`, `review_shift` |
| `dashboard` | `get_summary` |

Every endpoint returns a short plain-English error (never a traceback); failed calls roll back to a savepoint. Sales are idempotent via `client_ref`.

## Master data import

Excel template: `tijao_pos/public/templates/tijao_master_data_template.xlsx` (sheets `UOMs` and `Items`). The import validates every row and reports all errors before writing; a dry run writes nothing; a real import is idempotent (posts opening stock only for items with no stock history). Alternate headers are supported via a column-mapping layer.

## Testing

```bash
# Pure unit tests (no site needed):
cd backend/frappe-bench
env/bin/python -m pytest apps/tijao_pos/tests/unit

# Integration tests (FrappeTestCase) — test site only:
bench --site <test_site> set-config allow_tests true
bench --site <test_site> run-tests --app tijao_pos
```

Never run the integration suite on a live site (Frappe's `before_tests` deletes Item Prices).

## Conventions

- Python: type hints, small functions, no business logic in `api/`.
- Extend ERPNext only through this app (custom fields via fixtures); never edit core.
- Lint/format with `pre-commit` (ruff, eslint, prettier, pyupgrade).

## License

MIT
