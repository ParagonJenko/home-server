#!/usr/bin/env bash
# run.sh — one social-builder run inside LXC 113 (nuc1). Started every 30 min by social-builder.timer
# (as the unprivileged user social-builder); safe to run by hand the same way:
#   runuser -u social-builder -- /opt/social-builder/run.sh [--dry-run]
#
#   1. flock: if a run is still going, skip this one (runs never overlap).
#   2. git pull --ff-only the generator; reinstall requirements only if requirements.txt changed.
#   3. pull.py under a timeout: claims queued drafts in Social Publisher, builds them, sends the posts
#      back for approval ("Nothing to build." when the queue is empty).
#   4. Write a textfile metric (exit code, update ok, timestamp) that the nuc1 host copies into
#      node_exporter, so SocialBuilderFailing / SocialBuilderStale alert via Alertmanager → Discord.
# Output goes to the journal (journalctl -u social-builder). Exit code = pull.py's: 0 ok, 1 a draft
# failed or the app was unreachable, 2 bad setting, 124 timed out.
set -uo pipefail

APP=/opt/social-generator                 # the generator clone (owned by social-builder)
VENV="$APP/.venv"
ENVF=/etc/social-builder/social-builder.env
STATE=/var/lib/social-builder             # the user's home: lock, metrics, build folders
LOCK="$STATE/run.lock"
PROM="$STATE/social_builder.prom"
REQ_HASH="$STATE/requirements.sha256"
WORK="$STATE/out-drafts"

if [ -r "$ENVF" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$ENVF"
  set +a
fi
LIMIT="${SOCIAL_BUILDER_LIMIT:-10}"
RUN_TIMEOUT="${SOCIAL_BUILDER_TIMEOUT:-50m}"
KEEP_DAYS="${SOCIAL_BUILDER_KEEP_DAYS:-3}"

exec 9>"$LOCK"
if ! flock -n 9; then
  echo "A previous run is still going; skipping this one."
  exit 0
fi

started=$(date +%s)
update_ok=1

write_metrics() { # write_metrics EXIT_CODE
  local tmp="$PROM.$$"
  {
    echo "# HELP social_builder_last_exit_code Exit code of the last social-builder run (0 ok, 1 draft failed/app unreachable, 2 bad setting, 124 timed out)."
    echo "# TYPE social_builder_last_exit_code gauge"
    echo "social_builder_last_exit_code $1"
    echo "# HELP social_builder_update_ok 1 if the last run updated the generator (git pull + requirements) cleanly."
    echo "# TYPE social_builder_update_ok gauge"
    echo "social_builder_update_ok $update_ok"
    echo "# HELP social_builder_last_run_duration_seconds How long the last run took."
    echo "# TYPE social_builder_last_run_duration_seconds gauge"
    echo "social_builder_last_run_duration_seconds $(( $(date +%s) - started ))"
    echo "# HELP social_builder_last_run_timestamp_seconds When the last social-builder run finished."
    echo "# TYPE social_builder_last_run_timestamp_seconds gauge"
    echo "social_builder_last_run_timestamp_seconds $(date +%s)"
  } > "$tmp" && mv "$tmp" "$PROM"
}

finish() { write_metrics "$1"; exit "$1"; }

# ---- settings (pull.py checks them too; this catches the unfilled template early) ----
if [ -z "${PUBLISHER_URL:-}" ] || [ -z "${PUBLISHER_IMPORT_KEY:-}" ] || [[ "$PUBLISHER_IMPORT_KEY" == ENTER:* ]]; then
  echo "PUBLISHER_URL / PUBLISHER_IMPORT_KEY not set in $ENVF — see runbooks/social-builder.md."
  finish 2
fi

# ---- update the generator; a failed update still builds with the code we have ----
if ! timeout 120 git -C "$APP" pull --ff-only --quiet; then
  echo "WARNING: git pull --ff-only failed; building with the current checkout."
  update_ok=0
fi
want="$(sha256sum "$APP/requirements.txt" | cut -d' ' -f1)"
if [ ! -x "$VENV/bin/python" ] || [ "$(cat "$REQ_HASH" 2>/dev/null)" != "$want" ]; then
  echo "requirements.txt changed (or no venv) — reinstalling."
  [ -x "$VENV/bin/python" ] || python3 -m venv "$VENV"
  if timeout 600 "$VENV/bin/pip" install --quiet --disable-pip-version-check -r "$APP/requirements.txt"; then
    echo "$want" > "$REQ_HASH"
  else
    echo "WARNING: pip install failed; will retry next run."
    update_ok=0
  fi
fi

# ---- tidy old build folders: backstop to pull.py --clean (R6: the rootfs is capped) ----
mkdir -p "$WORK"
find "$WORK" -mindepth 1 -maxdepth 1 -type d -mtime +"$KEEP_DAYS" -exec rm -rf {} +

# ---- build ----
cd "$APP" || finish 1
# --clean: a draft's folder is deleted as soon as the app has its post; a failed draft's folder is kept
# for 24 hours (for the journal's reasons), then deleted at the start of a later run.
timeout --kill-after=60s "$RUN_TIMEOUT" "$VENV/bin/python" pull.py --clean --limit "$LIMIT" --out "$WORK" "$@"
rc=$?
[ "$rc" -eq 124 ] && echo "ERROR: pull.py timed out after $RUN_TIMEOUT; its drafts are offered again when their claim ends."
echo "social-builder: pull.py exit $rc (update_ok=$update_ok)"
finish "$rc"
