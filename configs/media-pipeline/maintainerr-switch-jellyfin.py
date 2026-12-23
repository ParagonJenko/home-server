#!/usr/bin/env python3
"""maintainerr-switch-jellyfin.py — move Maintainerr from Plex to Jellyfin without losing "Keep"s.

Run ONCE, on nuc1, while Plex is still running (runbooks/plex-retirement.md):

  python3 configs/media-pipeline/maintainerr-switch-jellyfin.py            # dry run: changes nothing
  python3 configs/media-pipeline/maintainerr-switch-jellyfin.py --apply    # do it

Why a script: Maintainerr's own switch DELETES every exclusion, i.e. every title someone pressed
🟢 Keep on. Exclusions are stored under Plex ids, which mean nothing to Jellyfin. So this first turns
each one into a 'keep' tag in Radarr/Sonarr — which the cleanup rules already honour, and which
outlives any media server — and only then switches.

Order: read exclusions -> tag them -> check the tags stuck -> check Jellyfin answers -> switch.
If any title can't be tagged it stops BEFORE switching and lists it (--accept-lost overrides).

After it, every cleanup rule is switched OFF until you pick its Jellyfin library in the Maintainerr
UI, so nothing can be deleted by surprise. Safe to re-run.

Keys: Radarr/Sonarr keys are read from Maintainerr. For Jellyfin it logs in with the admin saved in
configs/jellyfin/.env and creates an API key named "Maintainerr" (or set JELLYFIN_API_KEY).
Stdlib only.
"""
import argparse
import importlib.util
import json
import os
import sys
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
PIPELINE = "http://media-pipeline.home.alexjenkinson.com"
MAINTAINERR = os.environ.get("MAINTAINERR_URL", f"{PIPELINE}:6246").rstrip("/")
RADARR = os.environ.get("RADARR_URL", f"{PIPELINE}:7878").rstrip("/")
SONARR = os.environ.get("SONARR_URL", f"{PIPELINE}:8989").rstrip("/")
JELLYFIN = os.environ.get("JELLYFIN_URL", "http://jellyfin-lxc.home.alexjenkinson.com:8096").rstrip("/")
ARR = {"movie": ("Radarr", RADARR, "movie", "tmdbId", "tmdb"),
       "show": ("Sonarr", SONARR, "series", "tvdbId", "tvdb")}


def die(msg):
    sys.exit(f"!! {msg}")


def call(method, url, body=None, headers=None, timeout=60):
    """Return parsed JSON (None for an empty body). Any failure stops the script."""
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Content-Type": "application/json", "Accept": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read().decode()
            return json.loads(raw) if raw.strip() else None
    except urllib.error.HTTPError as e:
        die(f"{method} {url} -> HTTP {e.code}: {e.read()[:300]!r}")
    except (OSError, ValueError) as e:
        die(f"{method} {url} -> {e}")


def mt(method, path, body=None):
    return call(method, MAINTAINERR + path, body)


def read_exclusions(expected):
    """Every exclusion row. The API only lists them per rule group (plus the global ones)."""
    groups = mt("GET", "/api/rules")
    if not isinstance(groups, list):
        die("Maintainerr did not return its rule groups")
    rows = {}
    for gid in [g["id"] for g in groups] or [1]:       # any id returns the global exclusions
        got = mt("GET", f"/api/rules/exclusion?rulegroupId={gid}")
        if not isinstance(got, list):
            die(f"Maintainerr could not list the exclusions of rule group {gid}")
        rows.update({r["id"]: r for r in got})
    if len(rows) < expected:
        die(f"Maintainerr holds {expected} exclusions but only {len(rows)} could be read — not switching")
    return list(rows.values())


def resolve(row):
    """Exclusion -> (kind, provider id, title), or (None, reason, label). Seasons/episodes -> their show."""
    label = f"Plex id {row.get('mediaServerId')}"
    meta = mt("GET", f"/api/media-server/meta/{row['mediaServerId']}")
    if meta and meta.get("type") in ("season", "episode"):
        up = meta.get("grandparentId") if meta["type"] == "episode" else meta.get("parentId")
        meta = mt("GET", f"/api/media-server/meta/{up}") if up else None
    if not meta or meta.get("type") not in ARR:
        return None, "no longer in Plex", label
    ids = (meta.get("providerIds") or {}).get(ARR[meta["type"]][4]) or []
    title = meta.get("title") or label
    return (meta["type"], str(ids[0]), title) if ids else (None, "Plex has no TMDB/TVDB id for it", title)


