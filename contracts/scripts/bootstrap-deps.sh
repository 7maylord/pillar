#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
python3 - "$project_root" "$@" <<'PY'
import json
import hashlib
from pathlib import Path
import re
import subprocess
import sys

root = Path(sys.argv[1])
if sys.argv[2:] not in ([], ["--dry-run"], ["--check"]):
    raise SystemExit("Usage: bash contracts/scripts/bootstrap-deps.sh [--dry-run|--check]")
lock = json.loads((root / "dependencies.lock.json").read_text())
dependencies = lock["dependencies"]
arguments = []
for dependency in dependencies:
    name, repository, revision = (dependency[key] for key in ("name", "repository", "revision"))
    if not (re.fullmatch(r"[A-Za-z0-9_-]+", name)
            and re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository)
            and re.fullmatch(r"[0-9a-f]{40}", revision)):
        raise SystemExit(f"Invalid pinned dependency: {name}")
    arguments.append(f"{name}={repository}@rev={revision}")
command = ["forge", "install", "--no-git", *arguments]
if sys.argv[2:] == ["--dry-run"]:
    import shlex
    print(shlex.join(command))
    raise SystemExit(0)

def verify(dependency):
    base = root / dependency["path"]
    digest = hashlib.sha256()
    folders = [base / name for name in dependency["sourceDirectories"]]
    if not all(folder.is_dir() for folder in folders):
        raise SystemExit(f"Missing sources for {dependency['name']}: {base}")
    for file in sorted(file for folder in folders for file in folder.rglob("*") if file.is_file()):
        digest.update(file.relative_to(base).as_posix().encode() + b"\0" + file.read_bytes() + b"\0")
    if digest.hexdigest() != dependency["sourceSha256"]:
        raise SystemExit(f"Source hash mismatch for {dependency['name']}; existing files were not overwritten")

missing = []
for dependency, argument in zip(dependencies, arguments):
    if (root / dependency["path"]).exists():
        verify(dependency)
    else:
        missing.append(argument)
if missing:
    if sys.argv[2:] == ["--check"]:
        raise SystemExit("Missing dependencies; run bash contracts/scripts/bootstrap-deps.sh")
    result = subprocess.run(["forge", "install", "--no-git", *missing], cwd=root)
    if result.returncode:
        raise SystemExit(result.returncode)
for dependency in dependencies + lock.get("transitiveDependencies", []):
    verify(dependency)
print("Verified pinned dependency source hashes")
PY
