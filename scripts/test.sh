#!/usr/bin/env bash
# Runs every test that needs no server or shell.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -m unittest discover -s tests
node --test tests/*.test.mjs
