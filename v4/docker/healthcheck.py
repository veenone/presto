"""Container health check: GET /api/healthcheck on the local server.

Connects to 127.0.0.1 but sends a Host header Django accepts (the first
ALLOWED_HOSTS entry), so the check passes when only the public name is allowed.
"""

import os
import ssl
import sys
import urllib.request

port = os.environ.get("PORT", "8000")
tls = bool(os.environ.get("SSL_CERTFILE") and os.environ.get("SSL_KEYFILE"))
url = f"{'https' if tls else 'http'}://127.0.0.1:{port}/api/healthcheck"

hosts = [h.strip() for h in os.environ.get("ALLOWED_HOSTS", "localhost").split(",") if h.strip()]
host = next((h for h in hosts if h != "*"), "localhost").lstrip(".")  # ".example.com" allows example.com

request = urllib.request.Request(url, headers={"Host": host})
context = ssl._create_unverified_context() if tls else None  # loopback self-check only
try:
    with urllib.request.urlopen(request, timeout=4, context=context) as resp:
        sys.exit(0 if resp.status == 200 else 1)
except Exception as exc:  # noqa: BLE001
    print(f"healthcheck failed: {exc}", file=sys.stderr)
    sys.exit(1)
