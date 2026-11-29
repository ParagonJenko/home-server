#!/usr/bin/env bash
# install-node-exporter.sh — base host monitoring for a Proxmox node (Stage H2).
#
# Installs prometheus-node-exporter + the two textfile collectors (SMART, LVM thin-pool) so the
# Pi's Prometheus can scrape node_*, smartmon_* and lvm_thinpool_* from this host on :9100.
#
# WHY THIS EXISTS: the node job in configs/pi/prometheus/prometheus.yml already targets
# nuc1/nuc2 :9100, and the alert rules (DiskUsageHigh, ThinPoolMetadataHigh, Smart*) are correct —
# but until node_exporter actually RUNS on the host they have a target with NO DATA and can never
# fire. That blind spot is how the media pool filled to the mergerfs floor unnoticed (2026-11-29):
# both DAS branches hit ~94% and the only signal was 23 torrents erroring in qBittorrent. This was
# previously a manual "install it by hand" pause in bootstrap-pi.sh — now it's a file (R19).
#
# Run as ROOT on the Proxmox HOST (nuc1 AND nuc2), from the repo root:
#   ./configs/monitoring/install-node-exporter.sh
# Idempotent — safe to re-run.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root on the Proxmox host (nuc1/nuc2)"; exit 1; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TXTDIR=/var/lib/node_exporter/textfile_collector   # MUST match smartmon.sh / check-thinpool.sh OUT=

echo "== [1/5] install packages (node_exporter, smartmontools, jq) =="
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y prometheus-node-exporter smartmontools jq

echo "== [2/5] textfile collector dir: $TXTDIR =="
mkdir -p "$TXTDIR"

# Point the Debian service's filesystem+textfile collectors at our dir (package default is
# /var/lib/prometheus/node-exporter, but our collector scripts write to $TXTDIR). ARGS is read
# by the unit's ExecStart from /etc/default/prometheus-node-exporter.
DEF=/etc/default/prometheus-node-exporter
ARGS="--collector.textfile.directory=$TXTDIR"
touch "$DEF"
if grep -q '^ARGS=' "$DEF"; then
  grep -q "collector.textfile.directory=$TXTDIR" "$DEF" \
    || sed -i "s#^ARGS=.*#ARGS=\"$ARGS\"#" "$DEF"
else
  echo "ARGS=\"$ARGS\"" >> "$DEF"
fi

echo "== [3/5] install collector scripts + cron =="
install -m 0755 "$HERE/smartmon.sh"       /usr/local/bin/smartmon.sh
install -m 0755 "$HERE/check-thinpool.sh" /usr/local/bin/check-thinpool.sh
cat > /etc/cron.d/homelab-monitoring <<'CRON'
# Base host-monitoring textfile collectors (Stage H2). Write .prom files node_exporter re-exposes.
*/15 * * * * root /usr/local/bin/smartmon.sh       >/dev/null 2>&1
*/15 * * * * root /usr/local/bin/check-thinpool.sh >/dev/null 2>&1
CRON
chmod 0644 /etc/cron.d/homelab-monitoring

echo "== [4/5] enable + (re)start node_exporter =="
systemctl enable --now prometheus-node-exporter
systemctl restart prometheus-node-exporter
# Prime the textfile metrics so they exist before the first cron tick.
/usr/local/bin/smartmon.sh       || echo "  (smartmon.sh primed with a warning — check it)"
/usr/local/bin/check-thinpool.sh || echo "  (check-thinpool.sh primed with a warning — check it)"

echo "== [5/5] verify on this host =="
fs=$(curl -s localhost:9100/metrics | grep -c '^node_filesystem_avail_bytes' || true)
echo "  node_filesystem series: $fs (expect > 0)"
echo "  branch disks node_exporter can see (this is what DiskUsageHigh watches):"
curl -s localhost:9100/metrics | grep -E 'node_filesystem_avail_bytes.*mountpoint="/mnt/pool/disk' || \
  echo "    (none matched /mnt/pool/disk — adjust if your branch mountpoints differ)"
echo
echo "Done. The DAS branch filesystems now report to Prometheus, so DiskUsageHigh fires at >80% full"
echo "(~720G free on a 3.6T disk) — long before the 250G mergerfs floor errors downloads."
echo "On the Pi, confirm: Prometheus → Status → Targets → job=node, instance=$(hostname) is UP."
