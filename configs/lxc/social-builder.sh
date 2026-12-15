#!/usr/bin/env bash
# social-builder.sh — LXC 113 on NUC-2: builds the posts drafted in Social Publisher
# (https://social.ideasquared.co.uk) with github.com/ideaSquared/social-generator `pull.py`, every
# 30 min from a systemd timer, so nobody has to run it by hand. Outbound only (the app + GitHub +
# Debian mirrors): no ports, no DNS name, no reservation. Unprivileged; plain systemd, no Docker.
# The build key lives in the gitignored configs/social-builder/social-builder.env (R21).
# On NUC-2 because NUC-1's guest RAM ceilings are already ~14 of its 15 GB (storage.md), and to keep
# a Chromium/ffmpeg render away from the media stack. [R6 R13 R19 R21 R25]
# Re-run to update: it git-pulls the generator, re-pushes the wrapper/units/env and restarts nothing
# that is mid-run. Run as root on NUC-2, from the repo root. Runbook: runbooks/social-builder.md.
set -euo pipefail
cd "$(dirname "$0")"
source ../lib/common.sh
source ./_require_filled.sh; source ./_template.sh
need_root

CTID=113
NS="192.168.1.4"        # the Pi (R13)
ROOTFS_CAP=16           # GB on local-lvm (storage.md) — Chromium + ffmpeg + venv + a few days of builds
MEM=2048                # MB (storage.md) — headless Chromium + ffmpeg on a video draft are the spike
REPO="https://github.com/ideaSquared/social-generator"   # public: no deploy key needed
APP=/opt/social-generator
USR=social-builder
HOME_DIR=/var/lib/social-builder
LOCAL=../social-builder              # run.sh, units, env template (+ the gitignored real env)
ENVF="$LOCAL/social-builder.env"

if pct status "$CTID" >/dev/null 2>&1; then
  warn "CT ${CTID} already exists — skipping create (update below)."
else
  say "create CT ${CTID} — social-builder"
  pct create "$CTID" "$(resolve_template)" \
    --hostname social-builder \
    --cores 2 --memory "$MEM" --swap 512 \
    --rootfs "local-lvm:${ROOTFS_CAP}" \
    --unprivileged 1 --features nesting=1 \
    --onboot 1 --startup order=5 \
    --nameserver "$NS" \
    --net0 name=eth0,bridge=vmbr0,ip=dhcp
fi
pct start "$CTID" 2>/dev/null || true

say "wait for the CT's network (DHCP + the Pi's DNS)"
for _ in $(seq 1 30); do
  pct exec "$CTID" -- getent hosts deb.debian.org >/dev/null 2>&1 && break
  sleep 2
done

say "install Python, Chromium, ffmpeg, fonts, git + unattended security updates (R25)"
pct exec "$CTID" -- bash -c '
  set -e
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq git ca-certificates python3 python3-venv chromium ffmpeg \
    fonts-dejavu-core fonts-noto-color-emoji util-linux unattended-upgrades
  echo "unattended-upgrades unattended-upgrades/enable_auto_updates boolean true" | debconf-set-selections
  dpkg-reconfigure -f noninteractive unattended-upgrades'

say "service user + generator clone + venv"
pct exec "$CTID" -- bash -c "
  set -e
  id $USR >/dev/null 2>&1 || useradd --system --home-dir $HOME_DIR --create-home --shell /usr/sbin/nologin $USR
  install -d -o $USR -g $USR -m 0750 $HOME_DIR
  if [ -d $APP/.git ]; then
    runuser -u $USR -- git -C $APP pull --ff-only
  else
    install -d -o $USR -g $USR $APP
    runuser -u $USR -- git clone --depth 1 $REPO $APP
  fi
  [ -x $APP/.venv/bin/python ] || runuser -u $USR -- python3 -m venv $APP/.venv
  runuser -u $USR -- $APP/.venv/bin/pip install --quiet --disable-pip-version-check -r $APP/requirements.txt
  sha256sum $APP/requirements.txt | cut -d' ' -f1 > $HOME_DIR/requirements.sha256
  chown $USR:$USR $HOME_DIR/requirements.sha256"

say "install check (the generator's own tests; needs neither Chrome nor the app)"
pct exec "$CTID" -- bash -c "cd $APP && runuser -u $USR -- .venv/bin/python -m unittest discover -s tests -q" \
  || warn "Generator tests failed — read the output above before trusting the timer."

say "settings (never committed — R21: holds the build key)"
if [ ! -f "$ENVF" ]; then
  cp "$LOCAL/social-builder.env.example" "$ENVF"; chmod 600 "$ENVF"
  echo "Make a key in Social Publisher → System → Import keys, scope **build** (shown once; starts sp_import_)."
  envset "$ENVF" PUBLISHER_IMPORT_KEY "Build import key (blank = fill $ENVF later)" --secret
else
  say "$ENVF present — keeping it."
fi
pct exec "$CTID" -- install -d -m 0755 /etc/social-builder /opt/social-builder
pct push "$CTID" "$ENVF" /etc/social-builder/social-builder.env
pct exec "$CTID" -- bash -c "chown root:$USR /etc/social-builder/social-builder.env && chmod 0640 /etc/social-builder/social-builder.env"

say "wrapper + systemd service/timer"
pct push "$CTID" "$LOCAL/run.sh"                  /opt/social-builder/run.sh
pct exec "$CTID" -- chmod 0755 /opt/social-builder/run.sh
pct push "$CTID" "$LOCAL/social-builder.service"  /etc/systemd/system/social-builder.service
pct push "$CTID" "$LOCAL/social-builder.timer"    /etc/systemd/system/social-builder.timer
pct exec "$CTID" -- systemctl daemon-reload

say "host side: copy the run metric into node_exporter every 5 min (alerts: SocialBuilderFailing/Stale)"
install -m 0755 ../monitoring/social-builder-metrics.sh /usr/local/bin/social-builder-metrics.sh
cat > /etc/cron.d/social-builder-metrics <<CRON
# social-builder (LXC ${CTID}) run metric -> node_exporter textfile collector. configs/lxc/social-builder.sh
*/5 * * * * root /usr/local/bin/social-builder-metrics.sh ${CTID} >/dev/null 2>&1
CRON
chmod 0644 /etc/cron.d/social-builder-metrics
[ -d /var/lib/node_exporter/textfile_collector ] \
  || warn "No node_exporter textfile dir on this host — run ./configs/monitoring/install-node-exporter.sh, or the alerts have no data."

# Don't start it blind: an unfilled key would fail every 30 min.
if grep -q '^PUBLISHER_IMPORT_KEY=sp_import_.' "$ENVF"; then
  say "dry run (lists waiting drafts; claims nothing)"
  pct exec "$CTID" -- runuser -u "$USR" -- /opt/social-builder/run.sh --dry-run \
    || warn "Dry run failed — see runbooks/social-builder.md → Troubleshoot."
  pct exec "$CTID" -- systemctl enable --now social-builder.timer
  ok "social-builder ${CTID} up — runs every 30 min. Logs: pct exec ${CTID} -- journalctl -u social-builder -n 50"
else
  warn "Timer NOT enabled — no build key in $ENVF. Fill PUBLISHER_IMPORT_KEY, then re-run this script."
fi
