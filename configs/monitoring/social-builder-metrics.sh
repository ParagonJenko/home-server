#!/usr/bin/env bash
# social-builder-metrics.sh — copy the social-builder run metric out of its LXC into this host's
# node_exporter textfile collector, so the Pi's Prometheus sees it (the CT runs no exporter and
# opens no ports). Cron every 5 min on NUC-2, installed by configs/lxc/social-builder.sh.
# If the CT is down or the copy fails, the old file stays and SocialBuilderStale fires once its
# timestamp is over 2h old. [R11 — alerts inform, never protect]
#   usage: social-builder-metrics.sh [CTID]   (default 113)
set -euo pipefail

CTID="${1:-113}"
SRC=/var/lib/social-builder/social_builder.prom
OUT=/var/lib/node_exporter/textfile_collector/social_builder.prom   # MUST match install-node-exporter.sh TXTDIR
TMP="${OUT}.$$"

/usr/sbin/pct status "$CTID" 2>/dev/null | grep -q running || exit 0
if /usr/sbin/pct exec "$CTID" -- cat "$SRC" > "$TMP" 2>/dev/null && [ -s "$TMP" ]; then
  mv "$TMP" "$OUT"
else
  rm -f "$TMP"
fi
