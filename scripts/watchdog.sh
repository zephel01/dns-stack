#!/bin/bash
# DNS の見張り役: Unbound と Pi-hole が止まっていたり、名前が引けなくなっていたら戻す。
# systemd のタイマー（scripts/systemd/dns-watchdog.timer）から 1 分ごとに呼ばれる。Squid には触らない。
# ログ: logs/watchdog.log（直したときだけ書く）
set -u
cd "$(dirname "$0")/.." || exit 1
LOG=logs/watchdog.log
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }
HOST_IP=$(grep -E '^HOST_IP=' .env | cut -d= -f2)
UNBOUND_IP=$(grep -E '^UNBOUND_IP=' .env | cut -d= -f2); UNBOUND_IP=${UNBOUND_IP:-172.31.53.2}

state(){ docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$1" 2>/dev/null || echo "missing none"; }
wait_healthy(){ for _ in $(seq 1 24); do [ "$(state "$1" | cut -d' ' -f2)" = healthy ] && return 0; sleep 5; done; return 1; }
resolves(){ dig +short +time=3 +tries=2 @"$1" "$2" 2>/dev/null | grep -qE '^[0-9.]+$'; }

# 1. Unbound
read -r st hl <<< "$(state unbound)"
if [ "$st" = missing ]; then
  log "unbound: container missing - docker compose up -d unbound"; docker compose up -d unbound >> "$LOG" 2>&1
elif [ "$st" != running ] || [ "$hl" = unhealthy ]; then
  log "unbound: $st/$hl - restarting"
  if ! docker restart unbound >> "$LOG" 2>&1; then
    # 起動時に別のコンテナが Unbound の IP を取っていた場合（Squid の IP 固定より前の構成で起きた）
    holder=$(docker network inspect dns-stack_dns -f '{{range .Containers}}{{.Name}} {{.IPv4Address}}{{"\n"}}{{end}}' | grep " $UNBOUND_IP/" | cut -d' ' -f1)
    if [ -n "$holder" ] && [ "$holder" != unbound ]; then
      log "unbound: $UNBOUND_IP is held by $holder - stopping it"; docker stop "$holder" >> "$LOG" 2>&1
    fi
    docker start unbound >> "$LOG" 2>&1 || log "unbound: start failed"
  fi
  wait_healthy unbound && log "unbound: healthy" || log "unbound: still not healthy"
fi

# 2. Pi-hole（Unbound が健全なときだけ見る。Unbound の不調を Pi-hole の再起動で隠さない）
[ "$(state unbound | cut -d' ' -f2)" = healthy ] || exit 0
read -r st hl <<< "$(state pihole)"
if [ "$st" = missing ]; then
  log "pihole: container missing - docker compose up -d pihole"; docker compose up -d pihole >> "$LOG" 2>&1
elif [ "$st" != running ] || [ "$hl" = unhealthy ]; then
  log "pihole: $st/$hl - restarting"; docker restart pihole >> "$LOG" 2>&1; wait_healthy pihole && log "pihole: healthy" || log "pihole: still not healthy"
elif [ -n "$HOST_IP" ] && ! resolves "$HOST_IP" example.com && ! resolves "$HOST_IP" www.google.com; then
  # 2 つの名前とも引けない。1 回だけなら回線の揺れかもしれないので、30 秒おいてもう一度見てから直す
  sleep 30
  if ! resolves "$HOST_IP" example.com && ! resolves "$HOST_IP" www.google.com; then
    log "pihole: running but $HOST_IP:53 does not resolve - restarting pihole"
    docker restart pihole >> "$LOG" 2>&1; wait_healthy pihole && log "pihole: healthy" || log "pihole: still not healthy"
  fi
fi
exit 0
