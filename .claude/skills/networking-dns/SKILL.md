---
name: networking-dns
description: >-
  Networking, addressing and DNS for the homelab — DHCP reservations, AdGuard DNS rewrites, the Nginx
  reverse proxy (front/backend names, wildcard TLS), and adding a new reachable or proxied service.
  Use for anything about IPs, MACs, DNS names, AdGuard, nginx routing, or reaching a service by name.
---

# Networking & DNS

Internal naming is `*.home.alexjenkinson.com`, resolved by **AdGuard on the Pi** (`192.168.1.4`) —
split-horizon on the LAN or over Tailscale; nothing is port-forwarded (R20/R23). Names resolve with the
WAN unplugged (R14).

## Source-of-truth files (update in the same change — R2)

- **`network.md`** — the addressing plan, the **address register** (every device: kind, reserved IP, MAC,
  names, notes) and the **DNS rewrite groups**. This is the authority for IP/MAC/DNS.
- **`services.md`** — the service map and the **Nginx routing table** (front name → backend).
- **`quick-reference.md`** — glanceable URLs/IPs (keep in sync when you add a service).

## Addressing plan (R13: no fixed IPs in service configs)

- Router `192.168.1.1/24`. **Static infra `.2`–`.19`** (set on the device): nuc1 `.2`, nuc2 `.3`, pi `.4`,
  pbs `.5`, switch `.6`, AP `.7`. **Reservations `.20`–`.39`** (DHCP reservation by MAC): containers +
  cameras + IoT. **Dynamic `.40`–`.253`**: phones/TVs.
- A new container/camera/IoT device gets the **next free `.20`–`.39`** reserved against its MAC in
  `network.md`. Services address each other **by name**, never by IP — the only literal IP a config may
  contain is the Pi resolver.
- Router's handed-out DNS = the Pi, secondary empty (R14). Reservations are the interim for R15 (dedicated
  router is ON HOLD).

## DNS rewrites — three groups, all required

In `network.md` → "DNS rewrite groups":
1. **Front names → Nginx** (`.20`): every proxied service's public name.
2. **Backend names → the container's own IP**: so Nginx doesn't loop back to itself.
3. **Hosts & cameras → their own IP**: `cam-*`, `homeassistant`, `nuc1/2`, `pbs`, `pi`, `robovac`, …

Apply them with **`configs/pi/adguard-rewrites.py`** (reads `network.md`, pushes over the AdGuard API;
`--apply` to write, `--check` to verify, dry-run by default) — it runs **on the Pi** (AdGuard is at
`127.0.0.1:8081` there). Shortcut: `asquared dns`. Creds via env or a gitignored `adguard.creds`.

## Nginx reverse proxy (`configs/nginx/homelab.conf`, LXC 240 `.20`)

- Routes by `Host:` header; backends addressed **by name** through the Pi resolver with the **variable
  `proxy_pass` form** (`set $backend …; proxy_pass http://$backend:PORT;`) so Nginx honours DNS TTL (a
  bare hostname is cached forever).
- HTTPS :443 with a Let's Encrypt **wildcard `*.home.alexjenkinson.com`** (issued by
  `configs/nginx/enable-tls.sh` via Cloudflare DNS-01, auto-renewed). :80 → :443. TLS terminates at the
  proxy; nginx→backend stays plain HTTP on the LAN.
- The resolver line uses a `{{PI_IP}}` placeholder → `192.168.1.4` at deploy (the one allowed literal IP).

## Adding a new proxied service (end to end)

1. Reserve its IP in `network.md` (address register) if it's a new guest.
2. Add **front → Nginx** and **backend → container** names to the two DNS rewrite groups in `network.md`.
3. Add a `server {}` block to `configs/nginx/homelab.conf` (copy an existing one; websockets need the
   `Upgrade`/`Connection` headers).
4. Add the row to `services.md` routing table and `quick-reference.md`.
5. Commit + push. Deploy: push `homelab.conf` to LXC 240, `sed` the `{{PI_IP}}`, `nginx -t && nginx -s
   reload`; apply rewrites (`asguard`/`adguard-rewrites.py --apply` on the Pi). Give Alex the commands.

## Other reachable-but-not-proxied

- Home Assistant (`:80`), AMP, and the admin UIs (Grafana/Prometheus/AdGuard/Proxmox/PBS) are reached
  directly by IP/name, not through nginx — see `quick-reference.md`.
- Static start page: `start.home.alexjenkinson.com` is served by nginx from `configs/nginx/startpage/`
  (not a proxy) — a new-tab dashboard of homelab + ideaSquared links.

## Gotchas

- The shell on a box reaches package registries + GitHub via the allowlist; other outbound HTTP is
  usually blocked — don't rely on arbitrary `curl` in deploy scripts.
- `adguard-rewrites.py` must run where it can reach AdGuard (the Pi) — a run on nuc1 hits
  `127.0.0.1:8081` and fails with connection refused.
- Cameras are Eufy/Anker (OUI `04:17:B6`); the living-room cam is a different vendor — confirm RTSP paths
  when touching Frigate (`runbooks/cameras.md`).
