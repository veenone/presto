#!/bin/bash
# PRESTO container entrypoint.
#   web        migrate, load first-run data, start gunicorn (default)
#   scheduler  Redmine polling loop (python manage.py sync_redmine --loop)
#   manage ... run any Django management command
#   anything else is executed as given (e.g. "bash", "pytest")
set -euo pipefail
cd /app

DATA_DIR="${MEDIA_ROOT:-/app/data}"
mkdir -p "$DATA_DIR"

# A stable secret key without configuration: generated once, kept on the data volume.
if [ -z "${DJANGO_SECRET_KEY:-}" ]; then
    KEY_FILE="$DATA_DIR/.django_secret_key"
    if [ ! -s "$KEY_FILE" ]; then
        python -c "import secrets; print(secrets.token_urlsafe(50))" > "$KEY_FILE"
        chmod 600 "$KEY_FILE"
        echo "Generated DJANGO_SECRET_KEY in $KEY_FILE"
    fi
    DJANGO_SECRET_KEY="$(cat "$KEY_FILE")"
    export DJANGO_SECRET_KEY
fi

case "${1:-web}" in
    web)
        shift || true
        # --fake-initial adopts an existing v3 database (tables already present); no-op on a fresh one.
        python manage.py migrate --noinput --fake-initial
        python manage.py seed
        GUNICORN_ARGS=(
            presto.wsgi:application
            --bind "0.0.0.0:${PORT:-8000}"
            --workers "${WEB_WORKERS:-3}"
            --threads "${WEB_THREADS:-4}"
            --timeout "${WEB_TIMEOUT:-180}"
            --access-logfile -
            --error-logfile -
            --forwarded-allow-ips "${FORWARDED_ALLOW_IPS:-*}"
        )
        # Direct TLS (decision D3): set both to serve HTTPS without nginx.
        if [ -n "${SSL_CERTFILE:-}" ] && [ -n "${SSL_KEYFILE:-}" ]; then
            GUNICORN_ARGS+=(--certfile "$SSL_CERTFILE" --keyfile "$SSL_KEYFILE")
        fi
        echo "Starting PRESTO ${APP_VERSION:-} on port ${PORT:-8000}"
        exec gunicorn "${GUNICORN_ARGS[@]}" "$@"
        ;;
    scheduler)
        shift || true
        # Wait until the web container has applied migrations.
        for _ in $(seq 1 60); do
            python manage.py migrate --check >/dev/null 2>&1 && break
            sleep 5
        done
        exec python manage.py sync_redmine --loop "$@"
        ;;
    manage)
        shift
        exec python manage.py "$@"
        ;;
    *)
        exec "$@"
        ;;
esac
