# PRESTO v4 (Django) — single image: web app (gunicorn) + Redmine sync scheduler.
#
# Build:  docker build -t presto .
#         docker build --build-arg BASE_IMAGE=python:3.12-slim -t presto .   # outside the corporate network
# Run:    docker run -p 8000:8000 -v presto_data:/app/data presto
#         docker run presto scheduler        # Redmine polling loop
#         docker run presto manage <command> # any Django management command
#
# See v4/docs/DEPLOYMENT.md for environment variables, compose and upgrades.

ARG BASE_IMAGE=i2j6hub1vt001.corp.idemia.com/library/python:3.12-slim

# ── Stage 1: base — system deps + Python packages ────────────────
FROM ${BASE_IMAGE} AS base

# Compiler for packages without a binary wheel on the base image. All current
# dependencies ship wheels for CPython 3.12 / glibc, so pass BUILD_DEPS="" to skip.
ARG BUILD_DEPS="gcc libffi-dev"
RUN if [ -n "$BUILD_DEPS" ]; then \
        apt-get update && apt-get install -y --no-install-recommends $BUILD_DEPS \
        && rm -rf /var/lib/apt/lists/*; \
    fi

WORKDIR /app

# Corp PyPI mirror (Nexus). Use the HOSTNAME in the URL so the reverse proxy
# routes to the Nexus vhost; the Jenkins build maps it to the IP with
# `--add-host`. PIP_TRUSTED_HOST skips TLS verification against the internal CA.
# Override both build args (or pass empty values) to use pypi.org.
ARG PIP_INDEX_URL=https://i2j6nexus2v0001.corp.idemia.com/repository/pypi-group/simple
ARG PIP_TRUSTED_HOST=i2j6nexus2v0001.corp.idemia.com
ENV PIP_INDEX_URL=${PIP_INDEX_URL} \
    PIP_TRUSTED_HOST=${PIP_TRUSTED_HOST} \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Dependencies first (cached unless pyproject.toml changes). The dev extra
# (pytest...) is installed so the CI test stage can run offline in the image.
COPY v4/pyproject.toml ./
RUN mkdir -p presto apps engine && touch presto/__init__.py apps/__init__.py engine/__init__.py \
    && pip install --no-cache-dir ".[dev,mysql]" \
    && pip uninstall -y presto \
    && rm -rf presto apps engine

# ── Stage 2: app — source code + static files ────────────────────
FROM base AS app

WORKDIR /app
COPY v4/ ./
COPY data/seed_data.json ./seed_data.json
COPY v4/docker/entrypoint.sh v4/docker/healthcheck.py /usr/local/bin/
RUN chmod +x /usr/local/bin/entrypoint.sh \
    && ln -sf /usr/local/bin/entrypoint.sh /app/entrypoint.sh \
    && mkdir -p /app/data \
    && DJANGO_ALLOW_INSECURE_KEY=1 python manage.py collectstatic --noinput -v0

# Runtime defaults (override in compose / docker run).
ENV DB_PATH=/app/data/estimation.db \
    MEDIA_ROOT=/app/data \
    SEED_DATA_PATH=/app/seed_data.json \
    PORT=8000

# Build-time version label. CI passes the Jenkins APP_VERSION parameter here
# (falling back to the git short SHA); the app shows it in the sidebar footer.
ARG APP_VERSION=""
ENV APP_VERSION=${APP_VERSION}

VOLUME ["/app/data"]
EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD python /usr/local/bin/healthcheck.py || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["web"]
