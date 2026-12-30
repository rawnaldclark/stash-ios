#!/usr/bin/env python3
"""Do YouTube's addresses give all of a song? Asks as the iPhone app does (YouTubeSound.swift), signed out, and prints what came: never an
address. Needs Python 3 and a network that reaches YouTube:  python3 youtube-ends.py [video id ...]"""
import json, sys, urllib.error, urllib.request

APPS = [
    ("IOS_PRODUCER", "0.147.945", "92", "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
     {"deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"}),
    ("VISIONOS", "1.02", "101", "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
     {"deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.5.23O471"}),
    ("ANDROID_VR", "1.60.19", "28", "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220705.001.B1) gzip",
     {"deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L", "androidSdkVersion": "32"}),
    ("IOS", "21.02.3", "5", "com.google.ios.youtube/21.02.3 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
     {"deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"}),
]
visitor = None


def player(app, video):
    global visitor
    name, version, number, agent, device = app
    client = dict(device, clientName=name, clientVersion=version, hl="en", gl="US")
    headers = {"Content-Type": "application/json", "User-Agent": agent, "X-YouTube-Client-Name": number, "X-YouTube-Client-Version": version}
    if visitor:
        client["visitorData"] = headers["X-Goog-Visitor-Id"] = visitor
    body = {"videoId": video, "contentCheckOk": True, "racyCheckOk": True, "context": {"client": client, "user": {}}}
    ask = urllib.request.Request("https://www.youtube.com/youtubei/v1/player?prettyPrint=false", json.dumps(body).encode(), headers)
    answer = json.load(urllib.request.urlopen(ask, timeout=15))
    visitor = visitor or answer.get("responseContext", {}).get("visitorData")
    return answer


def get(url, first=None, last=None):
    """The status, and how many bytes came."""
    ask = urllib.request.Request(url)
    if first is not None:
        ask.add_header("Range", f"bytes={first}-{'' if last is None else last}")
    came = 0
    try:
        with urllib.request.urlopen(ask, timeout=30) as answer:
            while block := answer.read(1 << 16):
                came += len(block)
            return f"{answer.status}, {came} bytes"
    except urllib.error.HTTPError as error:
        return str(error.code)
    except OSError as error:
        return f"broke off after {came} bytes ({type(error).__name__})"


for video in sys.argv[1:] or ["dQw4w9WgXcQ", "XDjB9E3YtUE", "BE7vBk_zLA4"]:
    for app in APPS:
        try:
            answer = player(app, video)
        except OSError as error:
            print(video, app[0], "no answer:", error)
            continue
        state = answer.get("playabilityStatus", {})
        kinds = [f for f in answer.get("streamingData", {}).get("adaptiveFormats", [])
                 if f.get("mimeType", "").startswith('audio/mp4; codecs="mp4a.40') and f.get("url") and not f.get("isDrc")]
        if state.get("status") != "OK" or not kinds:
            print(video, app[0], state.get("status"), state.get("reason", ""), "" if kinds else "no plain AAC")
            continue
        best = max(kinds, key=lambda f: f.get("bitrate", 0))
        url, size, seconds = best["url"], int(best.get("contentLength", 0)), int(best.get("approxDurationMs", 0)) / 1000
        print(f"{video} {app[0]}: {size} bytes, {seconds:.0f} s, itag {best.get('itag')}")
        part = 1 << 18
        tries = [("the last byte", size - 1, None)]
        tries += [(f"256 KB from {name}", at, min(at + part, size) - 1) for name, at in
                  [("the start", 0), ("768 KB on", 3 << 18), ("across 1 MB", (1 << 20) - part // 2), ("1 MB on", 1 << 20), ("the middle", size // 2), ("near the end", size - part)] if 0 <= at < size]
        tries += [("all of it, as one range", 0, size - 1), ("all of it, with no range", None, None)]
        for name, first, last in tries:
            print(f"    {name}: {get(url, first, last)}")