def arr_key(kind):
    cfg = mt("GET", f"/api/settings/{'radarr' if kind == 'movie' else 'sonarr'}")
    return cfg[0].get("apiKey") if isinstance(cfg, list) and cfg else None


def tag_titles(kind, wanted, tag, apply):
    """Tag every {provider id: title} with `tag`. Returns the titles that could not be tagged."""
    name, base, res, idkey, _ = ARR[kind]
    key = arr_key(kind)
    if not key:
        return [f"{t} ({name} isn't connected in Maintainerr)" for t in wanted.values()]
    h, api = {"X-Api-Key": key}, f"{base}/api/v3"
    items = {str(i.get(idkey)): i for i in call("GET", f"{api}/{res}", headers=h)}
    tag_id = next((t["id"] for t in call("GET", f"{api}/tag", headers=h) if t["label"].lower() == tag), None)
    lost = [f"{t} (not in {name})" for pid, t in wanted.items() if pid not in items]
    todo = [items[p]["id"] for p in wanted if p in items and tag_id not in items[p].get("tags", [])]
    print(f"  {name}: {len(wanted)} kept title(s) — {len(wanted) - len(lost) - len(todo)} already tagged '{tag}', "
          f"{len(todo)} to tag, {len(lost)} not found")
    if apply and todo:
        if tag_id is None:
            tag_id = call("POST", f"{api}/tag", {"label": tag}, h)["id"]
        call("PUT", f"{api}/{res}/editor", {f"{res}Ids" if res == "series" else "movieIds": todo,
                                            "tags": [tag_id], "applyTags": "add"}, h)
        now = {i["id"]: i.get("tags", []) for i in call("GET", f"{api}/{res}", headers=h)}
        if any(tag_id not in now.get(i, []) for i in todo):
            die(f"{name} accepted the '{tag}' tag but it isn't on every title — not switching")
        print(f"  {name}: tagged {len(todo)}, checked")
    return lost


def jellyfin_key(apply):
    """JELLYFIN_API_KEY, else the existing 'Maintainerr' key, else create it. None = would create."""
    if os.environ.get("JELLYFIN_API_KEY"):
        return os.environ["JELLYFIN_API_KEY"]
    spec = importlib.util.spec_from_file_location("jf", os.path.join(HERE, "../jellyfin/setup-jellyfin.py"))
    jfmod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(jfmod)
    env = jfmod.load_env()
    if not env.get("JELLYFIN_ADMIN_PASS"):
        die("no Jellyfin login: put JELLYFIN_ADMIN_USER / JELLYFIN_ADMIN_PASS in configs/jellyfin/.env, "
            "or set JELLYFIN_API_KEY (Jellyfin -> Dashboard -> API Keys)")
    jf = jfmod.Jellyfin(JELLYFIN)
    try:
        jf.token = jf.call("POST", "/Users/AuthenticateByName", {
            "Username": env.get("JELLYFIN_ADMIN_USER", "admin"), "Pw": env["JELLYFIN_ADMIN_PASS"]})["AccessToken"]
    except OSError as e:
        die(f"Jellyfin at {JELLYFIN} -> {e}")

    def find():
        return next((k["AccessToken"] for k in jf.call("GET", "/Auth/Keys")["Items"]
                     if k.get("AppName") == "Maintainerr"), None)
    key = find()
    if not key and apply:
        jf.call("POST", "/Auth/Keys", query={"app": "Maintainerr"})
        key = find()
    return key


def connect_jellyfin(key):
    r = mt("POST", "/api/settings/jellyfin", {"jellyfin_url": JELLYFIN, "jellyfin_api_key": key})
    if not r or r.get("code") != 1:
        die(f"Maintainerr would not save the Jellyfin connection: {r}. Fix it, then re-run this script.")


