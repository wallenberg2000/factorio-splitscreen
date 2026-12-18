#!/usr/bin/env python3
"""Add the "Factorio Split-Screen" shortcut to Steam, with Steam Input turned off,
so nobody has to do it by hand in Desktop Mode.

Steam must NOT be running (it rewrites both files when it exits). Usage:
    steam-shortcut.py <path to gaming-mode.sh> [--name "Factorio Split-Screen"] [--options "--new"]
    steam-shortcut.py --remove "<shortcut name>"
    steam-shortcut.py --factorio-launch-options "<COUCH_HOME>/start.sh %command%"

- shortcuts.vdf (binary VDF): adds the shortcut if no shortcut with that name exists.
- localconfig.vdf (text VDF): apps/<shortcut id>/UseSteamControllerConfig = "0"
  (per-game "Disable Steam Input", which PartyDeck needs).
Both files are backed up next to themselves (*.bak-factorio-splitscreen) first.
Works for every Steam user found under ~/.local/share/Steam/userdata.
"""
import binascii
import os
import shutil
import struct
import sys
from pathlib import Path

STEAM = Path.home() / ".local/share/Steam"


# ---- binary VDF (shortcuts.vdf) -------------------------------------------------
def _read_cstr(b, i):
    j = b.index(b"\x00", i)
    return b[i:j].decode("utf-8", "replace"), j + 1


def parse_bvdf(b, i=0):
    d = {}
    while True:
        t = b[i]
        i += 1
        if t == 0x08:
            return d, i
        key, i = _read_cstr(b, i)
        if t == 0x00:
            d[key], i = parse_bvdf(b, i)
        elif t == 0x01:
            d[key], i = _read_cstr(b, i)
        elif t == 0x02:
            d[key] = struct.unpack_from("<i", b, i)[0]
            i += 4
        else:
            raise ValueError(f"unknown binary VDF type {t:#x} at {i}")


def dump_bvdf(d):
    out = bytearray()
    for k, v in d.items():
        kb = k.encode() + b"\x00"
        if isinstance(v, dict):
            out += b"\x00" + kb + dump_bvdf(v)
        elif isinstance(v, int):
            out += b"\x02" + kb + struct.pack("<i", v)
        else:
            out += b"\x01" + kb + str(v).encode() + b"\x00"
    return bytes(out + b"\x08")


def shortcut_id(exe, name):
    """Steam's id for a non-Steam shortcut, as the signed 32-bit int Steam stores."""
    u = (binascii.crc32((exe + name).encode()) & 0xFFFFFFFF) | 0x80000000
    return struct.unpack("<i", struct.pack("<I", u))[0]


def add_shortcut(path, exe_path, name, options=""):
    exe = f'"{exe_path}"'
    start_dir = f'"{os.path.dirname(exe_path)}/"'
    if path.exists():
        root, _ = parse_bvdf(path.read_bytes(), 0)
    else:
        root = {"shortcuts": {}}
    shortcuts = root.setdefault("shortcuts", {})
    for entry in shortcuts.values():
        entry_name = entry.get("AppName", entry.get("appname", ""))
        if entry_name == name:
            sid = entry.get("appid", shortcut_id(exe, name))
            if "Exe" in entry:
                entry["Exe"] = exe
            else:
                entry["exe"] = exe
            if "StartDir" in entry:
                entry["StartDir"] = start_dir
            entry["LaunchOptions"] = options
            print(f"[steam] Shortcut '{name}' already exists ({sid}); path updated.")
            return sid, root
    sid = shortcut_id(exe, name)
    shortcuts[str(len(shortcuts))] = {
        "appid": sid,
        "AppName": name,
        "Exe": exe,
        "StartDir": start_dir,
        "icon": "",
        "ShortcutPath": "",
        "LaunchOptions": options,
        "IsHidden": 0,
        "AllowDesktopConfig": 1,
        "AllowOverlay": 1,
        "OpenVR": 0,
        "Devkit": 0,
        "DevkitGameID": "",
        "DevkitOverrideAppID": 0,
        "LastPlayTime": 0,
        "FlatpakAppID": "",
        "tags": {},
    }
    print(f"[steam] Added shortcut '{name}' ({sid}).")
    return sid, root


