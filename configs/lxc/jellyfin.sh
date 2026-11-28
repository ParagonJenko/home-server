#!/usr/bin/env bash
# jellyfin.sh — LXC 221: Jellyfin with a read-only library mount + Intel Quick Sync. [R6]
# Free hardware transcoding (Plex gates it behind Plex Pass). Runs alongside Plex (220) —
# same library paths, both read-only — so you can switch over and remove Plex later.
# Root disk 32G (metadata, images and transcode scratch live under /opt/jellyfin).
# Run as root on NUC-1, then: python3 configs/jellyfin/setup-jellyfin.py --apply
set -euo pipefail
cd "$(dirname "$0")"
source ../lib/common.sh
source ./_require_filled.sh; source ./_template.sh; source ./_idmap.sh; source ./_requires_mount.sh
need_root

CTID=221
NS="192.168.1.4"        # the Pi (R13)
RENDER=/dev/dri/renderD128

[ -c "$RENDER" ] || { warn "$RENDER missing on this host — no iGPU render node, Jellyfin would software-transcode. Aborting."; exit 1; }

if pct status "$CTID" >/dev/null 2>&1; then
  warn "CT ${CTID} already exists — skipping create (idmap/mount/GPU re-applied below)."
else
  say "create CT ${CTID} — Jellyfin (read-only library mount)"
  pct create "$CTID" "$(resolve_template)" \
    --hostname jellyfin-lxc \
    --cores 2 --memory 2048 --swap 512 \
    --rootfs "local-lvm:32" \
    --mp0 /mnt/media,mp=/data,ro=1 \
    --unprivileged 1 --features nesting=1,keyctl=1 \
    --onboot 1 --startup order=4 \
    --nameserver "$NS" \
    --net0 name=eth0,bridge=vmbr0,ip=dhcp
fi

apply_idmap "$CTID"
apply_requires_mount "$CTID" /mnt/media

# iGPU: Proxmox's native device passthrough (PVE 8.2+). Unlike a raw lxc.mount.entry bind,
# this creates the node INSIDE the unprivileged CT owned by the gid we name — so it isn't
# nobody:nogroup and unreadable (the silent-failure mode frigate.sh's comment warns about).
# gid 1000 = the shared media group (idmapped 1:1), which is the user Jellyfin runs as.
if ! pct config "$CTID" | grep -q "^dev0: ${RENDER}"; then
  say "pass ${RENDER} through (gid 1000) for Quick Sync"
  pct stop "$CTID" 2>/dev/null || true
  pct set "$CTID" --dev0 "${RENDER},gid=1000,mode=0660"
fi

say "start CT ${CTID} + install Docker"
pct start "$CTID" 2>/dev/null || true
pct push "$CTID" ./_install-docker.sh /root/_install-docker.sh
pct exec "$CTID" -- bash -c 'command -v docker >/dev/null || bash /root/_install-docker.sh'

say "deploy the compose stack"
pct exec "$CTID" -- bash -c 'mkdir -p /opt/jellyfin/config /opt/jellyfin/cache && chown -R 1000:1000 /opt/jellyfin/config /opt/jellyfin/cache'
pct push "$CTID" ../jellyfin/docker-compose.yaml /opt/jellyfin/docker-compose.yaml
pct push "$CTID" ../jellyfin/verify-jellyfin.sh /opt/jellyfin/verify-jellyfin.sh
pct exec "$CTID" -- bash -c 'cd /opt/jellyfin && docker compose pull -q && docker compose up -d'

ok "jellyfin up on CT ${CTID}."
echo "Next:"
echo "  1. Router: reserve 192.168.1.26 for CT ${CTID}'s MAC ($(pct config "$CTID" | grep -o 'hwaddr=[^,]*' | cut -d= -f2)), record it in network.md"
echo "  2. Pi:     ./configs/pi/adguard-rewrites.py --apply   (jellyfin + jellyfin-lxc names)"
echo "  3. Here:   python3 configs/jellyfin/setup-jellyfin.py --apply"
echo "  4. Check:  pct exec ${CTID} -- bash /opt/jellyfin/verify-jellyfin.sh"
