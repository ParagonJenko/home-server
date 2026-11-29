# Media pool full / torrents erroring with "No space left on device"

**When to use this:** qBittorrent torrents go **Errored**, or the Arrs stop importing, and the errors
say *"No space left on device"* — even though qBittorrent's status bar shows free space. Also the entry
point if `DiskUsageHigh` fires on a `/mnt/pool/disk*` branch.

First seen 2026-11-29: both DAS branches hit ~94% and 23 torrents errored. There was **no alert** because
NUC node_exporter wasn't running (see §5).

---

## 1. Why "No space left" with free space showing

The media pool is **mergerfs** across two DAS branches (`/mnt/pool/disk1`, `/mnt/pool/disk2`) unioned at
`/mnt/media` (bind-mounted into the LXCs as `/data`). Key options (`configs/mergerfs/fstab-snippet`):

- `category.create=epmfs` — a torrent's files stay on the **one branch** they already live on.
- `minfreespace=250G` — a branch **refuses new writes** once it drops within 250 GB of full (R8 headroom).
- no `moveonenospc` — mergerfs will **not** spill a write to the other branch on ENOSPC.

So when one branch is within 250 GB of full, every write to a torrent already on that branch fails with
ENOSPC — while qBittorrent's "free space" (the mergerfs **aggregate** of both branches) still looks
healthy. When **both** branches are at the floor, the pool is genuinely full to its reserve.

This is working as designed (R7/R8: a full filesystem fails gracefully, never corrupts) — the real bug is
that it was allowed to get there silently.

---

## 2. Diagnose (run on the nuc1 host)

```sh
# Per-branch free space — THIS is the truth, not qBittorrent's aggregate. A branch < 250G is the floor.
df -h  /mnt/pool/disk1 /mnt/pool/disk2
df -ih /mnt/pool/disk1 /mnt/pool/disk2          # rule out the rarer "inodes exhausted" (same ENOSPC)

# Where the space went (paths are /mnt/media on the HOST; /data is the in-container view):
du -sh /mnt/media/library /mnt/media/torrents /mnt/media/.tdarr_cache
du -h -d1 /mnt/media/library | sort -h | tail -20          # biggest shows/movies in the library

# Orphaned torrent data = files with link-count 1 (no hardlink into the library). This is reclaimable
# junk: torrents whose library copy was deleted (Radarr/Sonarr) but whose torrent kept seeding/paused.
find /mnt/media/torrents -type f -links 1 -printf '%s\n' | awk '{s+=$1} END{printf "%.0f GiB / %d files\n", s/1073741824, NR}'
```

qbit_manage tags these orphans `noHL` — check its last run completed (not erroring on config):

```sh
pct exec 210 -- docker logs --tail 40 media-pipeline-qbit_manage-1   # NB: asquared logs can't see docker-in-LXC
```

---

## 3. Recover now (reclaim space, unblock the errored torrents)

The leak is orphaned torrent data (library copy already gone). Delete it **in qBittorrent** so the client
and disk stay in sync — don't `rm` on the host (that leaves torrents erroring on missing files).

1. qBittorrent → left sidebar **TAGS → `noHL`** (the orphans qbit_manage tagged).
2. Sort by **Progress**; the **100%** ones are completed orphans — safe to delete, nothing in Plex/Jellyfin
   references them (link-count 1).
3. Select them → right-click → **Delete** → tick **"Also delete the files"**.
4. Leave the **<100%** ones unless you don't want them — those are partial/errored downloads the Arrs still
   want; they'll resume once space is back.

Aim to get **both** branches comfortably above 250 GB free. Then the errored torrents resume on their own
(or right-click → Resume / Force recheck).

If the library itself is simply too big (not just orphans), remove watched content via **Maintainerr** or
Sonarr/Radarr (R26: media is reconstructable), or see `runbooks/nas-migration.md` for growing capacity.

---

## 4. Prevent it recurring — "don't seed" setup (in place since 2026-11-29)

Orphans built up because qBittorrent **paused** torrents at the seed goal and **never removed** them, so a
show deleted from the library left its torrent behind holding the data. Fixed in `arr-setup.py`:

- Sonarr/Radarr download clients have **`removeCompletedDownloads` / `removeFailedDownloads`** on — each
  torrent is dropped right after import (the hardlinked library copy stays).
- qBittorrent seed goal shortened to **~1h** (`max_seeding_time: 60`) so torrents finish fast, then go.

Re-apply after any change: `./configs/media-pipeline/run-arr-setup.sh --apply` (from nuc1).

**Backstop:** `qbit_manage` tags `noHL` orphans and (via its `share_limits` noHL group) removes ones that
seed past the grace. It is **seeding-time based**, so it does NOT catch perpetually-stalled orphans — those
are the rare manual sweep in §3. qbit_manage ships in preview (`dry_run: true`); flip to `false` to arm it.

---

## 5. The alert that should have caught this (make sure it can fire)

`DiskUsageHigh` (configs/monitoring/alerts.yml) fires at **>80% full** on any filesystem — for a 3.6T branch
that's a warning at ~720 GB free, long before the 250 GB floor errors downloads. The rule is correct; it
only works if **nuc1 node_exporter is running and scraped**.

That was the blind spot: node_exporter on the NUCs (Stage H2) was a manual bootstrap pause and was never
installed, so `node_filesystem_*{instance="nuc1"}` had no data. Fixed by
`configs/monitoring/install-node-exporter.sh` (now run by `bootstrap-nuc1.sh`/`bootstrap-nuc2.sh`).

Install + verify it would fire:

```sh
# On nuc1 (and nuc2):
./configs/monitoring/install-node-exporter.sh

# Prove the data exists and the alert expr trips at the current fill (on the Pi):
curl -s 'http://localhost:9090/api/v1/query' --data-urlencode \
  'query=100 - (node_filesystem_avail_bytes{instance="nuc1",mountpoint=~"/mnt/pool/disk.*"} / node_filesystem_size_bytes * 100)'
# each branch returns its % used; anything > 80 means DiskUsageHigh WILL fire (for: 10m).
```
Also check Prometheus → Status → Targets: `job=node, instance=nuc1` is **UP** (if it's DOWN, `ProbeFailed`
should itself be firing — that's your "the exporter is missing" signal).

---

## 6. Gotchas we hit (so the next person doesn't)

- **`asquared logs <svc>`** only covers PVE guest IDs or the Pi's docker services — **not** Docker running
  *inside* LXC 210. Use `pct exec 210 -- docker logs --tail N media-pipeline-<svc>-1`.
- **Paths:** services say `/data/torrents`, `/data/library`; on the **host** those are `/mnt/media/...`.
- **Unpinned `:latest` images bite.** qbit_manage's `:latest` drifted to v4 and broke the old config
  schema (and qBittorrent's `:latest` drifted to 5.3.0, past qbit_manage's supported range). Pin versions
  (the `ENTER: pin a version tag` markers in `docker-compose.yaml`). qBittorrent >5.2.4 needs
  `skip_qb_version_check: true` in the qbit_manage config.
- **qbit_manage v4 config quirks:** `rem_unregistered` is a bool (not `0/1/2`); empty sections must be `{}`
  not bare (`tracker: {}`); a `share_limits` group with `min_seeding_time` needs `max_ratio > 0`.
