#!/usr/bin/env bash
# Watchdog: detect a wedged quickshell and restart just the shell + reload the
# Hyprland config, so shortcuts come back on their own without touching clients.
#
# Run by hypr-shell-watchdog.timer (systemd --user), every ~30s.
# It acts ONLY when the shell is proven frozen:
#   - the shell process exists, AND
#   - its IPC does not answer within a short timeout.
# A healthy shell is left completely alone.

set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

QS_CONFIG="ii"
QS_BIN="$(command -v qs || echo /usr/bin/qs)"
RECOVER="$HOME/.config/hypr/custom/scripts/restart-shell.sh"

# Nothing to watch if we're not in a Hyprland session.
if ! command -v hyprctl >/dev/null 2>&1 || ! hyprctl version >/dev/null 2>&1; then
    exit 0
fi

# A shell that DIES mid-session stays dead: session startup (execs.lua) only
# runs at Hyprland launch, and a freeze check cannot see a missing process.
# Missing = dead = recover. Grace period so we never race boot, when
# hyprland.start has not spawned the shells yet.
missing() {
    ! pgrep -f "^(/usr/bin/)?qs -c $1$" >/dev/null 2>&1
}
if missing ii || missing overview; then
    sleep 5
    if missing ii || missing overview; then
        logger -t hypr-shell-watchdog "quickshell missing mid-session; recovering"
        "$RECOVER" "$QS_CONFIG"
        exit 0
    fi
fi

# Shell running but possibly frozen? Prove a freeze: the IPC must stay silent
# twice in a row, for each shell we watch.
deaf=0
for cfg in ii overview; do
    answered=0
    for _ in 1 2; do
        if timeout 3 "$QS_BIN" -c "$cfg" ipc show >/dev/null 2>&1; then
            answered=1
            break
        fi
        sleep 1
    done
    (( answered )) || deaf=1
done
(( deaf )) || exit 0

# Also require the main thread to actually be pegged, to avoid restarting a shell
# that is merely busy during startup. If it's not spinning, leave it be.
# Sum utime+stime (fields 14,15) for each qs process. The comm field "(qs)" has
# no spaces, so a space-split is safe here. Fields 14/15 = utime/stime.
cpu_jiffies() {
    for pid in $(pgrep -x qs 2>/dev/null); do
        cut -d' ' -f14,15 "/proc/$pid/stat" 2>/dev/null \
            | awk '{ print $1+$2 }'
    done
}
sum_before="$(cpu_jiffies | awk '{s+=$1} END {print s+0}')"
sleep 1
sum_after="$(cpu_jiffies | awk '{s+=$1} END {print s+0}')"
busy=0
delta=$(( sum_after - sum_before ))
(( delta > 50 )) && busy=1   # >50 jiffies/sec = >50% of one core

if (( busy == 1 )); then
    logger -t hypr-shell-watchdog "quickshell frozen (IPC deaf + CPU pegged); recovering"
    "$RECOVER" "$QS_CONFIG"
fi
