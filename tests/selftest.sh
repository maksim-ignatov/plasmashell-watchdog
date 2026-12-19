#!/bin/bash
# Integration self-test: runs the watchdog against throwaway systemd units.
# The real plasmashell is never touched.
# Exits 77 (skip) when no systemd user session or session D-Bus is available.
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WATCHDOG="$REPO_DIR/plasmashell-watchdog.sh"
UNIT_BASE="plasmashell-watchdog-selftest-$$"
UNIT="${UNIT_BASE}.service"
STATE_DIR="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/plasmashell-watchdog-selftest.XXXXXX")" || exit 1

# shellcheck disable=SC2329  # invoked via trap
cleanup() {
    systemctl --user stop "$UNIT" >/dev/null 2>&1 || true
    systemctl --user reset-failed "$UNIT" >/dev/null 2>&1 || true
    rm -rf "$STATE_DIR"
}
trap cleanup EXIT

fail() { echo "FAIL: $*"; exit 1; }

[ -x "$WATCHDOG" ] || fail "$WATCHDOG is not executable"

systemctl --user is-system-running >/dev/null 2>&1 || {
    echo "SKIP: no systemd user session"
    exit 77
}
busctl --user call org.freedesktop.DBus / \
    org.freedesktop.DBus.Introspectable Introspect >/dev/null 2>&1 || {
    echo "SKIP: no session D-Bus"
    exit 77
}
systemd-run --user --unit="$UNIT_BASE" -p Restart=always sleep 300 >/dev/null 2>&1 || {
    echo "SKIP: systemd-run --user is unavailable"
    exit 77
}
sleep 1

before=$(systemctl --user show -p MainPID --value "$UNIT")
case "$before" in ''|0)
    fail "test unit did not start"
    ;;
esac

export PLASMASHELL_WATCHDOG_UNIT="$UNIT"
export PLASMASHELL_WATCHDOG_STATE_DIR="$STATE_DIR"
export PLASMASHELL_WATCHDOG_TAG="plasmashell-watchdog-selftest"
export PLASMASHELL_WATCHDOG_BINARY="/bin/true"
export PLASMASHELL_WATCHDOG_PKG_LOCKS="$STATE_DIR/no-pacman.lock"
export PLASMASHELL_WATCHDOG_PKG_PROCS=""
export PLASMASHELL_WATCHDOG_NOTIFY=0   # never pop up on the real desktop
export PLASMASHELL_WATCHDOG_TIMEOUT=2
export PLASMASHELL_WATCHDOG_GRACE=1
export PLASMASHELL_WATCHDOG_COOLDOWN=1

# graphical-session.target is enough here: the throwaway unit is not Plasma
SESSION_TARGET="${PLASMASHELL_WATCHDOG_SESSION_TARGET:-graphical-session.target}"
export PLASMASHELL_WATCHDOG_SESSION_TARGET="$SESSION_TARGET"
systemctl --user is-active --quiet "$SESSION_TARGET" || {
    echo "SKIP: session target $SESSION_TARGET is not active"
    exit 77
}

# --- healthy D-Bus name: stale counter is reset, no restart ---
export PLASMASHELL_WATCHDOG_DEST="org.freedesktop.DBus"
export PLASMASHELL_WATCHDOG_OBJECT_PATH="/"
echo 7 > "$STATE_DIR/fails"
"$WATCHDOG"
[ "$(cat "$STATE_DIR/fails")" = "0" ] || fail "healthy probe did not reset the counter"
[ "$(systemctl --user show -p MainPID --value "$UNIT")" = "$before" ] || fail "healthy probe restarted the unit"

# --- first failed probe below threshold: counter increments, no restart ---
export PLASMASHELL_WATCHDOG_DEST="org.kde.plasmashell.SELFTEST_MISSING"
export PLASMASHELL_WATCHDOG_OBJECT_PATH="/PlasmaShell"
export PLASMASHELL_WATCHDOG_THRESHOLD=2
printf 'garbage\n' > "$STATE_DIR/fails"
"$WATCHDOG"
[ "$(cat "$STATE_DIR/fails")" = "1" ] || fail "expected fails=1 after first failed probe"
[ "$(systemctl --user show -p MainPID --value "$UNIT")" = "$before" ] || fail "restarted before threshold"

# --- second failed probe: SIGKILL; systemd brings the unit back ---
sleep 1.2
"$WATCHDOG"
sleep 2
after=$(systemctl --user show -p MainPID --value "$UNIT")
case "$after" in ''|0)
    fail "test unit was not restarted"
    ;;
esac
[ "$after" != "$before" ] || fail "PID did not change after restart"
[ "$(cat "$STATE_DIR/fails")" = "0" ] || fail "fail counter was not reset after restart"
[ -n "$(cat "$STATE_DIR/last_restart" 2>/dev/null)" ] || fail "last_restart was not written"

# --- grace after restart: hands off even if the probe would fail ---
PLASMASHELL_WATCHDOG_GRACE=300 "$WATCHDOG"
[ "$(systemctl --user show -p MainPID --value "$UNIT")" = "$after" ] || fail "grace period ignored"
[ "$(cat "$STATE_DIR/fails")" = "0" ] || fail "counter changed during grace"

echo "PASS: selftest (hung unit restarted: pid $before -> $after)"
exit 0
