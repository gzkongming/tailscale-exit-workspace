#!/usr/bin/env python3
"""Snapshot recovery source bytes; CIFS stat sizes/timestamps are not archive truth."""
import io
from pathlib import Path
import sys
import tarfile

root = Path(__file__).resolve().parent
entries = []
required = {"bootstrap.sh", "resolve.py", "bundle.sh", "bundle.py"}
seen = set()
for path in sorted(root.rglob("*")):
    relative = path.relative_to(root)
    if "__pycache__" in relative.parts or path.suffix == ".pyc" or path.name in {".vnc-password", "rebuild-lock.json"}:
        continue
    if not path.is_file() and not path.is_symlink():
        continue
    info = tarfile.TarInfo("./" + relative.as_posix())
    info.mode = 0o755 if path.suffix in {".sh", ".py"} else 0o644
    if path.is_symlink():
        info.type = tarfile.SYMTYPE
        info.linkname = str(path.readlink())
        data = None
    else:
        data = path.read_bytes()
        if str(relative) in required and not data:
            sys.exit(f"refusing to bundle an empty entrypoint: {relative}; retry after the shared-file write completes")
        info.size = len(data)  # Never trust a transient CIFS st_size (which can be zero).
    seen.add(str(relative))
    entries.append((info, data))
if not required <= seen:
    sys.exit("recovery sources are incomplete: " + ", ".join(sorted(required - seen)))
with tarfile.open(fileobj=sys.stdout.buffer, mode="w|") as archive:
    for info, data in entries:
        archive.addfile(info, io.BytesIO(data) if data is not None else None)
