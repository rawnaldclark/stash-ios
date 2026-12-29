"""Asks Last.fm and Stash's own server one question each with the values an app was built with, and says whether they answered.
The build's log is public, so a value, an address or an answer is never printed: ask_lastfm.py <Info.plist>"""
import hashlib
import json
import plistlib
import sys
import urllib.error
import urllib.parse
import urllib.request

API = "https://ws.audioscrobbler.com/2.0/"


def signature(fields, secret):
    """As the app signs: every field's name and value one after another, by name, then the secret."""
    return hashlib.md5(("".join(k + fields[k] for k in sorted(fields)) + secret).encode()).hexdigest()


def outcome(address, fields, wanted):
    request = urllib.request.Request(address + "?" + urllib.parse.urlencode({**fields, "format": "json"}), headers={"User-Agent": "Stash", "X-Stash-Version": "0"})
    try:
        try:
            with urllib.request.urlopen(request, timeout=20) as answer:
                said = json.load(answer)
        except urllib.error.HTTPError as problem:
            try:
                said = json.load(problem)
            except ValueError:
                return f"refused, status {problem.code}"
        if wanted in said:
            return "works"
        return f"refused, Last.fm's error {int(said['error'])}" if "error" in said else "answered something else"
    except Exception as problem:  # Its text may hold the address.
        return f"no answer ({type(problem).__name__})"


def main(path):
    with open(path, "rb") as file:
        info = plistlib.load(file)
    key, secret, server = (info.get(k, "") for k in ("LastFmKey", "LastFmSecret", "LastFmServer"))
    song = {"method": "tag.gettoptracks", "tag": "shoegaze", "limit": "1"}
    token = {"method": "auth.gettoken", "api_key": key}
    print("Values with quotes or spaces around them:", sum(v != v.strip().strip("\"'") for v in (key, secret, server)))
    print("Key:", outcome(API, {**song, "api_key": key}, "tracks") if key else "empty")
    print("Secret:", outcome(API, {**token, "api_sig": signature(token, secret)}, "token") if secret else "empty")
    print("Stash's server:", outcome(server, song, "tracks") if server else "empty")


if __name__ == "__main__":
    main(sys.argv[1])
