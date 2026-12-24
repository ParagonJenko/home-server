#!/usr/bin/env bash
# set-emails-url.sh — point start.home's "Email addresses" list at the published Email tab of the
# "ideaSquared Social Profiles" sheet. Runs on nuc1 (Nginx is LXC 240). Re-run to change the link.
#
# This repo is public, so neither the addresses nor the link go in git: the link lives only in
# /etc/nginx/startpage-emails.conf inside the Nginx container.
# Anyone who has the link can read that tab, so keep passwords and private notes out of it.
#
# Get the link: open the sheet -> File -> Share -> Publish to web -> pick the "Email" tab
# (not "Entire document") -> "Comma-separated values (.csv)" -> Publish -> copy the link.
#   ./configs/nginx/set-emails-url.sh
set -euo pipefail
cd "$(dirname "$0")"
source ../lib/common.sh
need_root
CTID=240

read -rp "Published CSV link for the Email tab (https://docs.google.com/spreadsheets/d/e/.../pub?...output=csv): " url
[[ "$url" =~ ^https://docs\.google\.com/spreadsheets/d/e/[A-Za-z0-9_-]+/pub\?[A-Za-z0-9_=\&-]+$ && "$url" == *output=csv* ]] \
  || { warn "That doesn't look like a published-to-web CSV link (needs /d/e/ and output=csv)."; exit 1; }
[[ "$url" == *single=true* ]] || { warn "That link publishes every tab. Publish only the Email tab."; exit 1; }

say "check the link is the Email tab"
head="$(curl -fsSL --max-time 20 "$url" | sed -n 1p || true)"
[[ "$head" == Brand,Address,* ]] \
  || { warn "Expected columns starting Brand,Address but got: ${head:-nothing}. Wrong tab, or not published yet?"; exit 1; }

say "write the redirect into CT ${CTID}"
pct exec "$CTID" -- bash -c "cat > /etc/nginx/startpage-emails.conf" <<CONF
# Written by configs/nginx/set-emails-url.sh — NOT in git (the link is public-if-known).
location = /emails.csv {
    add_header Cache-Control "no-store";
    return 302 "${url}";
}
CONF
pct exec "$CTID" -- nginx -t
pct exec "$CTID" -- nginx -s reload
ok "email list connected — reload https://start.home.alexjenkinson.com"
