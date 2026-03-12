#!/usr/bin/env bash
set -euo pipefail

: "${BASE_DIR:?}"
: "${OUT_DIR:?}"
: "${PIHOLE_CONTAINER:?}"
: "${DRY_RUN:?}"

PIHOLE_REGEX="$OUT_DIR/pihole_regex.txt"
[ -s "$PIHOLE_REGEX" ] || { echo "[pihole] no regex to apply"; exit 0; }

echo "[pihole] applying regex from $PIHOLE_REGEX"

# 重複除去して順に投入
mapfile -t rules < <(grep -v '^\s*$' "$PIHOLE_REGEX" | sed 's/[[:space:]]\+$//' | sort -u)

added=0
for r in "${rules[@]}"; do
  echo "[pihole] + $r"
  if [ "$DRY_RUN" = "1" ]; then
    continue
  fi
  # 既にあるときはPi-hole側が弾く/重複扱いになるのでOK
  docker exec "$PIHOLE_CONTAINER" pihole --regex "$r" >/dev/null || true
  added=$((added+1))
done

if [ "$DRY_RUN" != "1" ]; then
  docker exec "$PIHOLE_CONTAINER" pihole reloaddns >/dev/null || true
fi

echo "[pihole] done (processed=$added)"
