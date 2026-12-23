# Obsidian sync: set up, add a device, troubleshoot

Your notes live on every device. A small CouchDB server (**LXC 114, nuc2**) passes changes between
them, using the **Self-hosted LiveSync** community plugin. If the server is off, Obsidian still works;
changes sync when it's back.

| Piece | Where |
|---|---|
| Build script | `configs/lxc/obsidian-sync.sh` (nuc2, as root) |
| Compose, CouchDB settings, check | `configs/obsidian-sync/` |
| Login (secret) | `configs/obsidian-sync/.env` on nuc2 (gitignored), `/opt/obsidian-sync/.env` in the CT, 1Password (R21) |
| Notes database | `/opt/obsidian-sync/data` in the CT; database name `obsidiannotes` |
| Address | `https://obsidian.home.alexjenkinson.com` (LAN or Tailscale only) |

## Set up the server (once)

1. **nuc2**, as root, from the repo root:
   ```bash
   git pull && ./configs/lxc/obsidian-sync.sh
   ```
   Save the login it prints in 1Password.
2. **Router:** reserve `192.168.1.28` for the MAC it prints. Then on nuc2:
   ```bash
   pct reboot 114
   ```
   Put the MAC in `network.md`.
3. **Pi**, from the repo root (DNS names, then the up/down check):
   ```bash
   git pull && asquared dns && ./configs/pi/redeploy.sh
   ```
4. **nuc1**, as root, from the repo root (Nginx route + start page):
   ```bash
   git pull && ./configs/lxc/nginx.sh
   ```
5. **nuc2**, check backups cover it. Guest 114 must say `covered`; if not, add it in
   Datacenter → Backup.
   ```bash
   ./configs/pbs/verify-backups.sh
   ```

## First device

Use the computer that has the notes you want to keep. **Copy the vault folder somewhere safe first**,
and turn off any other sync on it (Obsidian Sync, iCloud, OneDrive).

1. Obsidian → Settings → Community plugins → install and enable **Self-hosted LiveSync**.
2. Open its *Welcome* notice → **I am setting this up for the first time**.
3. **Configure a remote manually**.
4. Turn on **End-to-End Encryption** and set a passphrase. Save it in 1Password: without it, the notes
   on the server and in its backups can't be read.
5. Choose **CouchDB** and enter:
   - URL: `https://obsidian.home.alexjenkinson.com`
   - Username and password: from 1Password
   - Database: `obsidiannotes`
6. **Create or connect to database and continue**, then **Restart and Initialise Server**. It warns that
   it will overwrite the server. That's right here: the server is empty.
7. If it says *No Synchronisation Settings Found*, choose **Use this device's settings**.
8. Write a test note and wait for the sync indicator to clear.

## Each extra device

1. On the first device, open the command palette → **Self-hosted LiveSync: Copy settings as a new Setup
   URI**. Give it a passphrase.
2. On the new device, make an **empty** vault and install the plugin.
3. *Welcome* notice → **I am adding a device to an existing synchronisation setup** → **Use a Setup URI**.
   Paste it and enter its passphrase.
4. **Restart and Fetch Data** → **Overwrite all with remote files** (safe because the vault is empty).
5. Settings → Sync Settings → Synchronization Method → Sync Mode → **LiveSync**.

Away from home, the device needs Tailscale connected to sync.

## Check

```bash
pct exec 114 -- bash /opt/obsidian-sync/verify-obsidian.sh
```

`ServiceDown` alerts in Discord if it's down for 5 minutes. The probe gets a 401 (login required), which
counts as up.

## Troubleshoot

| Symptom | Fix |
|---|---|
| Works at home, not outside | Tailscale is off on that device |
| Phone won't connect, computer does | The address must be the `https://` one, not an IP |
| 502 from Nginx | CT down, or not on `.28`: `pct status 114`, `pct exec 114 -- hostname -I` |
| 401 in the plugin | Wrong login. Check 1Password against `configs/obsidian-sync/.env` |
| Anything else | `pct exec 114 -- docker logs --tail 50 obsidian-couchdb` |

**Change the password:** edit `configs/obsidian-sync/.env` on nuc2 (letters and digits only), then run the
two commands below. Update 1Password and the plugin on each device. Notes are not touched.

```bash
pct exec 114 -- rm /opt/obsidian-sync/etc/docker.ini
```

```bash
./configs/lxc/obsidian-sync.sh
```

**Restore:** the notes are on every device, so a dead server is rebuilt by running the script again and
initialising it from your most up-to-date device. To go back in time (a note deleted everywhere), restore
CT 114 from PBS (`runbooks/operations.md` → *Backups & restore on demand*).
