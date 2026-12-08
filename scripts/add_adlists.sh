#!/usr/bin/env bash
# conf/adlists.txt のブロックリストを Pi-hole に登録し（登録済みは飛ばす）、gravity を更新する。
#   bash scripts/add_adlists.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LISTS="${LISTS:-${ROOT}/conf/adlists.txt}"
PIHOLE_CONTAINER="${PIHOLE_CONTAINER:-pihole}"

sql() { docker exec -i "${PIHOLE_CONTAINER}" pihole-FTL sqlite3 /etc/pihole/gravity.db; }
q() { printf "%s" "$1" | sed "s/'/''/g"; }

while read -r url comment; do
  [[ -z "${url}" || "${url:0:1}" == "#" ]] && continue
  echo "INSERT OR IGNORE INTO adlist (address, enabled, comment, type) VALUES ('$(q "$url")', 1, '$(q "$comment")', 0);" | sql
  echo "[adlist] ${url}"
done < "${LISTS}"

echo "[adlist] gravity update"
docker exec "${PIHOLE_CONTAINER}" pihole -g >/dev/null
echo "SELECT id, enabled, number, address FROM adlist WHERE type = 0;" | sql
