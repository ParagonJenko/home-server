#!/usr/bin/env bash
# obsidian-sync.sh — LXC 114 on NUC-2: CouchDB, the sync server for Obsidian's Self-hosted
# LiveSync plugin. Unprivileged, Docker, no media mount. Reached through Nginx at
# https://obsidian.home.alexjenkinson.com (LAN + Tailscale only). [R6 R13 R19 R21 R25]
# On NUC-2 because NUC-1's guest RAM ceilings are already ~14 of its 15 GB (storage.md).
# Safe to re-run: it keeps the notes and login, and re-pushes the compose file and settings.
# Run as root on NUC-2. Runbook: runbooks/obsidian.md.
set -euo pipefail
cd "$(dirname "$0")"
source ../lib/common.sh
source ./_require_filled.sh; source ./_template.sh
need_root

CTID=114
NS="192.168.1.4"        # the Pi (R13)
ROOTFS_CAP=8            # GB on local-lvm (storage.md)
MEM=512                 # MB (storage.md)
APP=/opt/obsidian-sync
LOCAL=../obsidian-sync
ENVF="$LOCAL/.env"      # gitignored
DB=obsidiannotes

if pct status "$CTID" >/dev/null 2>&1; then
  warn "CT ${CTID} already exists — skipping create (settings re-applied below)."
else
  free -h
  avail="$(awk '/^MemAvailable:/{print int($2/1024)}' /proc/meminfo)"
  if [ "$avail" -lt 1024 ]; then
    warn "Only ${avail} MB of RAM is available on this host; this guest may use ${MEM} MB."
    confirm "Create it anyway?" || exit 1
  fi
  say "create CT ${CTID} — obsidian-sync"
  pct create "$CTID" "$(resolve_template)" \
    --hostname obsidian-sync \
    --cores 1 --memory "$MEM" --swap 256 \
    --rootfs "local-lvm:${ROOTFS_CAP}" \
    --unprivileged 1 --features nesting=1,keyctl=1 \
    --onboot 1 --startup order=4 \
    --nameserver "$NS" \
    --net0 name=eth0,bridge=vmbr0,ip=dhcp
fi
pct start "$CTID" 2>/dev/null || true

say "wait for the CT's network (DHCP + the Pi's DNS)"
for _ in $(seq 1 30); do
  pct exec "$CTID" -- getent hosts deb.debian.org >/dev/null 2>&1 && break
  sleep 2
done

say "install Docker + unattended security updates (R25)"
pct push "$CTID" ./_install-docker.sh /root/_install-docker.sh
pct exec "$CTID" -- bash -c 'command -v docker >/dev/null || bash /root/_install-docker.sh'
pct exec "$CTID" -- bash -c '
  set -e
  export DEBIAN_FRONTEND=noninteractive
  dpkg -s unattended-upgrades >/dev/null 2>&1 || apt-get install -y -qq unattended-upgrades
  echo "unattended-upgrades unattended-upgrades/enable_auto_updates boolean true" | debconf-set-selections
  dpkg-reconfigure -f noninteractive unattended-upgrades'

new_login=no
if [ ! -s "$ENVF" ]; then
  if pct exec "$CTID" -- test -s "$APP/.env"; then
    say "login: copying the existing one back from the CT"
    pct pull "$CTID" "$APP/.env" "$ENVF"
  else
    say "login: generating one"
    (umask 077; printf 'COUCHDB_USER=obsidian\nCOUCHDB_PASSWORD=%s\n' "$(openssl rand -hex 24)" > "$ENVF")
    new_login=yes
  fi
fi
chmod 600 "$ENVF"
# shellcheck disable=SC1090
. "$ENVF"
require_filled COUCHDB_USER "${COUCHDB_USER:-}"; require_filled COUCHDB_PASSWORD "${COUCHDB_PASSWORD:-}"

say "deploy CouchDB"
pct exec "$CTID" -- mkdir -p "$APP/data" "$APP/etc"
pct push "$CTID" "$LOCAL/docker-compose.yaml" "$APP/docker-compose.yaml"
pct push "$CTID" "$LOCAL/livesync.ini"        "$APP/etc/livesync.ini"
pct push "$CTID" "$LOCAL/verify-obsidian.sh"  "$APP/verify-obsidian.sh"
pct push "$CTID" "$ENVF" "$APP/.env" --perms 600
pct exec "$CTID" -- bash -c "cd $APP && docker compose pull -q && docker compose up -d && docker compose restart"

say "create the '${DB}' database"
# Login on stdin (curl -K -), so it isn't visible in the process list. 201 = made, 412 = already there.
code=000
for _ in $(seq 1 30); do
  code="$(printf 'user = "%s:%s"\n' "$COUCHDB_USER" "$COUCHDB_PASSWORD" \
    | pct exec "$CTID" -- curl -s -o /dev/null -w '%{http_code}' --max-time 5 -K - -X PUT "http://localhost:5984/${DB}" || true)"
  case "$code" in 201|202|412|401) break;; esac
  sleep 2
done
case "$code" in
  201|202|412) ;;
  *) warn "Could not create the database (HTTP ${code}). See runbooks/obsidian.md → Troubleshoot."; exit 1;;
esac

pct exec "$CTID" -- bash "$APP/verify-obsidian.sh"

ok "obsidian-sync up on CT ${CTID}."
if [ "$new_login" = yes ]; then
  hdr "SAVE: put this login in 1Password now (R21) — you type it into Obsidian once"
  save "Username: ${COUCHDB_USER}"
  save "Password: ${COUCHDB_PASSWORD}"
fi
echo "Next (runbooks/obsidian.md has the detail):"
echo "  1. Router: reserve 192.168.1.28 for $(pct config "$CTID" | grep -o 'hwaddr=[^,]*' | cut -d= -f2), then: pct reboot ${CTID}"
echo "  2. Pi:     git pull, asquared dns, then ./configs/pi/redeploy.sh"
echo "  3. nuc1:   push the Nginx config + start page"
echo "  4. Backup: ./configs/pbs/verify-backups.sh — guest ${CTID} must say 'covered'"
