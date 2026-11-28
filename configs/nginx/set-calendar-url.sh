#!/usr/bin/env bash
# set-calendar-url.sh — point start.home's calendar at the published Calendar tab of the
# "ideaSquared Calendar" sheet (in the ideaSquared Drive folder). Runs on nuc1 (Nginx is LXC 240).
#
# The published-to-web CSV link is unguessable but public to anyone who has it, and this repo
# is public, so the link never goes in git: it lives only in /etc/nginx/startpage-calendar.conf
# inside the Nginx container (homelab.conf includes it if it exists) and in ~/.homelab.env here.
#
# Get the link: open the ideaSquared Calendar sheet -> File -> Share -> Publish to web -> pick the "Calendar" tab
# (not "Entire document") -> "Comma-separated values (.csv)" -> Publish -> copy the link.
#   ./configs/nginx/set-calendar-url.sh
set -euo pipefail
cd "$(dirname "$0")"
source ../lib/common.sh
need_root
CTID=240

ask CALENDAR_CSV_URL "Published CSV link for the Calendar tab (https://docs.google.com/spreadsheets/d/e/.../pub?...output=csv)"
case "$CALENDAR_CSV_URL" in
  https://docs.google.com/spreadsheets/d/e/*output=csv*) ;;
  *) warn "That doesn't look like a published-to-web CSV link (needs /d/e/ and output=csv)."; exit 1 ;;
esac
case "$CALENDAR_CSV_URL" in *single=true*) ;; *) warn "Link has no single=true, so it publishes every tab. Publish only the Calendar tab."; exit 1 ;; esac

say "write the calendar redirect into CT ${CTID}"
pct exec "$CTID" -- bash -c "cat > /etc/nginx/startpage-calendar.conf" <<CONF
# Written by configs/nginx/set-calendar-url.sh — NOT in git (the link is public-if-known).
location = /calendar.csv {
    add_header Cache-Control "no-store";
    return 302 "${CALENDAR_CSV_URL}";
}
CONF
pct exec "$CTID" -- nginx -t
pct exec "$CTID" -- nginx -s reload
ok "calendar connected — reload https://start.home.alexjenkinson.com"
