---
name: monitoring-backups
description: >-
  Monitoring, alerting and backups — Prometheus/Grafana/Alertmanager on the Pi, node/blackbox/SMART
  exporters, PBS backups and restores, drive health, and the alerting philosophy. Use for anything
  about metrics, dashboards, alerts, disk/SMART health, UPS/NUT, or backing up and restoring guests.
---

# Monitoring & backups

## Monitoring (Pi, `192.168.1.4`)

- **Prometheus** `:9090`, **Grafana** `:3000`, **Alertmanager** `:9093`, **blackbox_exporter** `:9115`;
  **node_exporter** `:9100` on the Pi + both NUCs. Configs in `configs/pi/` (compose) and
  `configs/monitoring/` (alert rules, host exporters: thin-pool, SMART).
- **On the NUCs, node_exporter + the SMART/thin-pool textfile collectors are installed by
  `configs/monitoring/install-node-exporter.sh`** (Stage H2; `bootstrap-nuc*.sh` run it). The Pi scrapes
  `nuc1/nuc2:9100`. Until that script has run on a host, that host's `node_*`, `smartmon_*` and
  `lvm_thinpool_*` series don't exist, so `DiskUsageHigh` / `ThinPoolMetadataHigh` / `Smart*` have a
  target but no data and **cannot fire** (a `ProbeFailed`/`up==0` is the only hint). This blind spot let
  the media pool fill silently on 2026-11-29 — see `runbooks/media-pool-full.md`.
- HA both exports to Prometheus (`configs/homeassistant/prometheus-snippet.yaml`) and reads infra metrics
  back via REST sensors (`configs/homeassistant/packages/prometheus_bridge.yaml`, deployed with
  `ha-config.sh deploy-prometheus-bridge`) so HA can push phone alerts on host/disk/service state.
- Runbooks: `runbooks/monitoring-exporters.md`, `runbooks/alerts.md`, `runbooks/drive-health.md`.

## The alerting rule — R11: alerts inform, they never protect

Every "must not happen" is guaranteed by a **hard mechanism** (disk caps R6, reserved headroom R8, host
isolation R9), not by a human seeing an alert. Alerts fire at ~80% as a heads-up only. When adding
safety, add the hard mechanism — never make correctness depend on an alert being seen. SMART/temperature
is scraped for every disk (USB/DAS need `-d sat`); a predicted failure or over-temp is a critical alert
(R24), and a scheduled SMART self-test is recorded in `storage.md`.

## Backups (PBS — VM 900, `192.168.1.5`, UI `:8007`)

- PBS holds **scheduled, retained** backups of every guest (R4). Ad-hoc: `asquared backup <id>` (vzdump
  now). The datastore syncs **offsite** and this repo is offsite too (R4/G6). Configs in `configs/pbs/`.
- **Before any manual upgrade, take a PBS restore point** (R25); the rollback is a PBS restore (R12).
- **Recovery is rehearsed, not hypothetical (R12):** a real restore from PBS has to have succeeded; the
  full bar is a restore from the offsite copy onto different hardware following the written runbook.
- The whole site rebuilds from **this repo + PBS + the secrets vault** (R17/R21). Every secret has an
  off-box copy in the vault — a backup without its **encryption key** can't be restored, so the key lives
  in the password manager, not only on a box.
- Data is classed by whether it's re-downloadable (R26): irreplaceable (configs/photos/docs) gets full
  3-2-1; reconstructable media gets a lighter, recorded standard. Choices live in `storage.md`.

## Power / UPS (R18/R22)

- UPS powers both NUCs, the DAS, the Pi and the USB HDD; **NUT** (`configs/nut/`) runs an ordered
  graceful shutdown before the battery dies, so a mains pull is a clean stop with zero corruption. After
  power returns, boot order is DNS → storage mounts → dependent services (R18). Procedure:
  `runbooks/power-cycle.md`.

## Deploy model

All of this is files in `configs/` — edit the config/rule → update the owning doc (`storage.md` for
disk/SMART facts) → commit **and push** → Alex re-applies on the box. You don't hand-edit Prometheus/PBS
over SSH; change the repo definition and redeploy.

## Gotchas

- Don't "fix" a near-full alert by raising a cap past the device-minus-headroom budget — that reintroduces
  the one real failure (filesystem abort at 100%). Free space or add a disk (R1) instead.
- USB/DAS SMART needs `-d sat` or it reports nothing.
- **A correct alert rule on a down/absent exporter is silent, not safe.** When something "should have
  alerted" but didn't, check Prometheus → Status → Targets first: a `job=node` instance DOWN means that
  host's node_exporter isn't running (`install-node-exporter.sh`), and every per-host alert for it is a
  no-op until it's back.
