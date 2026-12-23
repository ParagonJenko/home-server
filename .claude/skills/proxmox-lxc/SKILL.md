---
name: proxmox-lxc
description: >-
  Managing the Proxmox hosts (nuc1 .2, nuc2 .3) and their guests — LXC containers and VMs: checking
  status, starting/stopping/snapshotting, adding or rebuilding a guest, and the bootstrap/stage build
  scripts. Use for anything about Proxmox, pct, LXC containers, the HAOS/PBS VMs, or guest lifecycle.
---

# Maintaining Proxmox & its guests

Two Proxmox hosts: **nuc1** (`192.168.1.2`) runs media + nginx; **nuc2** (`192.168.1.3`) runs Frigate,
PBS (VM 900) and Home Assistant (VM 910). Web UIs at `https://<ip>:8006`. PBS UI `https://192.168.1.5:8007`.

## Two ways in — pick the least-powerful that does the job

- **Proxmox MCP** (`mcp/proxmox/server.py`, home-grown, scoped token): **read + guest lifecycle only** —
  `list_nodes`, `cluster_resources`, `list_guests`, `guest_status`, `guest_config`, `node_status`,
  `snapshot_list`, `task_status`, plus `guest_power` (start/stop/shutdown/reboot) and `snapshot_create`.
  It deliberately **cannot** open a guest/host shell or create guests. Prefer it for inspection and
  start/stop/snapshot.
- **`bin/asquared`** (day-2 CLI, runs on a box): `asquared status`, `asquared enter <id>` (`pct enter`),
  `asquared start|stop|restart <id>` (confirms stop/restart), `asquared logs <id|service>`,
  `asquared backup <id>` (vzdump to PBS now), `asquared ssh <box>`. Uses static infra IPs so it works
  when DNS is down.

You do **not** hand-apply container config over SSH. Container builds are defined as scripts in the repo.

## Guests (see `services.md` for the full map)

| Guest | Host | What |
|---|---|---|
| LXC 210 media-pipeline (.21) | nuc1 | qBittorrent + Sonarr/Radarr/Bazarr/Prowlarr + Seerr + Whisper + Tdarr/Maintainerr (Docker) |
| LXC 220 plex (.22) | nuc1 | Plex |
| LXC 221 jellyfin (.26) | nuc1 | Jellyfin + Intel Quick Sync transcoding (runs alongside Plex) |
| LXC 230 amp (.23) | nuc1 | AMP game panel |
| LXC 240 nginx (.20) | nuc1 | reverse proxy (every front name → here) |
| LXC 260 property-finder (.27) | nuc1 | personal project |
| LXC 111 frigate (.24) | nuc2 | NVR (port 5000 is unauth — never expose) |
| LXC 112 cloudflared | nuc2 | HA-MCP tunnel (outbound only) |
| LXC 113 social-builder | nuc2 | builds Social Publisher drafts every 30 min (systemd timer, outbound only) |
| LXC 114 obsidian-sync (.28) | nuc2 | CouchDB for Obsidian LiveSync (notes — irreplaceable) |
| VM 900 pbs (.5) / VM 910 HAOS (.25) | nuc2 | backups / Home Assistant |

## Building / rebuilding a guest (configs are files, not clicks — R19)

- Host base, storage, and the container template are the **stage** scripts, run in order from the repo
  root: `configs/lxc/stage-a-host-setup.sh` → `stage-b-storage.sh` → `stage-c-template.sh`.
- Each service container has its own build script: `configs/lxc/<service>.sh` (e.g. `media-pipeline.sh`,
  `nginx.sh`, `plex.sh`, `jellyfin.sh`, `frigate.sh`, `property-finder.sh`, `social-builder.sh`, `obsidian-sync.sh`). They **source siblings** (`_template.sh`,
  `_idmap.sh`, `_install-docker.sh`, `_tailscale-tun.sh`, `_require_filled.sh`, `_requires_mount.sh`) by
  relative path — **run them from the repo root**.
- VMs: `configs/homeassistant/haos-vm.sh` (HAOS 910); PBS in `configs/pbs/`.
- To change a container: edit its `configs/lxc/<service>.sh` (or the Docker `compose`/config it installs)
  → commit + push → Alex re-runs the script / redeploys on the box. Tell Alex the exact command.
- **Pull-only boxes:** every change must be committed **and pushed** (CLAUDE.md). The box does `git pull`
  then runs the file.

## Storage & safety rails (don't break these — `rules.md`, `storage.md`)

- Workloads run on **capped LVM-thin volumes**, never the host root (R9). Every workload has a hard disk
  ceiling; the sum of caps on a device stays under its size minus headroom (R6, checked in stage-b/B5).
- Each filesystem keeps reserved headroom nothing can allocate (R8). Media/recordings/backups live off
  the host SSD (DAS/USB HDD). Never remove a cap or point a growable workload at the host SSD.
- `storage.md` owns disk register, caps, headroom and the fill-test record — update it in the same change.

## Routine

- **Updates:** `asquared update` (apt upgrade; on the Pi also docker pull + recreate), with confirm.
  Take a PBS restore point before a manual upgrade (R25); rollback is a PBS restore (R12).
- **Backups:** PBS holds scheduled retained backups of every guest; `asquared backup <id>` for an
  ad-hoc one. See the `monitoring-backups` skill.
- **Power-cycle / moves:** `runbooks/power-cycle.md` (boot order DNS → storage → services, R18).

## Gotchas

- The Proxmox MCP token is scoped — if it can't do something (open a shell, create a guest), that's by
  design; use the repo scripts / `asquared`, don't try to widen the token.
- Frigate's port 5000 is unauthenticated — only `:8971` (auth UI) is ever proxied/exposed.
- `proxmox.env` holds the API token in plaintext on the box, gitignored — never commit it.
