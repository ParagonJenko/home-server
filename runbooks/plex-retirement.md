# Retire Plex (LXC 220)

Jellyfin (LXC 221) replaces Plex. This removes Plex **in an order where nothing gets deleted or alerts
by mistake**. Films and shows are not touched: Plex only ever had a read-only view of them.

**Frees on nuc1:** 2 GB RAM ceiling (~14 → ~12 of 15 GB), 512 MB swap, 32 GB disk cap.

**What you lose:** Plex's watch history and settings. They don't move to Jellyfin.
**What keeps working:** the Plex Watchlist → Sonarr/Radarr. It lives on your plex.tv account, so
**keep that account**, and don't sign out all its devices or the lists lose their login.

Run everything as root on **nuc1**, from `~/home-server`, unless it says otherwise.

## 1. Before you start

- Everyone who watches has a Jellyfin login and has played something on it, at home **and** away.
- Plex is still running. Step 3 needs it.
- Check nothing else relies on Plex's own Tailscale. This should print `null` or `[]`:

```bash
pct exec 220 -- sh -c 'command -v tailscale >/dev/null && tailscale debug prefs | grep -A3 AdvertiseRoutes || echo "no tailscale here"'
```

If it lists `192.168.1.0/24`, stop: remote access runs through this container. Set up the subnet route
on both NUCs first (runbook step I1).

## 2. Back up, then update Maintainerr

Maintainerr 2.x can't use Jellyfin, so it moves to 3.x. The upgrade changes its database one-way; the
backup is the way back.

```bash
bin/asquared backup 220
```
```bash
bin/asquared backup 210
```
```bash
git pull
```
```bash
pct push 210 configs/media-pipeline/docker-compose.yaml /opt/media-pipeline/docker-compose.yaml && pct push 210 configs/media-pipeline/maintainerr-keeper/bot.py /opt/maintainerr-keeper/bot.py
```
```bash
pct exec 210 -- bash -c 'cd /opt/media-pipeline && docker compose up -d maintainerr'
```

Only if you use the Discord Keep/Delete bot:

```bash
pct exec 210 -- bash -c 'cd /opt/media-pipeline && docker compose up -d --force-recreate maintainerr-keeper'
```

Buttons on Discord cards posted before this say "old card" and do nothing. That's expected.

## 3. Move Maintainerr to Jellyfin

Maintainerr deletes every "Keep" when it changes server. This script saves them first, as a `keep` tag
in Radarr/Sonarr, and won't switch if it can't. Dry run first:

```bash
python3 configs/media-pipeline/maintainerr-switch-jellyfin.py
```
```bash
python3 configs/media-pipeline/maintainerr-switch-jellyfin.py --apply
```

All cleanup rules are now **off**. In Maintainerr (`http://media-pipeline.home.alexjenkinson.com:6246`)
→ Rules → edit each one → choose the Jellyfin library → tick Active → Save.

**Expect cleanup to go quiet for about 3 months.** The rules need a title to have been watched, more than
90 days ago, *on Jellyfin*. Titles with no Jellyfin history are never flagged. Until then, free space by
hand if the pool gets tight (`media-pool-full.md`).

## 4. Take Plex out of the proxy, start page and monitoring

Do this before stopping Plex, or it alerts.

```bash
pct push 240 configs/nginx/homelab.conf /etc/nginx/conf.d/homelab.conf && pct exec 240 -- sed -i 's/{{PI_IP}}/192.168.1.4/' /etc/nginx/conf.d/homelab.conf
```
```bash
pct exec 240 -- nginx -t && pct exec 240 -- nginx -s reload
```
```bash
pct push 240 configs/nginx/startpage/index.html /etc/nginx/startpage/index.html
```

On the **Pi**:

```bash
cd ~/home-server && git pull && ./configs/pi/redeploy.sh
```

In AdGuard → Filters → DNS rewrites, delete `plex.home.alexjenkinson.com` and
`plex-lxc.home.alexjenkinson.com`. The rewrite script adds names but doesn't remove old ones.

## 5. Stop Plex, and wait two weeks

```bash
pct set 220 --onboot 0 && pct stop 220
```

Changed your mind? `pct set 220 --onboot 1 && pct start 220`, then use `http://192.168.1.22:32400/web`.

## 6. Delete it (permanent)

Check there's a backup:

```bash
pvesm list pbs-backup --vmid 220
```

Then delete the container. `--purge` also takes it out of the backup jobs. The media pool is a bind
mount, so it isn't deleted.

```bash
pct destroy 220 --purge
```

Finally, remove the router's reservation for `192.168.1.22`. That address is then free to reuse.
