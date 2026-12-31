"""Says where an app ended by itself: where_it_ended.py <report.ips>"""
import json
import sys

with open(sys.argv[1]) as file:
    file.readline()
    report = json.load(file)
print("ended:", report.get("exception"), report.get("termination", {}).get("reasons"), report.get("asi"))
for thread in report["threads"]:
    if thread.get("triggered"):
        for frame in thread["frames"][:40]:
            print("  ", report["usedImages"][frame["imageIndex"]].get("name"), frame.get("symbol", hex(frame["imageOffset"])), frame.get("sourceFile", ""), frame.get("sourceLine", ""))
