#!/usr/bin/env bash
set -euo pipefail

: "${BASE_DIR:?}"
: "${OUT_DIR:?}"
: "${SQUID_CONTAINER:?}"
: "${DRY_RUN:?}"

SQUID_DENY_DOM="$OUT_DIR/squid_deny_domains.txt"
DENY_DOM_FILE="$BASE_DIR/squid/deny-domains.txt"
DENY_URL_FILE="$BASE_DIR/squid/deny-url.regex"

# 1) deny-domains を更新（追記＋sort -u）
if [ -s "$SQUID_DENY_DOM" ]; then
  echo "[squid] update deny-domains: $DENY_DOM_FILE"
  if [ "$DRY_RUN" != "1" ]; then
    cp -a "$DENY_DOM_FILE" "$DENY_DOM_FILE.bak.$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    cat "$DENY_DOM_FILE" "$SQUID_DENY_DOM" \
      | grep -v '^\s*$' | sed 's/[[:space:]]\+$//' \
      | sort -u > "$DENY_DOM_FILE.tmp"
    cat "$DENY_DOM_FILE.tmp" > "$DENY_DOM_FILE"; rm -f "$DENY_DOM_FILE.tmp"   # 同じ inode のまま（bind mount）
  fi
else
  echo "[squid] no deny-domains candidate"
fi

# 2) deny-url.regex は “SAFEのURL断片” をここに集約する運用
#   （safe_block_suggestがURLも吐く設計なら追記、現状は手動でもOK）
if [ ! -f "$DENY_URL_FILE" ]; then
  echo "[squid] create $DENY_URL_FILE"
  [ "$DRY_RUN" = "1" ] || touch "$DENY_URL_FILE"
fi

# 3) squid reconfigure
if [ "$DRY_RUN" = "1" ]; then
  echo "[squid] DRY_RUN: skip reconfigure"
  exit 0
fi

echo "[squid] reconfigure"
if docker exec "$SQUID_CONTAINER" squid-gnutls -k reconfigure >/dev/null 2>&1; then
  echo "[squid] reconfigure OK"
else
  echo "[squid] reconfigure failed -> restart"
  docker restart "$SQUID_CONTAINER" >/dev/null
fi
