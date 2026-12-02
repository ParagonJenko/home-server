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
min-free-space, download client + remove-after-import, Prowlarr→arr links, FlareSolverr, Bazarr connections + English profile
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

## Requests: Plex Watchlist + Seerr

- **Plex Watchlist** is a plex.tv *account* feature, so it works with no Plex server — it survives
  retiring LXC 220. Sonarr/Radarr's *Plex Watchlist* import lists poll it; `arr-setup.py`
  (`ensure_plex_watchlist`) owns them: adopts a UI-made list, enforces the prefs (Recyclarr profiles
  `WEB-1080p` / `HD Bluray + WEB`, monitor all / movie only, search on add), and saves the token to
  `.env` as `PLEX_TOKEN`. Overrides: `WATCHLIST_*` in `.env`.
- **Seerr** (`seerr.home.alexjenkinson.com` → `media-pipeline:5055`) is the request UI — the
  Overseerr + Jellyseerr merge (both originals discontinued 2026). Runs as uid 1000 (`/opt/seerr/config`
  owned 1000:1000), needs `init: true`. First-run Jellyfin sign-in is manual; `configure_seerr` then
  wires Sonarr/Radarr. Seerr does **not** do watchlist sync here (the Arr lists do) to avoid double-adds.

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

Arrs + qBittorrent **pause and alert**; Plex/Jellyfin stop importing but keep serving; Frigate prunes
oldest. Nothing writes until the disk errors. The library + torrents share one `/data` mount so imports
**hardlink** (no copy). Don't change paths so that imports fall back to copying.

The pool is **mergerfs** (`epmfs` + `minfreespace=250G`, no `moveonenospc`): a torrent's files stay on the
one branch they're on, and a branch refuses writes within 250G of full **even if the pool aggregate still
shows free space** — so qBittorrent can read "free" while writes ENOSPC. Alex **doesn't seed**, so
`arr-setup.py` sets the Arr clients to **remove-after-import** with a ~1h seed goal; without that, torrents
whose library copy is later deleted linger paused as orphans and fill the pool (what happened 2026-11-29).
`qbit_manage` tags/sweeps `noHL` orphans as a backstop. **Full-pool diagnosis + recovery:
`runbooks/media-pool-full.md`.**

## Verify / deploy

- `configs/media-pipeline/verify-media.sh` — health check.
- Hardlinks, seeding caps, categories, root folders are all asserted by `arr-setup.py` — re-run it
  (idempotent) rather than clicking in the UIs.

## Gotchas

- `run-arr-setup.sh` must run on nuc1 (services are in LXC 210, not on the host) — a plain localhost run
  from the host is refused.
- **Pin image tags in `docker-compose.yaml`** (`ENTER:` markers) — don't trust `:latest`. On 2026-11-29
  `qbit_manage:latest` drifted to a v4 schema (broke its config) and `qbittorrent:latest` drifted to 5.3.0
  (past qbit_manage's supported range); both silently stopped qbit_manage for 10+ days. Pin by digest when
  the image's version-tag scheme is unclear (lscr.io/linuxserver use `version-x.y.z`, not bare semver).
- **`asquared logs <svc>` can't see Docker inside LXC 210** — use `pct exec 210 -- docker logs --tail N
  media-pipeline-<svc>-1`. Service names are compose-prefixed (`media-pipeline-qbit_manage-1`).
- Paths differ by vantage point: containers see `/data/torrents` + `/data/library`; the **nuc1 host** sees
  the same files under `/mnt/media/...` (mergerfs union; branches `/mnt/pool/disk{1,2}`).
- **Recyclarr is v8** (`recyclarr.yml` uses one TRaSH `trash_id` per profile + `quality_definition`).
  v8 removed v7's include templates, so the old config failed on line one every day and no TRaSH
  profiles existed until 2026-12-02 (Seerr/watchlist then couldn't find `WEB-1080p`). Test a change
  with `docker compose run --rm recyclarr sync --log debug` — its daily cron fails silently, and v8
  rejects duplicate instance names across Sonarr/Radarr (`Duplicate instances`) only in the debug log.
- **Bazarr language profiles must include `audio_only_include`** in each item — Bazarr 1.6 reads it
  without a default, so a profile missing it `KeyError`s the whole subtitle indexer (Bazarr then
  claims subs it never wrote; Jellyfin shows none). `configure_bazarr` posts it since 2026-12-02.
- `qbit_manage` v4 config quirks: `rem_unregistered` is a bool; empty sections need `{}` not bare; a
  `share_limits` group with `min_seeding_time` needs `max_ratio > 0`; qBittorrent > 5.2.4 needs
  `skip_qb_version_check: true`.
- `.env` in `configs/media-pipeline/` holds API keys/passwords — gitignored, never commit.
