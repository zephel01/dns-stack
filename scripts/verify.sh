#!/usr/bin/env bash
set -euo pipefail

: "${PIHOLE_CONTAINER:?}"
: "${SQUID_CONTAINER:?}"

echo "[verify] pihole status"
docker exec "$PIHOLE_CONTAINER" pihole status || true

echo "[verify] squid alive"
docker exec "$SQUID_CONTAINER" squid-gnutls -k parse >/dev/null 2>&1 && echo "squid.conf parse OK" || true

echo "[verify] dns test doubleclick.net (should be 0.0.0.0 or NXDOMAIN)"
# host側で叩く想定。コンテナ内にdigが無いこともあるので無理しない。
# Pi-hole は .env の HOST_IP で待ち受ける（127.0.0.1 はホストの systemd-resolved）
docker exec "$PIHOLE_CONTAINER" nslookup doubleclick.net 127.0.0.1 || true

echo "[verify] done"