def finish():
    libs = mt("GET", "/api/media-server/libraries") or []
    print("\nMaintainerr is on Jellyfin. Libraries: " + (", ".join(l["title"] for l in libs) or "NONE — check Jellyfin"))
    off = [g["name"] for g in mt("GET", "/api/rules") or [] if not g.get("isActive")]
    if off:
        print("\nThese rules are OFF until you edit each one in the Maintainerr UI — choose its Jellyfin\n"
              "library, tick Active, Save:")
        print("\n".join(f"  - {n}" for n in off))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--apply", action="store_true", help="make the changes (default: dry run)")
    ap.add_argument("--keep-tag", default="keep", help="tag the cleanup rules honour (default 'keep')")
    ap.add_argument("--accept-lost", action="store_true", help="switch even if some kept titles can't be tagged")
    args = ap.parse_args()
    print(f"Maintainerr {MAINTAINERR} — {'APPLY' if args.apply else 'DRY RUN (nothing changes)'}")

    settings = mt("GET", "/api/settings") or {}
    server = settings.get("media_server_type")
    if server == "jellyfin":                               # re-run: finish a half-done switch, or just report
        if not settings.get("jellyfin_url"):
            print("already switched, but Jellyfin isn't connected yet")
            if not args.apply:
                return print("dry run: --apply would connect it")
            connect_jellyfin(jellyfin_key(True))
        return finish()
    if server != "plex":
        die(f"Maintainerr's media server is {server!r}, expected 'plex'. If that's None, this is still the "
            "old 2.x version — deploy the new image first (runbooks/plex-retirement.md)")
    if not mt("GET", "/api/media-server/libraries"):
        die("Maintainerr can't read Plex. Plex must still be running for this step — start CT 220 and re-run")

    preview = mt("GET", "/api/settings/media-server/switch/preview/jellyfin")
    rows = read_exclusions(preview["dataToBeCleared"]["exclusions"])
    print(f"\n{len(rows)} exclusion(s) (titles someone chose to Keep):")
    wanted, lost = {"movie": {}, "show": {}}, []
    for row in rows:
        kind, pid, title = resolve(row)
        if pid == "no longer in Plex":                     # rule out a Plex hiccup before believing it
            kind, pid, title = resolve(row)
        if kind:
            wanted[kind][pid] = title
        elif pid != "no longer in Plex":                   # gone from the library = nothing left to protect
            lost.append(f"{title} ({pid})")
        else:
            print(f"  skipping {title}: {pid}")
    if not mt("GET", "/api/media-server/libraries"):
        die("Plex stopped answering part-way — not switching. Re-run when it's back")
    for kind, titles in wanted.items():
        if titles:
            lost += tag_titles(kind, titles, args.keep_tag, args.apply)
    if lost:
        print("\nThese would LOSE their protection:\n" + "\n".join(f"  - {t}" for t in lost))
        if not args.accept_lost:
            die("not switching. Tag them by hand, or re-run with --accept-lost if you don't mind")

    mig = preview.get("ruleMigration") or {}
    print(f"\nrules: {mig.get('migratableRules', 0)} of {mig.get('totalRules', 0)} carry over to Jellyfin")
    for d in mig.get("skippedDetails") or []:
        print(f"  - '{d['ruleGroupName']}' would lose a condition: {d['reason']}")
    if mig.get("skippedRules"):
        die("a rule with a missing condition could delete more than you meant — not switching. Remove that "
            "condition or that rule in the Maintainerr UI, then re-run")

    key = jellyfin_key(args.apply)
    if key:
        test = mt("POST", "/api/settings/jellyfin/test", {"jellyfin_url": JELLYFIN, "jellyfin_api_key": key})
        if not test or test.get("code") != 1:
            die(f"Maintainerr can't reach Jellyfin at {JELLYFIN}: {test} — not switching")
        print("Jellyfin: Maintainerr can reach it")
    else:
        print("Jellyfin: login works; --apply will create an API key named 'Maintainerr'")
    if not args.apply:
        return print("\ndry run complete — nothing changed. Re-run with --apply.")

    r = mt("POST", "/api/settings/media-server/switch", {"targetServerType": "jellyfin", "migrateRules": True})
    if not r or r.get("code") != 1:
        die(f"switch failed, still on Plex: {r}")
    connect_jellyfin(key)
    finish()


if __name__ == "__main__":
    main()
