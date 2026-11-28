#!/usr/bin/env bash
# verify-jellyfin.sh — read-only health check for Jellyfin (LXC 221). Runs INSIDE the LXC;
# green PASS / red FAIL per check, non-zero exit on any failure. Changes nothing.
# The last check runs a real 5-second Quick Sync encode, so a PASS means hardware
# transcoding genuinely works — not just that the device file exists.
#   pct exec 221 -- bash /opt/jellyfin/verify-jellyfin.sh
set -uo pipefail
cd /opt/jellyfin
G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; Z=$'\e[0m'
fails=0
pass() { echo "${G}PASS${Z} $*"; }
fail() { echo "${R}FAIL${Z} $*"; fails=$((fails + 1)); }
FF=/usr/lib/jellyfin-ffmpeg

echo "== container =="
st="$(docker compose ps jellyfin --format '{{.State}}' 2>/dev/null | head -1)"
[ "$st" = running ] && pass "jellyfin running" || fail "jellyfin not running (state: ${st:-none})"

echo "== WebUI =="
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://localhost:8096/health)"
[ "$code" = 200 ] && pass "Jellyfin healthy on :8096" || fail "Jellyfin /health (HTTP ${code:-none}) — still starting?"
if curl -s --max-time 10 http://localhost:8096/System/Info/Public | grep -q '"StartupWizardCompleted":true'; then
  pass "first-run wizard completed"
else
  fail "wizard not completed — run setup-jellyfin.py --apply on nuc1"
fi

echo "== media pool (read-only, R6) =="
for p in /data/library/movies /data/library/tv; do
  [ -d "$p" ] && pass "$p present" || fail "$p missing"
done
if touch /data/.jfwtest 2>/dev/null; then
  fail "/data is WRITABLE — pool should be mounted ro=1"; rm -f /data/.jfwtest
else
  pass "/data is read-only"
fi

[ "$st" = running ] || { echo; echo "${R}${fails} check(s) failed${Z} — container down, skipping in-container checks."; exit 1; }
dx() { docker compose exec -T jellyfin "$@"; }

echo "== library inside Jellyfin =="
dx sh -c 'test -d /library/movies && test -d /library/tv' && pass "/library/movies + /library/tv visible" || fail "library not visible inside Jellyfin"

echo "== Quick Sync =="
ls -ln /dev/dri/renderD128 2>/dev/null | awk '{print "     LXC node: owner "$3":"$4" mode "$1}'
dx sh -c 'test -r /dev/dri/renderD128 && test -w /dev/dri/renderD128' \
  && pass "render node readable+writable by uid 1000 inside Jellyfin" \
  || fail "render node not accessible as uid 1000 — check 'dev0: …,gid=1000' in /etc/pve/lxc/221.conf"

if dx "$FF/vainfo" --display drm --device /dev/dri/renderD128 >/tmp/vainfo.txt 2>&1; then
  pass "VA-API driver loads ($(grep -o 'Driver version:.*' /tmp/vainfo.txt | head -1))"
else
  fail "vainfo failed:"; tail -5 /tmp/vainfo.txt
fi

if dx "$FF/ffmpeg" -hide_banner -loglevel error \
      -init_hw_device vaapi=va:/dev/dri/renderD128 -init_hw_device qsv=qs@va -filter_hw_device qs \
      -f lavfi -i testsrc2=size=1920x1080:rate=30 -t 5 \
      -vf 'format=nv12,hwupload=extra_hw_frames=64' -c:v h264_qsv -f null - >/tmp/qsv.txt 2>&1; then
  pass "real 1080p H.264 Quick Sync encode succeeded"
else
  fail "Quick Sync encode failed:"; tail -5 /tmp/qsv.txt
  echo "     ${Y}If the error mentions low power / VDEnc: on nuc1 add 'options i915 enable_guc=3' to"
  echo "     /etc/modprobe.d/i915.conf, update-initramfs -u, reboot, then set"
  echo "     EnableIntelLowPowerH264HwEncoder/HevcHwEncoder to True in setup-jellyfin.py and re-run.${Z}"
fi

echo
if [ "$fails" = 0 ]; then
  echo "${G}ALL CHECKS PASSED — Jellyfin is up, library read-only, Quick Sync encoding works.${Z}"; exit 0
else
  echo "${R}${fails} check(s) failed${Z} — inspect the failing item above."; exit 1
fi
