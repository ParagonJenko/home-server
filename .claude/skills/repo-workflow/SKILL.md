---
name: repo-workflow
description: >-
  How to make and ship any change to this homelab repo safely — the commit-and-push discipline for
  pull-only boxes, generated files, the one-fact-one-file rule, the no-secrets rule, and the R-rule
  guardrails. Use at the start of any change to the repo, and before committing.
---

# Shipping a change to this repo

This repo is the off-box source of truth; the boxes run `git pull` to get changes. Follow this for
every change (CLAUDE.md is the short version; this is the checklist).

## Before you edit

- **Is it a generated file?** If so, edit the generator, not the output:
  - `configs/homeassistant/gen_ha_export.py` → `automations.yaml` / `helpers.yaml` / `scripts.yaml` /
    `energy-dashboard.yaml`
  - `configs/homeassistant/dashboards/gen_dashboard.py` → `dashboards/home.json`
  - `docs/gen_runbook_split.py` → `docs/*.html`
  Then run the generator and commit the `.py` + outputs together.
- **Which file owns this fact? (R2)** Change it in exactly one place, and update the owning doc in the
  **same commit**: `network.md` (IP/MAC/DNS), `services.md` (nginx routing/service map), `storage.md`
  (disk caps/headroom/SMART), `rules.md` (guardrails), `quick-reference.md` (URLs/IPs), `inventory.md`
  (hardware), `runbooks/` (procedures).

## The non-negotiables

1. **No secrets, ever.** Public repo. Only `*.example` templates. No password/token/webhook/API key/RTSP
   URL. If you must reference one, use an `ENTER:` marker or point at the gitignored file + vault (R21).
2. **Commit then PUSH — always.** `git add -A && git commit -m "..." && git push origin main`. A commit
   that isn't pushed never reaches the boxes. If push is rejected (remote moved): `git fetch origin main`
   → `git rebase FETCH_HEAD` → push again.
3. **Run the file, don't retype it.** The deliverable is the script/config in the repo; tell Alex the
   exact command to run on the box (e.g. `pct push … && nginx -s reload`, `run-arr-setup.sh --apply`).
   The exception is Home Assistant, which you change live via HA-MCP then mirror back (see the
   `home-assistant` skill).
4. **No fixed IPs in service configs (R13).** Name-based addressing via the Pi resolver; only the Pi's IP
   may appear literally.
5. **Don't break a storage/power/rebuild guardrail.** Removing a disk cap (R6/R8/R9), hardcoding an IP
   (R13), or putting a secret in git (R21) each break a core invariant. If unsure, read the R-rule's
   **verify** step in `rules.md`.

## Commit style

Short imperative subject, a sentence or two of why in the body. When the session's system reminder gives
attribution lines (Co-Authored-By / Claude-Session), end the message with them.

## Verifying

- Python generators validate on run; `grep` the output for your new id/alias to confirm it landed.
- `configs/verify.sh <STEP>` / `asquared verify <STEP>` and the per-area `verify-*.sh`
  (`verify-ha.sh`, `verify-media.sh`) are the health checks.
- You can't test on hardware from here (no Proxmox in the authoring env) — destructive steps keep their
  interactive confirms; the real test is "does the stack rebuild from this repo + PBS" (R17).

## Deploy cheat-sheet (what Alex runs after you push)

| Change | Deploy |
|---|---|
| HA automation/dashboard | already live via HA-MCP; repo is just the mirror |
| nginx routing | `pct push 240 configs/nginx/homelab.conf …` + `sed {{PI_IP}}` + `nginx -t && nginx -s reload` |
| DNS rewrites | `asquared dns` (or `adguard-rewrites.py --apply` on the Pi) |
| arr config | `configs/media-pipeline/run-arr-setup.sh --apply` (from nuc1) |
| a container build | re-run `configs/lxc/<service>.sh` from the repo root on its host |
| apt/docker updates | `asquared update` |
