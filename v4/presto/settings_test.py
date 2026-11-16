"""Settings for the test suite: no production secret, in-memory SQLite."""

import os

os.environ.setdefault("DJANGO_ALLOW_INSECURE_KEY", "1")

from .settings import *  # noqa: E402,F403

DATABASES = {"default": {"ENGINE": "django.db.backends.sqlite3", "NAME": ":memory:"}}
# Tests do not run collectstatic: use plain (unhashed) static file names.
STORAGES = {**STORAGES, "staticfiles": {"BACKEND": "django.contrib.staticfiles.storage.StaticFilesStorage"}}  # noqa: F405
PASSWORD_HASHERS = ["django.contrib.auth.hashers.MD5PasswordHasher"]  # unused by User; speeds up contrib code
# No collectstatic in tests: WhiteNoise would warn about the missing STATIC_ROOT on every request.
MIDDLEWARE = [m for m in MIDDLEWARE if not m.startswith("whitenoise.")]  # noqa: F405
CACHES = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}}
