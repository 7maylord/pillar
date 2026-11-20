#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"

venv="$root/.medusa-venv"
if [ ! -x "$venv/bin/crytic-compile" ]; then
  python3 -m venv "$venv"
  "$venv/bin/pip" install -q --upgrade pip
  "$venv/bin/pip" install -q "crytic-compile>=0.4.2"
fi

PATH="$venv/bin:$PATH" medusa fuzz --config "$root/medusa.json" "$@"
