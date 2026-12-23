#!/usr/bin/env bash
# verify-obsidian.sh — read-only health check for the Obsidian sync server. Runs INSIDE LXC 114.
#   pct exec 114 -- bash /opt/obsidian-sync/verify-obsidian.sh
set -uo pipefail
APP="${APP:-/opt/obsidian-sync}"
URL="${URL:-http://localhost:5984}"
DB=obsidiannotes
G=$'\e[32m'; R=$'\e[31m'; Z=$'\e[0m'
fails=0
pass() { echo "${G}PASS${Z} $*"; }
fail() { echo "${R}FAIL${Z} $*"; fails=$((fails + 1)); }

# shellcheck disable=SC1091
. "$APP/.env"
# Login goes in on stdin, so the password never shows up in the process list.
auth() { curl -s --max-time 10 -K - "$@" <<<"user = \"${COUCHDB_USER}:${COUCHDB_PASSWORD}\""; }

code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$URL/$DB")"
[ "$code" = 401 ] && pass "no login -> refused" || fail "no login -> HTTP $code (want 401)"

code="$(auth -o /dev/null -w '%{http_code}' "$URL/_up")"
[ "$code" = 200 ] && pass "CouchDB up, login works" || fail "login -> HTTP $code — is .env's password the one it was created with?"

code="$(auth -o /dev/null -w '%{http_code}' "$URL/$DB")"
[ "$code" = 200 ] && pass "database '$DB' exists" || fail "database '$DB' -> HTTP $code — re-run configs/lxc/obsidian-sync.sh"

for o in app://obsidian.md capacitor://localhost http://localhost; do
  hdrs="$(curl -s -D - -o /dev/null --max-time 10 -X OPTIONS -H "Origin: $o" -H 'Access-Control-Request-Method: PUT' "$URL/$DB")"
  grep -qi "^access-control-allow-origin: $o" <<<"$hdrs" && pass "app origin $o allowed" || fail "app origin $o not allowed (livesync.ini not loaded?)"
done

echo
if [ "$fails" = 0 ]; then echo "${G}ALL CHECKS PASSED${Z}"; exit 0
else echo "${R}${fails} check(s) failed${Z} — docker logs obsidian-couchdb"; exit 1; fi
