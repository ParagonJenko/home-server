# Social builder: set up, check, troubleshoot

Builds the posts drafted in **Social Publisher** (`https://social.ideasquared.co.uk`) automatically, so
nobody has to run a command. Every 30 minutes a systemd timer in **LXC 113 on nuc2** runs
[`ideaSquared/social-generator`](https://github.com/ideaSquared/social-generator)'s `pull.py`: it claims
the queued drafts, renders them (headless Chromium + ffmpeg), and sends each post back to **Needs
approval**. Nothing is approved, scheduled or published from here. With an empty queue it logs
`Nothing to build.`

| Piece | Where |
|---|---|
| Build script (creates/updates the CT) | `configs/lxc/social-builder.sh` — run as root on **nuc2**, from the repo root |
| Wrapper, service, timer, env template | `configs/social-builder/` (`run.sh`, `social-builder.service`, `social-builder.timer`, `social-builder.env.example`) |
| Build key (secret) | `configs/social-builder/social-builder.env` on nuc2 (gitignored) → `/etc/social-builder/social-builder.env` in the CT. Also in the vault (R21) |
| In the CT | generator clone + venv `/opt/social-generator`; wrapper `/opt/social-builder/run.sh`; user `social-builder`, home/state `/var/lib/social-builder` (lock, metric, `out-drafts/`) |
| Alerts | `SocialBuilderFailing`, `SocialBuilderStale` (`configs/monitoring/alerts.yml`, [`alerts.md`](alerts.md)) via `configs/monitoring/social-builder-metrics.sh` (nuc2 cron, every 5 min) |

## How a run works

1. **Lock.** `flock -n` on `/var/lib/social-builder/run.lock`: if a run is still going (a long video, or
   one you started by hand), the new one logs `A previous run is still going; skipping this one.` and
   exits 0. systemd also never starts the oneshot service twice.
2. **Update.** `git pull --ff-only` the generator; `pip install -r requirements.txt` only when that
   file's hash changed. If either fails it logs a `WARNING`, builds with the code it has, and reports
   `update_ok 0`.
3. **Build.** `pull.py --limit 10 --out /var/lib/social-builder/out-drafts` under `timeout 50m`
   (`TimeoutStartSec=1h` in the unit is the backstop). A killed run's drafts are offered again when their
   30-minute claim in the app ends. Build folders older than 3 days are deleted first — the app holds the
   real state, and the 16 G rootfs is capped (R6).
4. **Report.** Everything goes to the journal. `run.sh` writes a textfile metric (exit code, update ok,
   timestamp); nuc2's cron copies it into node_exporter, and Prometheus alerts in Discord when two runs in
   a row fail (`SocialBuilderFailing`) or no run for 2h (`SocialBuilderStale`). One failed draft is not
   an alert: its reasons are on the draft in the app, and the next run is clean.

Exit codes (pull.py's): `0` built or nothing waiting, `1` a draft failed or the app was unreachable,
`2` missing/unsafe setting, `124` timed out.

## Set up (once)

1. **Make a build key.** Social Publisher → **System → Import keys** → new key, scope **build**. It's
   shown once and starts `sp_import_`. Save it in the vault (R21).
2. **Create the container** (on nuc2, as root):
   ```bash
   asquared ssh nuc2
   cd ~/home-server && git pull
   ./configs/lxc/social-builder.sh
   ```
   It creates CT 113 (Debian 13, unprivileged, 2 cores, 2 GB, 16 G), installs Python, Chromium,
   ffmpeg, fonts and unattended security updates (R25), clones the generator, builds the venv, runs the
   generator's own tests, and installs the wrapper, service, timer and the nuc2 metric cron.
3. **Put the key in the env file.** On the first run the script copies `social-builder.env.example` to
   `configs/social-builder/social-builder.env` and asks for the key (typed hidden). To do it by hand
   instead:
   ```bash
   cp configs/social-builder/social-builder.env.example configs/social-builder/social-builder.env
   chmod 600 configs/social-builder/social-builder.env
   nano configs/social-builder/social-builder.env     # PUBLISHER_IMPORT_KEY=sp_import_...
   ./configs/lxc/social-builder.sh                    # pushes it into the CT
   ```
4. **Enable the timer.** The script does a `--dry-run` and enables the timer itself once the key is
   filled; it won't with the `ENTER:` placeholder still there. By hand:
   ```bash
   pct exec 113 -- systemctl enable --now social-builder.timer
   ```
5. **Check it** (next section).

To update the wrapper/units after a repo change, or rotate the key: edit, `git pull`, re-run
`./configs/lxc/social-builder.sh`. The generator itself updates on every run.

## Check

```bash
pct exec 113 -- systemctl list-timers social-builder.timer                 # next/last run
pct exec 113 -- journalctl -u social-builder -n 50 --no-pager              # last runs
pct exec 113 -- journalctl -u social-builder -f                            # follow a run
pct exec 113 -- runuser -u social-builder -- /opt/social-builder/run.sh --dry-run   # list waiting drafts, claim nothing
pct exec 113 -- systemctl start social-builder.service                     # run now (instead of waiting)
pct exec 113 -- cat /var/lib/social-builder/social_builder.prom            # last exit code / timestamp
```

A healthy idle run ends `Nothing to build.` then `social-builder: pull.py exit 0 (update_ok=1)`. Built
posts appear in Social Publisher under **Needs approval**; failed drafts show their reasons on the
**Drafts** screen.

## Troubleshoot

| Symptom (journal) | Fix |
|---|---|
| `PUBLISHER_URL / PUBLISHER_IMPORT_KEY not set` (exit 2) | Fill the key in `configs/social-builder/social-builder.env`, re-run `./configs/lxc/social-builder.sh` |
| key refused **401** | Key wrong or revoked: make a new **build** key, update the env file, re-run the script |
| key refused **403** | Key has the **drafts** scope: make one with **build** (or full) |
| `Could not reach …` / `Stopped: …` (exit 1) | App or network down. `pct exec 113 -- curl -sI https://social.ideasquared.co.uk`; DNS is the Pi (`pct exec 113 -- getent hosts github.com`). Drafts stay queued and are retried |
| `failed, not sent` for a draft (exit 1) | The draft's own problem — reasons are on the draft in the app. Edit it (it's queued again) or **Build again** |
| `Chrome not found` / blank images | `pct exec 113 -- chromium --version`; `CHROME=/usr/bin/chromium` in the env file |
| `ffmpeg: command not found` | `pct exec 113 -- apt-get install -y ffmpeg` (or re-run the script) |
| `WARNING: git pull --ff-only failed` | GitHub unreachable, or the clone diverged: `pct exec 113 -- runuser -u social-builder -- git -C /opt/social-generator status`. Last resort: delete `/opt/social-generator` and re-run the script |
| `WARNING: pip install failed` | `pct exec 113 -- runuser -u social-builder -- /opt/social-generator/.venv/bin/pip install -r /opt/social-generator/requirements.txt` to see why |
| `timed out after 50m` (exit 124) | Many/long video drafts. Raise `SOCIAL_BUILDER_TIMEOUT` or lower `SOCIAL_BUILDER_LIMIT` in the env file |
| `A previous run is still going` every time | A stuck run: `pct exec 113 -- systemctl status social-builder`; `systemctl stop social-builder` |
| Rootfs filling (`GuestDiskHigh`) | Built drafts are deleted at once (`pull.py --clean`) and failed ones after 24 hours, so this means many failed drafts: read the journal, fix them in the app, or delete `/var/lib/social-builder/out-drafts/*/` (keep `.publisher.json`) |
| `SocialBuilderStale` | `pct status 113`; timer enabled? metric cron on nuc2: `/usr/local/bin/social-builder-metrics.sh 113` |
