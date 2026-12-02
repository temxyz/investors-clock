"""Writes clock/manifest.json for the files in clock/ (run before each push).

The clock installs a new version only when "version" is higher than the
FW_VERSION inside the clock_app.py it is running.
"""
import hashlib
import json
import os
import re
import sys

HERE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "clock")
app = open(os.path.join(HERE, "clock_app.py"), "rb").read()
version = int(re.search(rb"^FW_VERSION = (\d+)", app, re.M).group(1))
files = []
for name in sorted(os.listdir(HERE)):
    if name == "manifest.json" or name.startswith(".") or os.path.isdir(os.path.join(HERE, name)):
        continue
    data = open(os.path.join(HERE, name), "rb").read()
    files.append({"name": name, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()})
with open(os.path.join(HERE, "manifest.json"), "w") as f:
    json.dump({"version": version, "files": files}, f, indent=2)
    f.write("\n")
print("manifest: version", version, "-", ", ".join(x["name"] for x in files))
