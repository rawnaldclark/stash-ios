#!/usr/bin/env python3
"""Writes the source that AltStore and SideStore read: which versions of Stash there are, and where they are.

    altstore_source.py <Stash.ipa> <its download address> <what is new, a text file> <source.json>

What the source says of the app is read from the .ipa itself: AltStore compares the two, and refuses an app whose
permissions differ. The versions source.json already lists stay under the new one (the first is the newest for AltStore,
whatever the dates say), and a build listed again takes its own place.
https://faq.altstore.io/developers/make-a-source
"""
import datetime
import json
import os
import plistlib
import re
import struct
import sys
import zipfile

ABOUT = {
    "name": "Stash",
    "subtitle": "Your music, on your phone",
    "description": "Stash for iPhone.",
    "iconURL": "https://stashfm.app/apple-touch-icon.png",
    "website": "https://stashfm.app",
}
APP = {
    "developerName": "Stash",
    "subtitle": "Your music, on your phone",
    "localizedDescription": "Brings your Spotify and YouTube Music library onto your phone, and plays it offline.",
    "iconURL": "https://stashfm.app/apple-touch-icon.png",
    "category": "entertainment",
}
# AltStore asks for every entitlement but these two, which any signed app has.
GIVEN = {"com.apple.developer.team-identifier", "application-identifier"}
SIGNED_ENTITLEMENTS = b"\xfa\xde\x71\x71"  # what the signature starts its entitlements with, then their length


def entitlements(binary):
    found, at = set(), binary.find(SIGNED_ENTITLEMENTS)
    while at >= 0:
        length = struct.unpack(">I", binary[at + 4:at + 8])[0]
        try:
            found |= set(plistlib.loads(binary[at + 8:at + length]))
        except Exception:
            pass  # the same four bytes, by chance, in the program
        at = binary.find(SIGNED_ENTITLEMENTS, at + 4)
    return found - GIVEN


def read(ipa):
    """The app's own words: its Info.plist, and what it and its extensions may do."""
    with zipfile.ZipFile(ipa) as z:
        infos = [n for n in z.namelist() if re.fullmatch(r"Payload/[^/]+\.app/(PlugIns/[^/]+\.appex/)?Info\.plist", n)]
        app = [n for n in infos if "/PlugIns/" not in n]
        if len(app) != 1:
            raise SystemExit(f"{ipa}: expected one app, found {len(app)}")
        privacy, rights = {}, set()
        for name in infos:
            info = plistlib.loads(z.read(name))
            privacy.update({k: v for k, v in info.items() if k.endswith("UsageDescription")})
            rights |= entitlements(z.read(name[:-len("Info.plist")] + info["CFBundleExecutable"]))
        return plistlib.loads(z.read(app[0])), {"entitlements": sorted(rights), "privacy": privacy}


def source(ipa, address, news, before, today):
    info, permissions = read(ipa)
    version = {
        "version": info["CFBundleShortVersionString"],
        "buildVersion": info["CFBundleVersion"],
        "date": today,
        "localizedDescription": news.strip(),
        "downloadURL": address,
        "size": os.path.getsize(ipa),
        "minOSVersion": info["MinimumOSVersion"],
    }
    this = (version["version"], version["buildVersion"])
    older = [v for a in before.get("apps", []) if a["bundleIdentifier"] == info["CFBundleIdentifier"] for v in a["versions"]
             if (v["version"], v["buildVersion"]) != this]
    return {**ABOUT, "apps": [{
        "name": info["CFBundleDisplayName"], "bundleIdentifier": info["CFBundleIdentifier"], **APP,
        "versions": [version] + older, "appPermissions": permissions,
    }]}


def main():
    if len(sys.argv) != 5:
        raise SystemExit(__doc__)
    ipa, address, news, out = sys.argv[1:]
    if not address.startswith("https://"):
        raise SystemExit("the download address must start with https://")
    before = json.load(open(out, encoding="utf-8")) if os.path.exists(out) else {}
    made = source(ipa, address, open(news, encoding="utf-8").read(), before, datetime.date.today().isoformat())
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(made, f, indent=2, ensure_ascii=False)
        f.write("\n")
    app = made["apps"][0]
    print(f"{app['name']} {app['versions'][0]['version']} ({app['versions'][0]['buildVersion']}), {len(app['versions'])} in all")


if __name__ == "__main__":
    main()
