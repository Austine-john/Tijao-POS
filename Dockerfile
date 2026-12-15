# syntax=docker/dockerfile:1
# Tijao POS backend: Frappe v15 + ERPNext v15 + the tijao_pos app.
# One image, run as several services (gunicorn, socketio, workers, scheduler) by compose.
# The React frontend is NOT in here; it has its own image (Tijao-POS/frontend).
ARG ERPNEXT_VERSION=v15
FROM frappe/erpnext:${ERPNEXT_VERSION}

USER frappe
WORKDIR /home/frappe/frappe-bench
COPY --chown=frappe:frappe . apps/tijao_pos
RUN env/bin/pip install --no-cache-dir -e apps/tijao_pos \
 && (grep -qx tijao_pos sites/apps.txt || printf '\ntijao_pos\n' >> sites/apps.txt) \
 && mkdir -p sites/assets \
 && ln -sfn ../apps/tijao_pos/tijao_pos/public sites/assets/tijao_pos