# ---- text VDF (localconfig.vdf): only the small edit we need ----------------------
def disable_steam_input(path, sid):
    text = path.read_text(encoding="utf-8")
    key = f'"{sid}"'
    lines = text.split("\n")
    # Find the top-level "apps" block (one tab of indentation inside UserLocalConfigStore).
    try:
        apps = next(i for i, l in enumerate(lines) if l == '\t"apps"' and lines[i + 1] == "\t{")
    except StopIteration:
        apps = None
    if apps is None:
        # Add an apps block before the final closing brace.
        end = max(i for i, l in enumerate(lines) if l == "}")
        lines[end:end] = ['\t"apps"', "\t{", "\t}"]
        apps = end
    # Look for an existing entry for this shortcut inside the apps block.
    depth, i = 0, apps + 1
    while i < len(lines):
        l = lines[i]
        if l.strip() == "{":
            depth += 1
        elif l.strip() == "}":
            depth -= 1
            if depth == 0:
                break
        elif depth == 1 and l.strip() == key:
            # Existing entry: set or add the key inside it.
            j = i + 2
            while lines[j].strip() != "}":
                if lines[j].strip().startswith('"UseSteamControllerConfig"'):
                    lines[j] = '\t\t\t"UseSteamControllerConfig"\t\t"0"'
                    break
                j += 1
            else:
                lines.insert(j, '\t\t\t"UseSteamControllerConfig"\t\t"0"')
            path.write_text("\n".join(lines), encoding="utf-8")
            print("[steam] Steam Input turned off for the shortcut (entry updated).")
            return
        i += 1
    lines[apps + 2:apps + 2] = [f"\t\t{key}", "\t\t{", '\t\t\t"UseSteamControllerConfig"\t\t"0"', "\t\t}"]
    path.write_text("\n".join(lines), encoding="utf-8")
    print("[steam] Steam Input turned off for the shortcut.")


def remove_shortcut(path, name):
    """Remove shortcuts with this name; Steam numbers the entries 0, 1, 2, ..."""
    if not path.exists():
        return
    root, _ = parse_bvdf(path.read_bytes(), 0)
    old = list(root.get("shortcuts", {}).values())
    keep = [e for e in old if e.get("AppName", e.get("appname", "")) != name]
    if len(keep) == len(old):
        return
    root["shortcuts"] = {str(i): e for i, e in enumerate(keep)}
    shutil.copy2(path, path.with_name(path.name + ".bak-factorio-splitscreen"))
    path.write_bytes(dump_bvdf(root))
    print(f"[steam] Removed shortcut '{name}'.")


def set_launch_options(path, appid, value):
    """Set a Steam game's launch options (UserLocalConfigStore/Software/Valve/Steam/apps/<id>)."""
    lines = path.read_text(encoding="utf-8").split("\n")
    t5 = "\t" * 5
    hits = [i for i, l in enumerate(lines) if l == f'{t5}"{appid}"' and i + 1 < len(lines) and lines[i + 1] == t5 + "{"]
    if len(hits) != 1:
        print(f"[steam] Could not find app {appid} in {path.name} ({len(hits)} matches); launch options not set.")
        return False
    start = hits[0] + 2
    j = start
    while lines[j] != t5 + "}":
        if lines[j].startswith(t5 + '\t"LaunchOptions"'):
            del lines[j]
            continue
        j += 1
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    lines.insert(start, f'{t5}\t"LaunchOptions"\t\t"{escaped}"')
    path.write_text("\n".join(lines), encoding="utf-8")
    print(f"[steam] Launch options of app {appid} set to: {value}")
    return True


def main():
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 2
    if args[0] == "--remove":
        for user in [p for p in (STEAM / "userdata").glob("*") if p.name.isdigit() and p.name != "0"]:
            remove_shortcut(user / "config" / "shortcuts.vdf", args[1])
        return 0
    if args[0] == "--factorio-launch-options":
        ok = True
        for user in [p for p in (STEAM / "userdata").glob("*") if p.name.isdigit() and p.name != "0"]:
            lc = user / "config" / "localconfig.vdf"
            if lc.exists():
                shutil.copy2(lc, lc.with_name(lc.name + ".bak-factorio-splitscreen"))
                ok = set_launch_options(lc, 427520, args[1]) and ok
        return 0 if ok else 1
    exe_path = os.path.abspath(args[0])
    name = "Factorio Split-Screen"
    if "--name" in args:
        name = args[args.index("--name") + 1]
    options = args[args.index("--options") + 1] if "--options" in args else ""
    users = [p for p in (STEAM / "userdata").glob("*") if p.name.isdigit() and p.name != "0"]
    if not users:
        print("[steam] No Steam user found; skipping.")
        return 1
    for user in users:
        cfg = user / "config"
        cfg.mkdir(parents=True, exist_ok=True)
        sc = cfg / "shortcuts.vdf"
        lc = cfg / "localconfig.vdf"
        for f in (sc, lc):
            if f.exists():
                shutil.copy2(f, f.with_name(f.name + ".bak-factorio-splitscreen"))
        sid, root = add_shortcut(sc, exe_path, name, options)
        sc.write_bytes(dump_bvdf(root))
        if lc.exists():
            disable_steam_input(lc, sid)
        else:
            print(f"[steam] {lc} missing; Steam Input must be turned off by hand.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
