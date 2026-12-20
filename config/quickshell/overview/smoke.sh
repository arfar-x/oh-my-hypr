#!/usr/bin/env bash
# Smoke test for the flat overview: open/close lifecycle, the overview-open
# marker the Super-tap hook reads, and shell liveness. Touches no windows.
set -u
M="${XDG_RUNTIME_DIR:-/tmp}/overview-open"
qs -c overview ipc call overview open >/dev/null || { echo "FAIL: shell not running"; exit 1; }
sleep 1.2
[ -f "$M" ] || { echo "FAIL: marker missing while open"; exit 1; }
qs -c overview ipc call overview close >/dev/null
sleep 0.6
[ -f "$M" ] && { echo "FAIL: marker stranded after close"; exit 1; }
pgrep -f '^(/usr/bin/)?qs -c overview$' >/dev/null || { echo "FAIL: shell died"; exit 1; }
echo "ok"