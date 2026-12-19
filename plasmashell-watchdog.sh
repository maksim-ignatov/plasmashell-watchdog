#!/bin/bash
# plasmashell-watchdog
#
# Revives a hung KDE Plasma shell: plasmashell is alive, but its main loop is
# deadlocked and it no longer answers on D-Bus (frozen panel, unclickable icons).
#
# While the shell answers, this script does nothing and logs nothing.
#
# Tunables (environment variables, see README):
#   PLASMASHELL_WATCHDOG_UNIT              systemd user unit to watch
#   PLASMASHELL_WATCHDOG_DEST              D-Bus name that must answer
#   PLASMASHELL_WATCHDOG_OBJECT_PATH       D-Bus object path to probe
#   PLASMASHELL_WATCHDOG_SESSION_TARGET    session target that must be active
#   PLASMASHELL_WATCHDOG_BINARY            plasmashell binary (default: from PATH)
#   PLASMASHELL_WATCHDOG_PKG_LOCKS         lock files whose presence means "upgrading"
#   PLASMASHELL_WATCHDOG_PKG_LOCK_MAX_AGE  ignore lock files older than this (3600 s)
#   PLASMASHELL_WATCHDOG_PKG_PROCS         package-manager process names to respect
#   PLASMASHELL_WATCHDOG_PACMAN_LOCK       deprecated alias for PKG_LOCKS
#   PLASMASHELL_WATCHDOG_RESTART_INACTIVE  also start a cleanly stopped unit (0)
#   PLASMASHELL_WATCHDOG_NOTIFY            desktop notification after a restart (1)
#   PLASMASHELL_WATCHDOG_THRESHOLD         consecutive failures before restart (2)
#   PLASMASHELL_WATCHDOG_TIMEOUT           D-Bus probe timeout in seconds (5)
#   PLASMASHELL_WATCHDOG_GRACE             seconds to leave a fresh shell alone (25)
#   PLASMASHELL_WATCHDOG_COOLDOWN          minimum seconds between restarts (60)
#   PLASMASHELL_WATCHDOG_STATE_DIR         state directory
#   PLASMASHELL_WATCHDOG_TAG               logger tag
set -u

PATH="${PATH:-/usr/local/bin:/usr/bin:/bin}"

# validate numeric tunables: fall back to defaults on garbage
as_int() {
    case "$1" in ''|*[!0-9]*) printf '%s\n' "$2" ;; *) printf '%s\n' "$1" ;; esac
}

UNIT="${PLASMASHELL_WATCHDOG_UNIT:-plasma-plasmashell.service}"
DEST="${PLASMASHELL_WATCHDOG_DEST:-org.kde.plasmashell}"
OBJECT_PATH="${PLASMASHELL_WATCHDOG_OBJECT_PATH:-/PlasmaShell}"
SESSION_TARGET="${PLASMASHELL_WATCHDOG_SESSION_TARGET:-plasma-workspace.target}"
BINARY="${PLASMASHELL_WATCHDOG_BINARY:-$(command -v plasmashell 2>/dev/null)}"
PKG_LOCKS="${PLASMASHELL_WATCHDOG_PKG_LOCKS:-${PLASMASHELL_WATCHDOG_PACMAN_LOCK:-/var/lib/pacman/db.lck}}"
PKG_PROCS="${PLASMASHELL_WATCHDOG_PKG_PROCS-pacman dpkg rpm dnf dnf5 zypper emerge xbps-install apk}"
PKG_LOCK_MAX_AGE=$(as_int "${PLASMASHELL_WATCHDOG_PKG_LOCK_MAX_AGE:-}" 3600)
RESTART_INACTIVE=$(as_int "${PLASMASHELL_WATCHDOG_RESTART_INACTIVE:-}" 0)
NOTIFY=$(as_int "${PLASMASHELL_WATCHDOG_NOTIFY:-}" 1)
THRESHOLD=$(as_int "${PLASMASHELL_WATCHDOG_THRESHOLD:-}" 2)
TIMEOUT=$(as_int "${PLASMASHELL_WATCHDOG_TIMEOUT:-}" 5)
GRACE=$(as_int "${PLASMASHELL_WATCHDOG_GRACE:-}" 25)
COOLDOWN=$(as_int "${PLASMASHELL_WATCHDOG_COOLDOWN:-}" 60)
[ "$THRESHOLD" -ge 1 ] || THRESHOLD=2
[ "$TIMEOUT" -ge 1 ] || TIMEOUT=5
TAG="${PLASMASHELL_WATCHDOG_TAG:-plasmashell-watchdog}"
MY_UID=$(id -u)

RUNTIME="${XDG_RUNTIME_DIR:-/run/user/$MY_UID}"
export XDG_RUNTIME_DIR="$RUNTIME"
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "$RUNTIME/bus" ]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/bus"
fi

STATE_DIR="${PLASMASHELL_WATCHDOG_STATE_DIR:-$RUNTIME/plasmashell-watchdog}"
FAIL_FILE="$STATE_DIR/fails"
LAST_RESTART_FILE="$STATE_DIR/last_restart"
STALE_LOCK_FILE="$STATE_DIR/stale_lock_warned"
NOTIFY_FILE="$STATE_DIR/notify_pending"
NOTIFY_MAX_AGE=600
mkdir -p "$STATE_DIR" 2>/dev/null || exit 0

# single instance at a time
# (braces: a bare "exec ... 2>/dev/null" would silence stderr for the whole run)
{ exec 9>"$STATE_DIR/lock"; } 2>/dev/null || exit 0
flock -n 9 || exit 0

now=$(date +%s)

log() { logger -p "user.$1" -t "$TAG" "$2" 2>/dev/null || true; }

