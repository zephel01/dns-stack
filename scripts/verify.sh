#!/usr/bin/env bash
set -euo pipefail

: "${PIHOLE_CONTAINER:?}"
: "${SQUID_CONTAINER:?}"

echo "[verify] pihole status"
docker exec "$PIHOLE_CONTAINER" pihole status || true

echo "[verify] squid alive"
docker exec "$SQUID_CONTAINER" squid -k parse >/dev/null 2>&1 && echo "squid.conf parse OK" || true

echo "[verify] dns test doubleclick.net (should be 0.0.0.0 or NXDOMAIN)"
# host側で叩く想定。コンテナ内にdigが無いこともあるので無理しない。
if command -v nslookup >/dev/null 2>&1; then
  nslookup doubleclick.net 127.0.0.1 | tail -n +1 || true
fi

echo "[verify] done"
