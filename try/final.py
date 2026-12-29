"""What the final iPhone file holds, next to the test build that was tried on a real iPhone. The log is public: it never prints a value. final.py <final.ipa> <tried.ipa>"""
import hashlib
import plistlib
import re
import sys
import zipfile

VALUES = ["StashConfigURL", "StashConfigKey", "LastFmKey", "LastFmSecret", "LastFmServer"]


def read(path):
    z = zipfile.ZipFile(path)
    names = {n.split(".app/", 1)[1]: n for n in z.namelist() if ".app/" in n and not n.endswith("/")}
    return {short: z.read(n) for short, n in names.items()}


final, tried = read(sys.argv[1]), read(sys.argv[2])
a, b = plistlib.loads(final["Info.plist"]), plistlib.loads(tried["Info.plist"])
bad = []
for k in ["CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"]:
    print(f"{k}: {a.get(k)} (tried: {b.get(k)})")
if a.get("CFBundleShortVersionString") != "0.2.0" or a.get("CFBundleIdentifier") != b.get("CFBundleIdentifier"):
    bad.append("version or name")
for k in VALUES:
    same = a.get(k) == b.get(k)
    print(f"{k}: {'filled in' if a.get(k) else 'EMPTY'}, {'the same as' if same else 'NOT the same as'} in the build that was tried")
    if not a.get(k) or not same:
        bad.append(k)
others = sorted(k for k in set(a) | set(b) if k not in VALUES and a.get(k) != b.get(k))
print("Other lines of Info.plist that differ:", others)
print("Files only in the final:", sorted(set(final) - set(tried)), "only in the tried:", sorted(set(tried) - set(final)))
print("Files that differ:", sorted(n for n in set(final) & set(tried) if final[n] != tried[n]))
words = lambda d: set(re.findall(rb"[\x20-\x7e]{5,}", d))
x, y = words(final["Stash"]), words(tried["Stash"])
print(f"The program: {len(final['Stash'])} bytes (tried: {len(tried['Stash'])})")
secret = [str(a.get(k) or "\0").encode() for k in VALUES]
show = lambda s: [w.decode()[:110] for w in sorted(s, key=len, reverse=True) if not any(v in w for v in secret)][:14]
print("The test build's counter is in the final:", b"cookies, told" in final["Stash"], "| in the tried:", b"cookies, told" in tried["Stash"] or b" told " in tried["Stash"])
print(f"Text only in the final ({len(x - y)}):", show(x - y))
print(f"Text only in the tried ({len(y - x)}):", show(y - x))
print("Size and SHA-256 of the final .ipa:", len(open(sys.argv[1], "rb").read()), hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
if bad:
    sys.exit("::error::not right: " + ", ".join(bad))
