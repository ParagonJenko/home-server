---
name: home-assistant
description: >-
  Changing Home Assistant — automations, scripts, helpers, scenes, dashboards, the Energy
  dashboard, or any HA entity/integration — for this homelab (HA = VM 910, 192.168.1.25). Use
  whenever the task touches HA config via the HA-MCP tools, including the live-then-codify workflow
  and the strict best-practices key handshake.
---

# Maintaining Home Assistant

HA is the **one live system you change directly**, through the `mcp__Home_Assistant_MCP__*` tools,
then you **mirror the change into the repo** so it's reproducible like every LXC. HA is VM 910 at
`192.168.1.25` on nuc2.

## The loop (every HA change)

1. **Make it live with HA-MCP.** Create/update the automation, script, helper, scene, dashboard card,
   energy pref, etc. with the HA-MCP write tools.
2. **Mirror it into the generator** (never hand-edit the generated YAML/JSON):
   - automations / helpers / scripts / energy prefs → `configs/homeassistant/gen_ha_export.py`
   - dashboard → `configs/homeassistant/dashboards/gen_dashboard.py`
3. **Regenerate**: `python3 configs/homeassistant/gen_ha_export.py` and/or
   `python3 configs/homeassistant/dashboards/gen_dashboard.py`.
4. **Verify** the generated file (`grep` for the new id/alias; the gen scripts also validate).
5. **Commit the generator + its regenerated outputs together, then `git push origin main`** (pull-only
   boxes — see CLAUDE.md). Give the live change its own clear commit.

Keep the repo copy a **faithful copy** of what's live — same entity IDs, same ids. The `id:` on each
automation in `gen_ha_export.py` must match the live automation's `unique_id` so the repo could become
the live source on a rebuild.

## Strict best-practices handshake (required for HA-MCP writes)

Strict mode is ON. Before any `ha_config_set_*` / `ha_set_entity` write:

1. Call `ha_get_skill_guide()` — it returns the current **`BestPracticeKey`** (a published read-receipt
   that **rotates hourly**) and SKILL.md. Read the reference file whose row matches your task
   (e.g. `ha_get_skill_guide(file='references/triggers-and-conditions.md')`).
2. Pass that exact key as `BestPracticeKey` on the write. Once you've loaded the references this session
   you can pass `MandatoryBPS=false` to skip re-receiving them, but you **still pass the key** — and the
   key may have rotated (re-fetch if a write is rejected on the key, or it's been ~an hour).
3. **Prefer native triggers/conditions over templates.** Templates only belong in `data:`, message
   text, `variables:`, and genuinely-derived logic a native construct can't express (e.g. "sensor
   vs a helper with arithmetic", or "motion active within the last N min"). The write returns
   `best_practice_warnings` — fix them unless the template is genuinely justified (then keep it and say
   why in a comment).
4. Lights use `color_temp_kelvin` (mireds were removed in 2026.3).

## Dashboards (live edits)

- The dashboard is `url_path: dashboard-home` (title "Home"), authored by `gen_dashboard.py` → `home.json`.
- To edit live: `ha_config_get_dashboard(url_path="dashboard-home", entity_id=... / query=...)` to find
  a card's `python_path` and the `config_hash`, then
  `ha_config_set_dashboard(url_path="dashboard-home", config_hash=..., python_transform="...")` for a
  surgical change (slice-insert `cards[i:i]=[...]`, or set a card). The repo and live are kept in sync,
  so after editing `gen_dashboard.py` + regenerating, the live `python_transform` makes the same change.
- Installed custom cards used: Mushroom, Bubble Card, card-mod, mini-graph-card (HACS). State-dependent
  colour needs a `mushroom-template-card` (templated `icon_color`), not a plain tile's static `color`.

## Integrations & HACS

- Install/remove HACS repos with `ha_manage_hacs` (download/remove); most need a `ha_restart` to load.
- Removing an integration: delete its config entry (`ha_remove_helpers_integrations`) and clean orphan
  entities (`ha_remove_entity`) before/after uninstalling the HACS repo.
- **RoboVac note:** the 30C (T2118) is on the **Eufy Clean** integration (`jeppesens/eufy-clean`,
  `robovac_mqtt`) — reliable for *reading* state but it **can't reliably start** this legacy model from
  HA. Scheduling the clean is done in the Eufy app; HA monitors (battery/error) only. The old local
  `damacus/robovac` was removed (flaky local-Tuya connection).

## Restore paths (see `configs/homeassistant/README.md`)

1. HA's own encrypted backup tarball (full + fast) — keep the **encryption key** in the vault.
2. This repo (granular + diffable) — dashboards redeploy via HA-MCP; `automations.yaml` can drop into
   `/config/automations.yaml`.

## Files

- `configs/homeassistant/gen_ha_export.py` — generator for automations/helpers/scripts/energy.
- `configs/homeassistant/dashboards/gen_dashboard.py` — generator for `home.json`.
- `configs/homeassistant/README.md` — what's tracked, restore paths, Prometheus bridge.
- `configs/homeassistant/ha-config.sh` — manage HA from nuc2 over SSH (status, restart, deploy the
  YAML-only Prometheus bridge). `haos-vm.sh` creates the VM; `verify-ha.sh` health-checks.
- `runbooks/ha-mcp-cloudflared.md` — how the HA-MCP connection is wired. `runbooks/eufy-ha.md` — cameras.
- `configs/homeassistant/sensors-to-buy.md` — rental-friendly Zigbee shopping list.

## Gotchas

- `ha_config_set_automation` rejects a config that includes `id` without `entity_id` (that would
  duplicate) — omit `id` to create; pass `entity_id` + `config_hash` to update.
- A `numeric_state` trigger re-arms on `unavailable`/restart — gate with a time condition or a
  `from_state` guard where a false fire is costly (lights aren't; a dawn-light false-fire is — the
  office lux automation is gated to afternoon for exactly this).
- After a `ha_restart`, the HA-MCP server goes down with HA for 1–5 min; re-fetch the key afterwards.