# stay out of the way while packages are being upgraded:
# a fresh lock file (pacman/libalpm) or a running package-manager process
# (dpkg/rpm keep their lock files around permanently, so check processes)
upgrading() {
    for lock in $PKG_LOCKS; do
        [ -e "$lock" ] || continue
        mtime=$(stat -c %Y "$lock" 2>/dev/null || echo "$now")
        case "$mtime" in ''|*[!0-9]*) mtime=$now ;; esac
        if [ "$PKG_LOCK_MAX_AGE" -eq 0 ] || [ $((now - mtime)) -lt "$PKG_LOCK_MAX_AGE" ]; then
            return 0
        fi
        # stale lock (left by a crashed transaction): ignore it, warn once
        if [ "$(cat "$STALE_LOCK_FILE" 2>/dev/null)" != "$lock $mtime" ]; then
            log warning "ignoring stale package-manager lock $lock (older than ${PKG_LOCK_MAX_AGE}s)"
            echo "$lock $mtime" > "$STALE_LOCK_FILE" 2>/dev/null || true
        fi
    done
    for proc in $PKG_PROCS; do
        pgrep -x "$proc" >/dev/null 2>&1 && return 0
    done
    return 1
}
upgrading && exit 0

if [ -z "$BINARY" ] || [ ! -x "$BINARY" ]; then
    exit 0
fi

# only run inside an active Plasma session (skip other desktops, greeter,
# logout, shutdown)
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

# Tell the user about a restart. Plasma's notification server lives inside
# plasmashell itself, so this runs on the first healthy probe after the
# restart, not at restart time. Dropped if it cannot be shown for 10 minutes.
send_pending_notification() {
    [ -f "$NOTIFY_FILE" ] || return 0
    if [ "$NOTIFY" -ne 1 ]; then
        rm -f "$NOTIFY_FILE"
        return 0
    fi
    read -r when reason < "$NOTIFY_FILE" 2>/dev/null || { rm -f "$NOTIFY_FILE"; return 0; }
    case "$when" in ''|*[!0-9]*) rm -f "$NOTIFY_FILE"; return 0 ;; esac
    if [ $((now - when)) -gt "$NOTIFY_MAX_AGE" ]; then
        rm -f "$NOTIFY_FILE"
        return 0
    fi
    at=$(date -d "@$when" +%H:%M 2>/dev/null || echo "?")
    case "${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}" in
        ru*)
            summary="Plasma была перезапущена"
            body="Оболочка Plasma зависла и была перезапущена в $at ($reason)."
            ;;
        *)
            summary="Plasma was restarted"
            body="The Plasma shell hung and was restarted at $at ($reason)."
            ;;
    esac
    # "--": the trailing -1 (default expire timeout) is not an option
    if timeout 5 busctl --user --timeout=3s call -- \
            org.freedesktop.Notifications /org/freedesktop/Notifications \
            org.freedesktop.Notifications Notify 'susssasa{sv}i' \
            "plasmashell-watchdog" 0 "dialog-warning" "$summary" "$body" 0 0 -1 \
            >/dev/null 2>&1; then
        rm -f "$NOTIFY_FILE"
    fi
}

# a plasmashell of ours running outside the unit (plasmashell --replace,
# Plasma started without systemd): not ours to manage
shell_outside_unit() {
    [ "$UNIT" = "plasma-plasmashell.service" ] || return 1
    pgrep -u "$MY_UID" -x plasmashell >/dev/null 2>&1
}

restart_shell() {
    reason="$1"

    # anti-storm guard
    if [ "$last_restart" -gt 0 ] && [ $((now - last_restart)) -lt "$COOLDOWN" ]; then
        return 0
    fi

    log warning "restarting $UNIT: $reason"

    # SIGKILL only an active (deadlocked) shell: it ignores SIGTERM.
    # For failed/inactive units a plain start is enough.
    if [ "$state" = "active" ]; then
        timeout 10 systemctl --user kill -s SIGKILL "$UNIT" >/dev/null 2>&1 || {
            if [ "$UNIT" = "plasma-plasmashell.service" ]; then
                p=$(pgrep -u "$MY_UID" -x plasmashell | head -1)
                [ -n "$p" ] && kill -9 "$p" 2>/dev/null
            fi
        }
    fi
    sleep 2
    timeout 10 systemctl --user reset-failed "$UNIT" >/dev/null 2>&1 || true
    rc=0
    timeout 30 systemctl --user start "$UNIT" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
        log err "failed to start $UNIT (systemctl exit $rc)"
    fi

    echo "$now" > "$LAST_RESTART_FILE"
    echo 0 > "$FAIL_FILE"
    if [ "$NOTIFY" -eq 1 ]; then
        echo "$now $reason" > "$NOTIFY_FILE" 2>/dev/null || true
    fi
}

case "$state" in
    active)
        # health probe: the shell must answer Introspect on its D-Bus object
        if timeout $((TIMEOUT + 2)) busctl --user --timeout="${TIMEOUT}s" call \
                "$DEST" "$OBJECT_PATH" \
                org.freedesktop.DBus.Introspectable Introspect \
                >/dev/null 2>&1; then
            echo 0 > "$FAIL_FILE"
            send_pending_notification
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
    failed)
        # the shell crashed and systemd gave up (start limit hit)
        shell_outside_unit || restart_shell "unit is 'failed'"
        ;;
    inactive)
        # a clean stop is usually deliberate; only act when asked to
        if [ "$RESTART_INACTIVE" -eq 1 ] && ! shell_outside_unit; then
            restart_shell "unit is 'inactive'"
        fi
        ;;
    *)
        # activating/deactivating/reloading or systemd did not answer: hands off
        ;;
esac

exit 0
