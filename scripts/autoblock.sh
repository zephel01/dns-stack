#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

LOG="${ROOT}/logs/squid/access-goaccess.log"
OUTDIR="${ROOT}/autogen_out"
SQUID_DENY="${ROOT}/squid/deny-domains.txt"
SQUID_URL_RE="${ROOT}/squid/deny-url.regex"

MIN_HITS="${MIN_HITS:-5}"
TOP="${TOP:-300}"

# 公開しない「壊したくないサイト」: ローカルだけのファイルで管理できるようにする
# 例: ${ROOT}/conf/site-bases.local.txt (gitignore推奨)
SITE_BASES_FILE="${SITE_BASES_FILE:-${ROOT}/conf/site-bases.local.txt}"

# デフォルト（最低限）
SITE_BASES_DEFAULT=(
  hitomi.la
  momoniji.com
  missav.ai
  note.com
  github.com
)

log() { echo "[$(date '+%F %T')] $*"; }

log "[autoblock] start"

# ---- preflight ----
mkdir -p "${OUTDIR}" "${ROOT}/squid" "${ROOT}/conf"
touch "${SQUID_DENY}" "${SQUID_URL_RE}"

if [[ ! -s "${LOG}" ]]; then
  log "[WARN] log file is empty or missing: ${LOG}"
fi

# site-base を安全に組み立て（local file があればそれ優先）
SITE_ARGS=()
if [[ -f "${SITE_BASES_FILE}" ]]; then
  log "[autoblock] load site-bases from ${SITE_BASES_FILE}"
  while IFS= read -r d; do
    d="${d//[$'\t\r\n ']/}"
    [[ -z "${d}" ]] && continue
    [[ "${d:0:1}" == "#" ]] && continue
    SITE_ARGS+=( "--site-base" "${d}" )
  done < "${SITE_BASES_FILE}"
else
  for d in "${SITE_BASES_DEFAULT[@]}"; do
    SITE_ARGS+=( "--site-base" "${d}" )
  done
fi

log "[autoblock] run: safe_block_suggest (min_hits=${MIN_HITS}, top=${TOP})"
python3 "${ROOT}/tools/safe_block_suggest.py" \
  --log "${LOG}" \
  --min-hits "${MIN_HITS}" \
  --top "${TOP}" \
  --outdir "${OUTDIR}" \
  "${SITE_ARGS[@]}"

# ---- Pi-hole apply (regex deny) ----
log "[pihole] applying regex from ${OUTDIR}/pihole_regex.txt"
if [[ -s "${OUTDIR}/pihole_regex.txt" ]]; then
  while IFS= read -r re; do
    [[ -z "${re}" ]] && continue
    log "[pihole] + ${re}"
    docker exec pihole pihole --regex "${re}" >/dev/null 2>&1 || true
  done < "${OUTDIR}/pihole_regex.txt"
else
  log "[pihole] skip (empty)"
fi

log "[pihole] reloaddns"
docker exec pihole pihole reloaddns >/dev/null 2>&1 || true

# ---- Squid deny-domains update ----
log "[squid] update deny-domains: ${SQUID_DENY}"

cp -a "${SQUID_DENY}" "${SQUID_DENY}.bak"
before_hash="$(sha256sum "${SQUID_DENY}" | awk '{print $1}')"

if [[ -s "${OUTDIR}/squid_deny_domains.txt" ]]; then
  cat "${SQUID_DENY}" "${OUTDIR}/squid_deny_domains.txt" \
    | sed '/^\s*#/d;/^\s*$/d' \
    | sort -u > "${SQUID_DENY}.tmp"
  cat "${SQUID_DENY}.tmp" > "${SQUID_DENY}"; rm -f "${SQUID_DENY}.tmp"   # 書き換えは同じ inode に（Squid の bind mount が古いファイルを見続けないように）
fi

after_hash="$(sha256sum "${SQUID_DENY}" | awk '{print $1}')"

if [[ "${before_hash}" != "${after_hash}" ]]; then
  log "[squid] deny-domains changed"
  log "[squid] diff (new entries):"
  comm -13 <(sort -u "${SQUID_DENY}.bak" 2>/dev/null || true) <(sort -u "${SQUID_DENY}") 2>/dev/null || true
else
  log "[squid] deny-domains unchanged"
fi

# ---- verify: mount check ----
log "[squid] verify mounts"
if ! docker exec squid sh -lc 'test -r /etc/squid/deny-domains.txt && test -r /etc/squid/deny-url.regex'; then
  log "[FATAL] squid container cannot read /etc/squid/deny-domains.txt or deny-url.regex"
  log "        -> docker-compose.yml の bind mount を確認して"
  exit 1
fi

# ---- reconfigure ----
log "[squid] reconfigure"
if ! docker exec squid squid-gnutls -k reconfigure >/dev/null 2>&1; then
  log "[squid] reconfigure failed -> restart"
  docker restart squid >/dev/null
fi

# ---- verify ----
log "[verify] pihole status"
docker exec pihole pihole status || true

log "[verify] squid parse"
docker exec squid squid-gnutls -k parse >/dev/null 2>&1 && log "squid.conf parse OK" || log "squid.conf parse NG"

log "[verify] dns test doubleclick.net"
docker exec pihole sh -lc 'nslookup doubleclick.net 127.0.0.1 || true' || true

log "[autoblock] done"
