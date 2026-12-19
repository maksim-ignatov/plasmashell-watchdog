#!/bin/bash
# plasmashell-watchdog
#
# Revives a hung KDE Plasma shell: plasmashell is alive, but its main loop is
# deadlocked and it no longer answers on D-Bus (frozen panel, unclickable icons).
#
# While the shell answers, this script does nothing and logs nothing.
#
# Tunables (environment variables, see README):
#   PLASMASHELL_WATCHDOG_UNIT            systemd user unit to watch
#   PLASMASHELL_WATCHDOG_DEST            D-Bus name that must answer
#   PLASMASHELL_WATCHDOG_OBJECT_PATH     D-Bus object path to probe
#   PLASMASHELL_WATCHDOG_SESSION_TARGET  session target that must be active
#   PLASMASHELL_WATCHDOG_BINARY          binary that must exist
#   PLASMASHELL_WATCHDOG_PACMAN_LOCK     package-manager lock to respect
#   PLASMASHELL_WATCHDOG_THRESHOLD       consecutive failures before restart (3)
#   PLASMASHELL_WATCHDOG_TIMEOUT         D-Bus probe timeout in seconds (5)
#   PLASMASHELL_WATCHDOG_GRACE           seconds to leave a fresh shell alone (25)
#   PLASMASHELL_WATCHDOG_COOLDOWN        minimum seconds between restarts (60)
#   PLASMASHELL_WATCHDOG_STATE_DIR       state directory
#   PLASMASHELL_WATCHDOG_TAG             logger tag
set -u

PATH="${PATH:-/usr/local/bin:/usr/bin:/bin}"

UNIT="${PLASMASHELL_WATCHDOG_UNIT:-plasma-plasmashell.service}"
DEST="${PLASMASHELL_WATCHDOG_DEST:-org.kde.plasmashell}"
OBJECT_PATH="${PLASMASHELL_WATCHDOG_OBJECT_PATH:-/PlasmaShell}"
SESSION_TARGET="${PLASMASHELL_WATCHDOG_SESSION_TARGET:-graphical-session.target}"
BINARY="${PLASMASHELL_WATCHDOG_BINARY:-/usr/bin/plasmashell}"
PACMAN_LOCK="${PLASMASHELL_WATCHDOG_PACMAN_LOCK:-/var/lib/pacman/db.lck}"
# validate numeric tunables: fall back to defaults on garbage or zero
as_int() {
    case "$1" in ''|*[!0-9]*) printf '%s\n' "$2" ;; *) printf '%s\n' "$1" ;; esac
}
THRESHOLD=$(as_int "${PLASMASHELL_WATCHDOG_THRESHOLD:-}" 3)
TIMEOUT=$(as_int "${PLASMASHELL_WATCHDOG_TIMEOUT:-}" 5)
GRACE=$(as_int "${PLASMASHELL_WATCHDOG_GRACE:-}" 25)
COOLDOWN=$(as_int "${PLASMASHELL_WATCHDOG_COOLDOWN:-}" 60)
[ "$THRESHOLD" -ge 1 ] || THRESHOLD=3
[ "$TIMEOUT" -ge 1 ] || TIMEOUT=5
TAG="${PLASMASHELL_WATCHDOG_TAG:-plasmashell-watchdog}"

RUNTIME="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export XDG_RUNTIME_DIR="$RUNTIME"
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "$RUNTIME/bus" ]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/bus"
fi

STATE_DIR="${PLASMASHELL_WATCHDOG_STATE_DIR:-$RUNTIME/plasmashell-watchdog}"
FAIL_FILE="$STATE_DIR/fails"
LAST_RESTART_FILE="$STATE_DIR/last_restart"
mkdir -p "$STATE_DIR" 2>/dev/null || exit 0

# single instance at a time
exec 9>"$STATE_DIR/lock" 2>/dev/null || exit 0
flock -n 9 || exit 0

now=$(date +%s)

# stay out of the way while packages are being upgraded
[ -e "$PACMAN_LOCK" ] && exit 0
[ -x "$BINARY" ] || exit 0

# only run inside an active graphical session (skip greeter, logout, shutdown)
if ! timeout 5 systemctl --user is-active --quiet "$SESSION_TARGET" 2>/dev/null; then
    echo 0 > "$FAIL_FILE" 2>/dev/null || true
    exit 0
fi

last_restart=$(cat "$LAST_RESTART_FILE" 2>/dev/null || echo 0)
case "$last_restart" in ''|*[!0-9]*) last_restart=0 ;; esac

# give a freshly restarted shell time to come up
if [ "$last_restart" -gt 0 ] && [ $((now - last_restart)) -lt "$GRACE" ]; then
    exit 0
fi

state=$(timeout 5 systemctl --user is-active "$UNIT" 2>/dev/null) || true

restart_shell() {
    reason="$1"

    # anti-storm guard
    if [ "$last_restart" -gt 0 ] && [ $((now - last_restart)) -lt "$COOLDOWN" ]; then
        return 0
    fi

    logger -p user.warning -t "$TAG" "restarting $UNIT: $reason"

    # SIGKILL only an active (deadlocked) shell: it ignores SIGTERM.
    # For inactive/failed units a plain start is enough.
    if [ "$state" = "active" ]; then
        timeout 10 systemctl --user kill -s SIGKILL "$UNIT" >/dev/null 2>&1 || {
            if [ "$UNIT" = "plasma-plasmashell.service" ]; then
                p=$(pgrep -x plasmashell | head -1)
                [ -n "$p" ] && kill -9 "$p" 2>/dev/null
            fi
        }
    fi
    sleep 2
    timeout 10 systemctl --user reset-failed "$UNIT" >/dev/null 2>&1 || true
    timeout 10 systemctl --user start "$UNIT" >/dev/null 2>&1 || true

    echo "$now" > "$LAST_RESTART_FILE"
    echo 0 > "$FAIL_FILE"
}

case "$state" in
    active)
        # health probe: the shell must answer Introspect on its D-Bus object
        if timeout "$TIMEOUT" gdbus call --session \
                --dest "$DEST" \
                --object-path "$OBJECT_PATH" \
                --method org.freedesktop.DBus.Introspectable.Introspect \
                >/dev/null 2>&1; then
            echo 0 > "$FAIL_FILE"
        else
            fails=$(cat "$FAIL_FILE" 2>/dev/null || echo 0)
            case "$fails" in ''|*[!0-9]*) fails=0 ;; esac
            fails=$((fails + 1))
            echo "$fails" > "$FAIL_FILE"
            if [ "$fails" -ge "$THRESHOLD" ]; then
                restart_shell "no D-Bus reply ($fails checks in a row)"
            fi
        fi
        ;;
    failed|inactive)
        # the shell is not running even though the graphical session is active
        restart_shell "unit is '$state'"
        ;;
    *)
        # activating/deactivating/reloading or systemd did not answer: hands off
        ;;
esac

exit 0
