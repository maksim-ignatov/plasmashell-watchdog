#!/bin/bash
# Safe self-test: runs the watchdog against a throwaway systemd unit.
# The real plasmashell is never touched.
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WATCHDOG="$REPO_DIR/plasmashell-watchdog.sh"
UNIT_BASE="plasmashell-watchdog-selftest-$$"
UNIT="${UNIT_BASE}.service"
STATE_DIR="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/plasmashell-watchdog-selftest.XXXXXX")" || exit 1

# shellcheck disable=SC2329  # invoked indirectly via trap
cleanup() {
    systemctl --user stop "$UNIT" >/dev/null 2>&1 || true
    systemctl --user reset-failed "$UNIT" >/dev/null 2>&1 || true
    rm -rf "$STATE_DIR"
}
trap cleanup EXIT

[ -x "$WATCHDOG" ] || { echo "FAIL: $WATCHDOG is not executable"; exit 1; }

if ! systemd-run --user --unit="$UNIT_BASE" -p Restart=always sleep 300 >/dev/null 2>&1; then
    echo "SKIP: systemd-run --user is unavailable"
    exit 77
fi
sleep 1

before=$(systemctl --user show -p MainPID --value "$UNIT")
case "$before" in ''|0)
    echo "FAIL: test unit did not start"
    exit 1
    ;;
esac

export PLASMASHELL_WATCHDOG_UNIT="$UNIT"
export PLASMASHELL_WATCHDOG_DEST="org.kde.plasmashell.SELFTEST_MISSING"
export PLASMASHELL_WATCHDOG_STATE_DIR="$STATE_DIR"
export PLASMASHELL_WATCHDOG_TAG="plasmashell-watchdog-selftest"
export PLASMASHELL_WATCHDOG_THRESHOLD=2
export PLASMASHELL_WATCHDOG_TIMEOUT=2
export PLASMASHELL_WATCHDOG_GRACE=1
export PLASMASHELL_WATCHDOG_COOLDOWN=1

# First failed probe: counter increments, no restart yet.
"$WATCHDOG"
fails=$(cat "$STATE_DIR/fails" 2>/dev/null || echo "")
if [ "$fails" != "1" ]; then
    echo "FAIL: expected fails=1 after first probe, got '$fails'"
    exit 1
fi
if [ "$(systemctl --user show -p MainPID --value "$UNIT")" != "$before" ]; then
    echo "FAIL: restarted too early"
    exit 1
fi

# Second failed probe: threshold reached -> SIGKILL; systemd brings the unit back.
sleep 1.2
"$WATCHDOG"
sleep 2

after=$(systemctl --user show -p MainPID --value "$UNIT")
case "$after" in ''|0)
    echo "FAIL: test unit was not restarted"
    exit 1
    ;;
esac
if [ "$after" = "$before" ]; then
    echo "FAIL: PID did not change after restart"
    exit 1
fi

fails=$(cat "$STATE_DIR/fails" 2>/dev/null || echo "")
if [ "$fails" != "0" ]; then
    echo "FAIL: fail counter was not reset (got '$fails')"
    exit 1
fi

echo "PASS: hung unit detected and restarted (pid $before -> $after)"
exit 0
