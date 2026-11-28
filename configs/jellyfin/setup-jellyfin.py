#!/usr/bin/env python3
"""setup-jellyfin.py — configure Jellyfin entirely over its API, so there's no web wizard.

  python3 configs/jellyfin/setup-jellyfin.py            # dry run: shows what would change
  python3 configs/jellyfin/setup-jellyfin.py --apply    # write

What it does (idempotent — safe to re-run):
  1. Completes the first-run wizard: en-GB / GB metadata, creates the admin user,
     remote access on, UPnP off.
  2. Turns on Intel Quick Sync: QSV on /dev/dri/renderD128, hardware decode for every
     codec the N150 can do (incl. HEVC/VP9 10-bit, AV1), hardware encode, VPP tone mapping.
  3. Network: trusts Nginx as a proxy, and treats the LAN and the Tailscale range
     (100.64.0.0/10) as local, so tailnet clients aren't bitrate-limited as "remote".
  4. Adds the Movies (/library/movies) and Shows (/library/tv) libraries and scans them.

Settings it writes are only touched if Jellyfin reports that key, so a renamed field in a
future release is skipped with a warning instead of breaking the run.

Config comes from .env next to this file (gitignored), or the environment:
  JELLYFIN_URL=http://jellyfin-lxc.home.alexjenkinson.com:8096   # default: CT 221's IP via pct
  JELLYFIN_ADMIN_USER=admin
  JELLYFIN_ADMIN_PASS=...      # generated + saved here on first run if missing — copy it to your vault (R21)
Stdlib only. Run on nuc1 (needs to reach the LXC on :8096).
"""
import argparse, json, os, secrets, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ENV_PATH = os.path.join(HERE, ".env")
CTID = os.environ.get("JELLYFIN_CTID", "221")
RENDER = "/dev/dri/renderD128"
NGINX_IP = "192.168.1.20"           # Nginx has no backend name of its own (network.md)
LOCAL_SUBNETS = ["192.168.1.0/24", "100.64.0.0/10"]
LIBRARIES = [("Movies", "movies", "/library/movies"), ("Shows", "tvshows", "/library/tv")]

ENCODING = {
    "HardwareAccelerationType": "qsv",
    "QsvDevice": RENDER,
    "VaapiDevice": RENDER,
    "EnableHardwareEncoding": True,
    "HardwareDecodingCodecs": ["h264", "hevc", "mpeg2video", "vc1", "vp8", "vp9", "av1"],
    "EnableDecodingColorDepth10Hevc": True,
    "EnableDecodingColorDepth10Vp9": True,
    "PreferSystemNativeHwDecoder": True,
    "EnableTonemapping": True,
    "EnableVppTonemapping": True,
    # Low-power (VDEnc) encoders need GuC/HuC firmware loaded on the host. Leave off unless
    # verify-jellyfin.sh's encode test fails — see the note it prints.
    "EnableIntelLowPowerH264HwEncoder": False,
    "EnableIntelLowPowerHevcHwEncoder": False,
    # Most clients play H.264; HEVC/AV1 *output* only helps on clients you know handle it.
    "AllowHevcEncoding": False,
    "AllowAv1Encoding": False,
}
SERVER = {"UICulture": "en-GB", "MetadataCountryCode": "GB", "PreferredMetadataLanguage": "en"}
NETWORK = {"KnownProxies": [NGINX_IP], "LocalNetworkSubnets": LOCAL_SUBNETS}

C = {"ok": "\033[1;92m", "warn": "\033[1;93m", "run": "\033[1;96m", "save": "\033[30;103m", "z": "\033[0m"}
if not sys.stdout.isatty() or os.environ.get("NO_COLOR"):
    C = {k: "" for k in C}


def say(m): print(f"{C['run']}==>{C['z']} {m}")
def ok(m): print(f"{C['ok']}{m}{C['z']}")
def warn(m): print(f"{C['warn']}{m}{C['z']}")


def load_env():
    env = {}
    if os.path.exists(ENV_PATH):
        for line in open(ENV_PATH):
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip()
    env.update({k: v for k, v in os.environ.items() if k.startswith("JELLYFIN_")})
    return env


def upsert_env(key, value):
    lines = open(ENV_PATH).read().splitlines() if os.path.exists(ENV_PATH) else []
    for i, ln in enumerate(lines):
        if ln.startswith(key + "="):
            lines[i] = f"{key}={value}"
            break
    else:
        lines.append(f"{key}={value}")
    with open(ENV_PATH, "w") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(ENV_PATH, 0o600)


def default_url():
    """No JELLYFIN_URL set: ask Proxmox for CT 221's address (works before DNS is wired)."""
    try:
        out = subprocess.run(["pct", "exec", CTID, "--", "hostname", "-I"],
                             capture_output=True, text=True, timeout=15, check=True).stdout.split()
        if out:
            return f"http://{out[0]}:8096"
    except Exception:
        pass
    return "http://jellyfin-lxc.home.alexjenkinson.com:8096"


