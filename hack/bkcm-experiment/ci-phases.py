#!/usr/bin/env python3
"""Read-only: split the restore and save of a job log into phases.

Usage: ci-phases.py <job-log-file>
"""
import re, sys
from datetime import datetime

lines = open(sys.argv[1], errors="replace").read().splitlines()
ts = lambda l: datetime.fromisoformat(l[:26] + "+00:00")

def find(pat, start=0, last=False):
    hit = None
    for i in range(start, len(lines)):
        if re.search(pat, lines[i]):
            if not last:
                return i
            hit = i
    return hit

def span(a, b):
    return (ts(lines[b]) - ts(lines[a])).total_seconds() if a is not None and b is not None else None

out = {}
# Restore: download, actions/cache unzstd, inject build.
r_tar = find(r"\[command\]/usr/bin/tar .*-xf")
r_recv = find(r"Received [0-9]+ of")
r_done = find(r"Cache restored from key")
inj = find(r"Inject cache into BuildKit|buildkit-cache-mounts.sh inject")
make = find(r"##\[group\]Run make ci")
if r_recv is not None:
    last_recv = find(r"Received [0-9]+ of", last=True)
    out["restore: download"] = span(r_recv, last_recv)
    out["restore: unzstd (tar -x)"] = span(r_tar, r_done)
    out["restore: inject (to make ci)"] = span(r_done, make)
# Save: post-hook extract, actions/cache compression, upload.
post = find(r"Post job cleanup\.", (make or 0))
s_tar = find(r"\[command\]/usr/bin/tar --posix -cf", (post or 0))
s_sent = find(r"Sent [0-9]+ of", (s_tar or 0))
s_done = find(r"Cache saved with key")
if s_tar is not None:
    out["save: extract (post-hook)"] = span(post, s_tar)
    out["save: tar+zstd"] = span(s_tar, s_sent)
    out["save: upload"] = span(s_sent, s_done)
for k, v in out.items():
    print(f"{k:32s} {v if v is None else round(v, 1)}")
for pat in [r"transferring context: [0-9.]+[GMk]B .*done", r"sending tarball .*done", r"copying files .*done", r"Cache Size"]:
    for i in range(len(lines)):
        if re.search(pat, lines[i]):
            print("  ", lines[i][29:].strip()[:100])
