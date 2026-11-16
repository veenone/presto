# Deploying PRESTO v4

One Docker image runs everything. nginx terminates TLS in front of it.

```mermaid
flowchart LR
    U[Browser / API client] -- "https :8445 (main)\nhttps :8000 (API, v3 port)\nhttps :8444 → 301 :8445" --> N[nginx]
    N -- "http :8000\nHost + X-Forwarded-Proto" --> W["app (web)\ngunicorn + WhiteNoise"]
    S["scheduler\nsync_redmine --loop"] --> D
    W --> D[("app_data volume\nestimation.db · uploads\nattachments · .django_secret_key")]
    W -. "DB_URL (optional)" .-> M[(MySQL 8)]
    S -.-> M
```

| Container | Image | Command | Purpose |
|-----------|-------|---------|---------|
| `app` | `presto` | `web` | Applies migrations, loads first-run data, runs gunicorn on port 8000 |
| `scheduler` | `presto` | `scheduler` | Redmine polling loop (replaces the v3 in-process scheduler); idles when Redmine is disabled |
| `nginx` | `nginx:1.27` | — | TLS on 8445 / 8000, redirect from 8444 |
| `mysql` | `mysql:8.0` | — | Optional (`--profile mysql`) |

## 1. Build

```bash
docker build -t presto .                                    # corporate base image and PyPI mirror (defaults)
docker build -t presto \
  --build-arg BASE_IMAGE=python:3.12-slim \
  --build-arg PIP_INDEX_URL=https://pypi.org/simple \
  --build-arg PIP_TRUSTED_HOST= \
  --build-arg BUILD_DEPS= .                                 # outside the corporate network
```

| Build arg | Default | Purpose |
|-----------|---------|---------|
| `BASE_IMAGE` | corporate Python 3.12 image | Any Debian-based Python ≥ 3.12 image |
| `PIP_INDEX_URL`, `PIP_TRUSTED_HOST` | corporate Nexus | Package index |
| `BUILD_DEPS` | `gcc libffi-dev` | apt packages for source builds; all current dependencies ship wheels, so `""` skips apt |
| `APP_VERSION` | empty (→ `4.0.0.dev0`) | Shown in the sidebar footer and `/api/healthcheck` |

The image contains the test dependencies so CI can run `pytest` inside it. Static files are collected at build time (hashed names, gzip/brotli) and served by WhiteNoise.

## 2. Run with compose

```bash
cat > .env <<'EOF'
ALLOWED_HOSTS=presto.example.com
CSRF_TRUSTED_ORIGINS=https://presto.example.com:8445,https://presto.example.com:8000
EOF
docker compose up -d                       # SQLite
docker compose --profile mysql up -d       # MySQL; also set DB_URL, see below
docker compose logs -f app
```

First start creates `admin` / `admin`. **Change the password immediately** (Admin → People), or set your own:

```bash
docker compose exec app entrypoint.sh manage create_admin --username admin --password '<new password>'
```

nginx expects `/data/certs/<name>.crt` and `.key` on the host (same files as v3; names are in `nginx.conf`).

## 3. Environment variables

### Application

| Variable | Default (image) | Notes |
|----------|-----------------|-------|
| `ALLOWED_HOSTS` | `localhost,127.0.0.1` | **Required.** Host names users type; `.example.com` allows subdomains |
| `CSRF_TRUSTED_ORIGINS` | none | **Required behind nginx.** Full origins with scheme and port |
| `DJANGO_SECRET_KEY` | generated | If unset, generated once into `/app/data/.django_secret_key`. Set it explicitly when several hosts share one database |
| `DB_URL` | `sqlite:////app/data/estimation.db` (compose) | MySQL: `mysql://user:pass@mysql:3306/estimation`; v3 form `mysql+pymysql://...` also accepted |
| `DB_PATH` | `/app/data/estimation.db` | SQLite file when `DB_URL` is unset |
| `SECURE_COOKIES` | `0` (compose: `1`) | `Secure` session/CSRF cookies; keep `1` behind HTTPS |
| `SECURE_HSTS_SECONDS` | `0` | e.g. `31536000` once HTTPS is permanent |
| `SECURE_SSL_REDIRECT` | `0` | Only for direct TLS without nginx |
| `SESSION_COOKIE_AGE` | `43200` | Web session lifetime (seconds) |
| `MEDIA_ROOT` | `/app/data` | Uploads and attachments live below it |
| `CACHE_DIR` | `/tmp/presto-cache` | File cache shared by the gunicorn workers |
| `APP_VERSION` | build arg | |
| `LOG_LEVEL` | `INFO` | |