class Jellyfin:
    def __init__(self, url):
        self.url, self.token = url.rstrip("/"), None

    def auth_header(self):
        h = 'MediaBrowser Client="home-server", Device="setup-jellyfin", DeviceId="setup-jellyfin", Version="1.0"'
        return h + (f', Token="{self.token}"' if self.token else "")

    def call(self, method, path, payload=None, query=None):
        url = self.url + path + ("?" + urllib.parse.urlencode(query) if query else "")
        data = json.dumps(payload).encode() if payload is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Content-Type", "application/json")
        req.add_header("Authorization", self.auth_header())
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                body = r.read()
                return json.loads(body) if body.strip() else None
        except urllib.error.HTTPError as e:
            raise SystemExit(f"!! {method} {path} -> HTTP {e.code}: {e.read()[:300]!r}")

    def wait_up(self, secs=180):
        end = time.time() + secs
        while time.time() < end:
            try:
                return self.call("GET", "/System/Info/Public")
            except (SystemExit, urllib.error.URLError, OSError):
                time.sleep(3)
        raise SystemExit(f"!! Jellyfin not answering at {self.url} after {secs}s — is CT {CTID} running?")


def merge(section, current, wanted):
    """Return (new_dict, changes) — only for keys Jellyfin actually reports."""
    new, changes = dict(current), []
    for k, v in wanted.items():
        if k not in current:
            warn(f"  {section}: '{k}' not reported by this Jellyfin version — skipped")
            continue
        if current[k] != v:
            changes.append(f"  {section}.{k}: {current[k]!r} -> {v!r}")
            new[k] = v
    return new, changes


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--apply", action="store_true", help="write changes (default: dry run)")
    args = ap.parse_args()
    env = load_env()
    jf = Jellyfin(env.get("JELLYFIN_URL") or default_url())
    user = env.get("JELLYFIN_ADMIN_USER", "admin")
    pw = env.get("JELLYFIN_ADMIN_PASS")
    mode = "APPLY" if args.apply else "DRY RUN (pass --apply to write)"
    say(f"Jellyfin at {jf.url} — {mode}")

    info = jf.wait_up()
    ok(f"  up: {info.get('ServerName')} v{info.get('Version')}")

    # 1. first-run wizard -------------------------------------------------------------
    if not info.get("StartupWizardCompleted"):
        say("first-run wizard not completed — completing it over the API")
        if not pw:
            pw = secrets.token_urlsafe(18)
            if args.apply:
                upsert_env("JELLYFIN_ADMIN_USER", user)
                upsert_env("JELLYFIN_ADMIN_PASS", pw)
                print(f"{C['save']} admin login: {user} / {pw} — saved to {ENV_PATH}; copy it to your vault (R21) {C['z']}")
        if args.apply:
            jf.call("POST", "/Startup/Configuration", SERVER)
            jf.call("GET", "/Startup/User")            # initialises the default user record
            jf.call("POST", "/Startup/User", {"Name": user, "Password": pw})
            jf.call("POST", "/Startup/RemoteAccess", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
            jf.call("POST", "/Startup/Complete")
            ok(f"  wizard done — admin user '{user}' created")
        else:
            print(f"  would create admin '{user}' (password generated + saved to .env) and finish the wizard")
            print("  (the rest needs a logged-in admin, so the dry run stops here — re-run with --apply)")
            return
    elif not pw:
        raise SystemExit(f"!! wizard already done but JELLYFIN_ADMIN_PASS isn't in {ENV_PATH} — add it (from your vault) and re-run")

    auth = jf.call("POST", "/Users/AuthenticateByName", {"Username": user, "Pw": pw})
    jf.token = auth["AccessToken"]
    ok(f"  logged in as {user}")

    # 2-3. server / encoding / network config --------------------------------------------
    restart = False
    for section, path, wanted in [("server", "/System/Configuration", SERVER),
                                  ("encoding", "/System/Configuration/encoding", ENCODING),
                                  ("network", "/System/Configuration/network", NETWORK)]:
        new, changes = merge(section, jf.call("GET", path), wanted)
        if not changes:
            ok(f"  {section}: already as wanted")
            continue
        print("\n".join(changes))
        if args.apply:
            jf.call("POST", path, new)
            ok(f"  {section}: saved")
            restart |= section == "network"       # proxy/subnet changes apply on restart

    # 4. libraries --------------------------------------------------------------------
    have = {f["Name"]: f.get("Locations", []) for f in jf.call("GET", "/Library/VirtualFolders")}
    for name, ctype, path in LIBRARIES:
        if name in have:
            ok(f"  library '{name}': exists ({', '.join(have[name])})")
            if path not in have[name]:
                warn(f"    expected {path} in it — fix by hand or delete the library and re-run")
            continue
        print(f"  library '{name}' ({ctype}) -> {path}: will be added")
        if args.apply:
            jf.call("POST", "/Library/VirtualFolders",
                    {"LibraryOptions": {"PathInfos": [{"Path": path}]}},
                    query={"name": name, "collectionType": ctype, "refreshLibrary": "true"})
            ok(f"  library '{name}': added, scan started")

    if restart and args.apply:
        say("restarting Jellyfin so the network settings take effect")
        jf.call("POST", "/System/Restart")
        time.sleep(5)
        jf.wait_up()
    ok("done." if args.apply else "dry run complete — nothing written.")
    if args.apply:
        print(f"Verify: pct exec {CTID} -- bash /opt/jellyfin/verify-jellyfin.sh")


if __name__ == "__main__":
    main()
