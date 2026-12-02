#!/bin/sh
# Runs the addon's pure-Lua tests with the first Lua 5.1-compatible interpreter found.
set -e
for bin in "$LUA_BIN" lua5.1 luajit lua51; do
  if [ -n "$bin" ] && command -v "$bin" >/dev/null 2>&1; then
    cd "$(dirname "$0")/../addon/ForeverAHPlanner"
    exec "$bin" tests/run.lua
  fi
done
echo "No Lua 5.1 interpreter found (install lua5.1 or luajit)." >&2
exit 1
