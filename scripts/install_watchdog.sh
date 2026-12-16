#!/bin/bash
# 見張り役（scripts/watchdog.sh）を OS の systemd タイマーとして入れる。1 分ごとに動き、Unbound と Pi-hole を戻す。
# 動かすユーザーは、このスクリプトを実行した人（docker グループに入っていること）。root では動かさない。
#   ./scripts/install_watchdog.sh            入れる（sudo を使う）
#   ./scripts/install_watchdog.sh --remove   外す
set -eu
DIR=$(cd "$(dirname "$0")/.." && pwd); U=${SUDO_USER:-$USER}; SRC=$DIR/scripts/systemd/system
if [ "${1:-}" = --remove ]; then
  sudo systemctl disable --now dns-watchdog.timer || true
  sudo rm -f /etc/systemd/system/dns-watchdog.service /etc/systemd/system/dns-watchdog.timer
  sudo systemctl daemon-reload; echo "removed"; exit 0
fi
id -nG "$U" | grep -qw docker || { echo "$U is not in the docker group" >&2; exit 1; }
sed "s|@USER@|$U|; s|@DIR@|$DIR|" "$SRC/dns-watchdog.service" | sudo tee /etc/systemd/system/dns-watchdog.service >/dev/null
sudo cp "$SRC/dns-watchdog.timer" /etc/systemd/system/dns-watchdog.timer
sudo systemctl daemon-reload; sudo systemctl enable --now dns-watchdog.timer
systemctl list-timers dns-watchdog.timer --no-pager | head -2
