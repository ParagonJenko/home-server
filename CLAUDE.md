# CLAUDE.md — working on this repo

This is the **off-box source of truth** for Alex's portable, self-healing Proxmox homelab
(2× Beelink NUC, a Raspberry Pi, a DAS + USB HDD running media, cameras, backups, monitoring,
DNS, Home Assistant). Read `README.md` for the mission and `rules.md` for the guardrails (R1–R27).

If a task matches a skill in `.claude/skills/`, follow it. Start here for the rules that apply to
**everything**.

## The five things that bite if you forget them

1. **This repo is PUBLIC. Never commit a secret.** No password, token, webhook, API key, RTSP URL
   or private IP-of-a-person. Only `*.example` templates. `.gitignore` enforces it; the discipline is
   yours. One leaked value is scraped within minutes. Secrets live in gitignored files on each box +
   an off-box vault (R21).

2. **The boxes are pull-only — so you must `git push`, every time.** The NUCs/Pi run `git pull` to get
   changes; a commit that only lives locally never reaches them. After *every* commit:
   `git push origin main`. If you're on `main` and about to commit, that's fine here (this repo's
   workflow commits straight to `main`). **Never leave work committed-but-unpushed.** If a push is
   rejected because the remote moved, `git fetch origin main` → `git rebase FETCH_HEAD` → push again
   (changes here rarely collide; they usually touch different files).

3. **Home Assistant is the one live system you change directly** — via the **HA-MCP** tools — then you
   mirror the change back into the repo. Everything else you change by editing a file in the repo;
   Alex (or a bootstrap script) deploys it to the box. You do **not** SSH into boxes to hand-apply
   config. See the `home-assistant` and `proxmox-lxc` skills.

4. **Generated files are generated. Edit the generator, not the output.**
   - `configs/homeassistant/gen_ha_export.py` → `automations.yaml`, `helpers.yaml`, `scripts.yaml`,
     `energy-dashboard.yaml`
   - `configs/homeassistant/dashboards/gen_dashboard.py` → `dashboards/home.json`
   - `docs/gen_runbook_split.py` → the `docs/*.html` runbook pages
   Edit the `.py`, run `python3 <gen>.py`, commit the `.py` **and** its regenerated outputs together.
   Never hand-edit the `.yaml`/`.json`/`.html` outputs — the next regenerate wipes it.

5. **One fact, one file, same change (R2).** A fact about the system lives in exactly one place and is
   updated in the *same commit* as the thing it describes. Addressing/MAC/DNS → `network.md`. Nginx
   routing + service map → `services.md`. Disk caps/headroom → `storage.md`. Guardrails → `rules.md`.
   URLs/IPs at a glance → `quick-reference.md`. Hardware → `inventory.md`. Day-2 procedures →
   `runbooks/`. If you change a thing and the doc that owns that fact, update both.

## How a change flows

- **Home Assistant** (automations, scripts, helpers, dashboards, energy): make it live with HA-MCP →
  mirror into the relevant generator → regenerate → commit + push. (Details: `home-assistant` skill.)
- **Anything in a container / on a host** (media stack, nginx, Frigate, Jellyfin, monitoring, PBS, LXC
  builds): edit the config/script in `configs/` → update the owning doc → commit + push. Alex deploys
  by running the file on the box (the README's "run the file, don't retype it"). Tell Alex the exact
  command to run if it isn't obvious.
- **Networking / DNS / a new proxied service**: `network.md` (addresses + rewrite groups) and
  `services.md` (nginx routing) → commit + push → the rewrites apply with `asquared dns` /
  `configs/pi/adguard-rewrites.py`. (Details: `networking-dns` skill.)

## Conventions

- **Script markers:** `TODO:` = unimplemented code; `ENTER:` = a value Alex types in (path, IP,
  version tag, secret); `SAVE:` = a value the script prints for Alex to copy to the vault/doc. Keep
  these meanings; don't invent real values where an `ENTER:` belongs.
- **No fixed IPs in service configs (R13).** Services address each other by name through the Pi
  resolver. The only literal IP a config may contain is the Pi (the resolver itself). Static infra IPs
  (NUC/PBS) are device/install config, not service config. Interim addressing is DHCP reservations in
  `network.md` (`.20`–`.39` band).
- **Run scripts from the repo root.** `configs/lxc/*.sh` source siblings (`_template.sh`, `_idmap.sh`,
  …) by relative path.
- **Day-2 ops go through `bin/asquared`** (`status`, `ssh <box>`, `enter/start/stop/restart <id>`,
  `logs`, `update`, `backup`, `dns`, `verify`). It uses static infra IPs so it works when DNS is down.
- **Commit messages:** short imperative subject + a why. End with the attribution lines from the
  session's own system reminder when one is present.

## Tools you have (when connected)

- **HA-MCP** (`mcp__Home_Assistant_MCP__*`): read/write Home Assistant directly. Strict
  best-practices mode is ON — see the `home-assistant` skill for the `BestPracticeKey` handshake.
- **Proxmox MCP** (`mcp__*proxmox*`, home-grown `mcp/proxmox/server.py`): read + guest lifecycle
  (start/stop/shutdown/reboot/snapshot) only. No guest shell, no host shell, no guest creation — those
  stay in `configs/lxc/*.sh` and `asquared`.
- **git / gh**: commit and push as above.

## Guardrails to respect (full set in `rules.md`)

The system is designed so **a single workload filling up is graceful; the whole system filling up is
impossible** (R5–R11), **power loss pauses but never corrupts** (R18/R22), and **the whole thing
rebuilds from this repo + PBS + the secrets vault on any hardware** (R17/R21). Don't make a change
that quietly breaks one of these — e.g. removing a disk cap, hardcoding an IP, or putting a secret in
git. When in doubt, read the relevant R-rule's **verify** step.