JWT signing keys, LDAP, OIDC, SMTP, Redmine, Jira and Snipe-IT settings stay in the database (Admin → System / Integrations), as in v3.

### Container

| Variable | Default | Notes |
|----------|---------|-------|
| `PORT` | `8000` | gunicorn port |
| `WEB_WORKERS` / `WEB_THREADS` | `3` / `4` | gunicorn processes × threads |
| `WEB_TIMEOUT` | `180` | Seconds; large PDF/Excel reports |
| `FORWARDED_ALLOW_IPS` | `*` | Proxies trusted for `X-Forwarded-*` |
| `SSL_CERTFILE` / `SSL_KEYFILE` | none | Set both to serve HTTPS directly from gunicorn (no nginx) |
| `no_proxy`, `REQUESTS_CA_BUNDLE` | compose | Corporate proxy bypass and CA, kept from v3 |

## 4. Entrypoint commands

| Command | Does |
|---------|------|
| `web` (default) | `migrate --fake-initial` → `seed` → gunicorn |
| `scheduler` | Waits for migrations, then `sync_redmine --loop` |
| `manage <cmd> [args]` | Any management command, e.g. `manage check --deploy`, `manage create_admin` |
| anything else | Executed as given (`bash`, `pytest`) |

## 5. Data, backup and upgrade

Everything persistent is in the `app_data` volume (`/app/data`): the SQLite database, uploads, attachments and the generated secret key.

```bash
# Backup (consistent SQLite copy while running)
docker compose exec app python -c "import sqlite3; s=sqlite3.connect('/app/data/estimation.db'); d=sqlite3.connect('/app/data/backup.db'); s.backup(d)"
docker compose cp app:/app/data/backup.db ./estimation-$(date +%F).db

# Upgrade to a new image: migrations run on start
docker compose pull && docker compose up -d
```

### Carrying over a v3 database

The v4 models use the v3 tables, so a v3 `estimation.db` (schema 24) is adopted in place:

1. Back up the v3 volume.
2. Point the v4 stack at the same volume (or copy `estimation.db` into the new one).
3. Start the stack. `migrate --fake-initial` marks the existing tables as migrated and adds only the new `theme_preference` column. Users, passwords (bcrypt) and JWT keys keep working.
4. Optional check: `docker compose exec app entrypoint.sh manage check_v3_compat`.

## 6. TLS options

| Option | How |
|--------|-----|
| nginx (default) | Certificates in `/data/certs`; nginx forwards `Host` (with port) and `X-Forwarded-Proto: https` |
| Direct | Run only `app` with `SSL_CERTFILE`/`SSL_KEYFILE` mounted, `SECURE_COOKIES=1`, optionally `SECURE_SSL_REDIRECT=1` |

## 7. Production checks

CI runs both inside the built image (see `Jenkinsfile`):

```bash
docker run --rm --entrypoint sh presto:test -lc 'cd /app && python -m pytest -q'
docker run --rm -e DJANGO_SECRET_KEY=<50+ chars> -e SECURE_COOKIES=1 -e ALLOWED_HOSTS=presto.ci \
  presto:test manage check --deploy --fail-level WARNING
```

Silenced on purpose: `security.W004` (HSTS, opt-in via `SECURE_HSTS_SECONDS`), `security.W008` (HTTPS redirect, done by nginx), and on MySQL `mysql.W003` / `models.W036` (reasons in `presto/settings.py`).

## 8. Troubleshooting

| Symptom | Cause / fix |
|---------|-------------|
| `400 Bad Request` on every page | Host not in `ALLOWED_HOSTS` |
| `403 CSRF verification failed` on sign-in | Origin (with port) missing from `CSRF_TRUSTED_ORIGINS`, or a proxy dropped the `Host` port |
| Signed out after every request | `SECURE_COOKIES=1` but the site is served over plain HTTP |
| Container `unhealthy` | `docker inspect --format '{{json .State.Health}}' <container>`; the check calls `/api/healthcheck` with the first `ALLOWED_HOSTS` entry |
| `database is locked` | Many concurrent writes on SQLite; use MySQL for larger teams |
