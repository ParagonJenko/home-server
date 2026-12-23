# home-server

Off-box source of truth for a portable, self-healing Proxmox homelab: two Beelink NUCs, a Raspberry Pi, a 2×4TB DAS and a 2TB USB HDD running media, cameras, backups, monitoring and DNS.

This repo is the thing the rebuild reads. The step-by-step runbook that drives it is the interactive page at [`docs/runbook.html`](docs/runbook.html) (open it in a browser, or serve `docs/` via GitHub Pages); how the pieces connect is drawn in [`docs/stack-diagrams.html`](docs/stack-diagrams.html) (live at https://paragonjenko.github.io/home-server/stack-diagrams.html); this repo holds the **rules**, the **runnable configs**, and the **living docs** (network, storage, services, inventory) that those steps reference.

> **This repo is public.** No password, token, webhook or credential belongs in it — ever. Secrets live only in gitignored files on each box and in an off-box vault (see [`rules.md`](rules.md) R21). Only `*.example` templates are committed. `.gitignore` enforces this, but the discipline is yours: one accidental real value is scraped within minutes.

## The mission

Three invariants the whole build is designed around:

1. **A single workload filling up is normal and graceful; the shared system filling up is impossible.** A filesystem aborting at 100% is the one real failure, and it is designed out.
2. **Power loss pauses the system; it never corrupts it.** UPS + ordered shutdown make a yanked cable a clean stop.
3. **The whole system rebuilds from off-box state alone — secrets included.** Docs, backups and every secret live somewhere no single dead box takes with it.

The full rule set (R1–R27) is in [`rules.md`](rules.md).

## Quick start — one command per box

Each box has a bootstrap script that runs its stages in order, **prompts for what it needs** (disks, the Pi's IP, secrets), remembers your answers in a gitignored `~/.homelab.env`, and pauses at the few genuinely manual steps. Every terminal command is shown and confirmed before it runs.

```sh
command -v git >/dev/null || apt -y install git   # fresh box has no git (Pi: sudo apt; NUCs may need the repo switch — see runbook A2)
git clone https://github.com/ParagonJenko/home-server && cd home-server
sudo ./bootstrap-nuc1.sh     # NUC-1: host base, storage, media stack
sudo ./bootstrap-pi.sh       # Pi: DNS now, monitoring later
sudo ./bootstrap-nuc2.sh     # NUC-2: host base, Frigate, PBS
./secrets-init.sh            # create every gitignored secret file interactively
```

Order: **NUC-1 → Pi (DNS) → NUC-2 → Pi (monitoring)**. The scripts tell you when to switch boxes.

**What stays manual** (can't be scripted): installing Proxmox/PBS from media, imaging the Pi SD card, the Seerr/AMP sign-ins, the AdGuard first-run wizard, the long fill test, and physical cabling/UPS. The bootstrap scripts pause with instructions at each.

## Layout

```
CLAUDE.md         Guidance for Claude / AI sessions working on this repo — read first
.claude/skills/   Task skills: home-assistant, proxmox-lxc, media-stack, networking-dns,
                  monitoring-backups, repo-workflow
docs/runbook.html The interactive step-by-step runbook (snapshot of the published page)
docs/stack-diagrams.html  Diagrams of the stack: media pipeline, boxes, DNS/proxy path, cameras,
                  monitoring, backups, power (hand-maintained — update with the stack)
rules.md          The guardrails — statement / why / how-to-verify, R1–R27
network.md        Addressing plan, address register (MAC/IP), DNS rewrite groups
storage.md        Disk register, per-workload caps, reserved headroom, data classification
services.md       Service map and the Nginx routing table
inventory.md      Hardware inventory
configs/          The runnable definitions (run the file; don't retype from docs)
  lxc/            Proxmox container build scripts + shared helpers (_*.sh)
  mergerfs/       Media pool fstab snippet + fill test
  media-pipeline/ qBittorrent + the Arr stack (compose + API setup)
  jellyfin/       Jellyfin (compose + API setup + verify)
  nginx/          Reverse-proxy config
  frigate/        NVR (compose + config)
  pbs/            Proxmox Backup Server VM + datastore + offsite sync
  pi/             AdGuard + Prometheus + Alertmanager + Grafana (compose)
  monitoring/     Alert rules + host exporters (thin-pool, SMART)
  nut/            UPS / graceful-shutdown config
  ollama/         Local LLM inference (future, optional)
  social-builder/ Social Publisher draft builder (LXC 113: wrapper + systemd timer + env template)
  obsidian-sync/  CouchDB for Obsidian LiveSync (LXC 114: compose + server settings + verify)
runbooks/         Operational procedures (run on a live system, not during the build)
  power-cycle.md  Safely power the homelab off and back on (cable management, moves)
  social-builder.md  Social builder: set up, check, troubleshoot
  obsidian.md     Obsidian sync: set up, add a device, troubleshoot
  plex-retirement.md  Retire Plex (LXC 220): move Maintainerr to Jellyfin, then remove it
```

## Rules of the repo

- **One source of truth.** A fact about the system lives in exactly one file, updated in the *same change* as the thing it describes (R2).
- **Configs are files, not clicks.** Every service is a compose file, container script or documented build; an agent can recreate any service from its definition alone (R19).
- **Run the file, don't retype it.** The docs say which script and what it does; the script holds the real commands.
- **Keep the directory structure.** `configs/lxc/*.sh` source their siblings (`_template.sh`, `_idmap.sh`, …) by relative path — run them from the repo root.

## Bootstrap (public repo — no credentials needed)

Because the repo is public, any freshly-installed box clones it directly:

```sh
git clone https://github.com/ParagonJenko/home-server
cd home-server
# run the stage scripts as the runbook directs, e.g.:
./configs/lxc/stage-a-host-setup.sh
```

## Markers in the scripts

Three in-code labels, so an unfinished script is never confused with a step that just needs a human:

- `TODO:` — unimplemented code. The script won't do the thing until it's written.
- `ENTER:` — a value **you type in** (a path, an IP, a version tag to pin, a secret you set). The code around it works; it needs your input.
- `SAVE:` — a value the step **prints out that you copy to your vault or the runbook** (an API token, an encryption key). Nothing stores it for you. In the scripts these print through the bright `save` highlighter.

## Status

All stage scripts implemented — no `TODO:` code left, only `ENTER:` values you supply and `SAVE:` values the scripts print. Untested on hardware (no Proxmox in the authoring environment): the destructive steps (disk wipe in stage-b, VM/CT creates) keep their interactive confirms. Record what you actually did in the doc that owns that fact — the test is whether the stack rebuilds from this repo plus PBS on hardware that has never seen it.
