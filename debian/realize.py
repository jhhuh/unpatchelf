"""Build the read-only Debian path view from an already checked generation."""

import json
from pathlib import Path
import sys


def realize(plan, root):
    for name, item in plan["paths"].items():
        path = root / name[1:]
        if name.startswith("/etc/ssh/"):
            # These links live among machine-owned entries on a real filesystem.
            continue
        if item["kind"] == "directory":
            path.mkdir(parents=True, exist_ok=True)
            path.chmod(int(item["mode"], 8))
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.symlink_to(item.get("source", item.get("target")))


if __name__ == "__main__":
    realize(json.loads(Path(sys.argv[1]).read_text()), Path(sys.argv[2]))
