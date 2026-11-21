#!/usr/bin/env python3
"""Run each XCTest suite in a fresh process so WebKit state cannot cross suites."""
import os
import re
import subprocess
import sys

# These cases tear down native WebKit pages or downloads while callbacks are pending.
per_case = {"BrowserMemoryTests", "DownloadLifecycleTests", "FloatUnseenTests"}
listing = subprocess.run(["swift", "test", "list"], check=True, capture_output=True, text=True)
filters = {}
for name in listing.stdout.splitlines():
    match = re.fullmatch(r"SearchTests\.(\w+)/test\w+", name.strip())
    if match:
        suite = match.group(1)
        query = "^" + re.escape(name.strip()) + "$" if suite in per_case else "^SearchTests\\." + suite + "/"
        filters[query] = None

if not filters:
    raise RuntimeError("No Search XCTest cases were discovered")

failed = False
for index, query in enumerate(filters):
    env = dict(os.environ, SEARCH_PROBE=f"ci-{os.getpid()}-{index}")
    result = subprocess.run(["swift", "test", "--skip-build", "--filter", query], env=env)
    failed |= result.returncode != 0
sys.exit(int(failed))
