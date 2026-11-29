---
name: media-stack
description: >-
  Maintaining the media pipeline — qBittorrent, Sonarr, Radarr, Bazarr, Prowlarr, plus Tdarr,
  Maintainerr, Recyclarr, decluttarr, qbit_manage and subtitle generation (Whisper) — and the two media
  servers, Plex (LXC 220) and Jellyfin (LXC 221). Use for anything about the *arr stack, torrents,
  subtitles, transcoding, library cleanup, or Plex/Jellyfin.
---

# Maintaining the media stack

The downloaders + Arrs run as Docker inside **LXC 210** (`media-pipeline`, `192.168.1.21`) on nuc1,
defined by `configs/media-pipeline/docker-compose.yaml`. The two **media servers are their own LXCs on
nuc1**: **Plex** (LXC 220, `192.168.1.22`) and **Jellyfin** (LXC 221, `192.168.1.26`). Front names in
`services.md`; URLs in `quick-reference.md`. The Arrs reach each other by Docker **service name** on the
compose network, not via Pi DNS.

## Config is code: `arr-setup.py`

`configs/media-pipeline/arr-setup.py` is a stdlib-only, **idempotent, dry-run-by-default** script that
configures Sonarr/Radarr/Prowlarr/qBittorrent/Bazarr over their APIs (root folders, hardlink-on-import,
min-free-space, download client, Prowlarr→arr links, FlareSolverr, Bazarr connections + English profile
+ auto-sync + Whisper). It must run **inside LXC 210** (that's where the APIs are on localhost and
Bazarr's `config.yaml` lives).

- Run it via the wrapper from `root@nuc1`: `configs/media-pipeline/run-arr-setup.sh --apply`
  (pct-execs it into LXC 210). Without `--apply` it's a dry run.
- It **prompts** for missing API keys/passwords (stdin, falling back to `/dev/tty`); blank skips a key,
  EOF cancels. Off-box runs can pass `BAZARR_API_KEY` etc. via env.
- The Bazarr settings API 500s easily on one bad field, so the script posts settings in **labelled
  chunks** (connections / profile / auto-sync / Whisper) and reports ok/fail per chunk — so a bad field
  (usually the language profile) can't block auto-sync.

To change arr config: edit `arr-setup.py` → commit + push → Alex runs `run-arr-setup.sh --apply`.
Quality profiles are owned by **Recyclarr** (`recyclarr.yml`), not `arr-setup.py`.

## Subtitles (Bazarr) — the two real fixes

- **Out of sync:** ffsubsync auto-sync aligns every downloaded sub to the audio (fixes offset *and* the
  23.976-vs-25fps drift). It runs on download only — existing subs must be re-synced (per-item wrench →
  Sync, or delete + re-search). `arr-setup.py` enables it (`settings-subsync-*`).
- **No sub found / won't pay:** the **Whisper** service (compose service `whisper`,
  `onerahmet/openai-whisper-asr-webservice`, `faster_whisper`, model `small`, CPU-only) generates a sub
  from the audio — in-sync by construction. Bazarr's `whisperai` provider points at `http://whisper:9000`.
  Model knob: `ASR_MODEL` in the compose (tiny<base<small<medium<large-v3).
- Full detail: `runbooks/media-stack.md`.

## The supporting cast

- **Tdarr** — re-encode library to HEVC/AV1 (CPU; keep to one worker; scratch on the pool at
  `/data/.tdarr_cache`, not the capped rootfs).
- **Maintainerr** (+ `maintainerr-keeper` Discord bot) — watch-based library cleanup (R26: media is
  reconstructable). `maintainerr-seed-rules.py` seeds rules; `gather-keeper-creds.sh` for the bot.
- **decluttarr** (`decluttarr.config.yaml`) — clears stalled/failed downloads.
- **qbit_manage** (`qbit_manage.config.yml`) — qBittorrent housekeeping; `set-qbit-pass.sh` sets its pass.

## The media servers: Plex (220) + Jellyfin (221)

Two media servers run side by side on nuc1, both reading the **same library paths read-only** — the plan
is to switch over to Jellyfin, then retire Plex once it's proven.

- **Plex** — LXC 220 (`192.168.1.22`), front `plex.home.alexjenkinson.com`. Hardware transcoding needs a
  Plex Pass. Build: `configs/lxc/plex.sh`; compose in `configs/plex/`.
- **Jellyfin** — LXC 221 (`192.168.1.26`), front `jellyfin.home.alexjenkinson.com` → backend
  `jellyfin-lxc.home.alexjenkinson.com:8096`. **Intel Quick Sync** hardware transcoding, free (needs
  `/dev/dri/renderD128` passed through). Build: run `configs/lxc/jellyfin.sh` as root on nuc1 (CTID 221,
  32G root under `/opt/jellyfin`), then `python3 configs/jellyfin/setup-jellyfin.py --apply` to configure
  libraries/users over the API. Health check: `configs/jellyfin/verify-jellyfin.sh`. Compose +
  setup + verify live in `configs/jellyfin/`.

Both are proxied via nginx (front names in `services.md`); addresses in `network.md`. Because the library
mounts are read-only, neither server can write to the media — imports stay the Arrs' job.

## Storage behaviour at "full" (R7)

Arrs + qBittorrent **pause and alert**; Plex stops importing but keeps serving; Frigate prunes oldest.
Nothing writes until the disk errors. The library + torrents share one `/data` mount so imports
**hardlink** (no copy). Don't change paths so that imports fall back to copying.

## Verify / deploy

- `configs/media-pipeline/verify-media.sh` — health check.
- Hardlinks, seeding caps, categories, root folders are all asserted by `arr-setup.py` — re-run it
  (idempotent) rather than clicking in the UIs.

## Gotchas

- `run-arr-setup.sh` must run on nuc1 (services are in LXC 210, not on the host) — a plain localhost run
  from the host is refused.
- Pin image tags in `docker-compose.yaml` (`ENTER:` markers) rather than trusting `:latest`.
- `.env` in `configs/media-pipeline/` holds API keys/passwords — gitignored, never commit.
