"""Gets the files that a test kept out of its result, without a Mac's tools: pictures.py <Test.xcresult, or one file of its Data folder> <new folder>

A result keeps each file under a made-up name, most of them packed with zstd."""
import os
import subprocess
import sys

KINDS = {b"%PDF": "pdf", b"\xff\xd8\xff": "jpg", b"\x89PNG": "png"}
source, out = sys.argv[1:]
files = [source] if os.path.isfile(source) else [os.path.join(at, name) for at, _, names in os.walk(source) for name in names]
os.makedirs(out, exist_ok=True)
found = 0
for path in sorted(files, key=os.path.getsize, reverse=True):
    with open(path, "rb") as file:
        data = file.read()
    isPacked = data[:4] == b"\x28\xb5\x2f\xfd"
    if isPacked:
        data = subprocess.run(["zstd", "-dcq"], input=data, stdout=subprocess.PIPE, check=True).stdout
    kind = next((k for magic, k in KINDS.items() if data.startswith(magic)), "heic" if data[4:12] == b"ftypheic" else None)
    if kind:
        found += 1
        with open(os.path.join(out, f"{found:03}.{kind}"), "wb") as file:
            file.write(data)
        print(f"{found:03}.{kind}", len(data), "bytes, from", os.path.relpath(path, source) if path != source else path, os.path.getsize(path), "bytes", "packed" if isPacked else "as it is")
print(found, "of", len(files), "files are pictures")
