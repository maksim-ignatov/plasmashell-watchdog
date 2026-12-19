#!/bin/bash
# Hermetic behaviour tests for plasmashell-watchdog.sh.
# systemctl, busctl, pgrep and logger are mocked; no real units or session are touched.
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WATCHDOG="$REPO_DIR/plasmashell-watchdog.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/plasmashell-watchdog-test.XXXXXX")" || exit 1
MOCKBIN="$WORK/bin"
STATE="$WORK/state"
SYSLOG="$WORK/systemctl.log"
BUSLOG="$WORK/busctl.log"
PGREPLOG="$WORK/pgrep.log"
NOTIFYLOG="$WORK/notify.log"
LOGGERLOG="$WORK/logger.log"
mkdir -p "$MOCKBIN" "$STATE"

# shellcheck disable=SC2329  # invoked via trap
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

cat > "$MOCKBIN/systemctl" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$MOCK_SYSLOG"
case "$*" in
    *"is-active --quiet "*) exit "${MOCK_SESSION_RC:-0}" ;;
    *"is-active "*)
        printf '%s\n' "${MOCK_UNIT_STATE:-active}"
        [ "${MOCK_UNIT_STATE:-active}" = "active" ] && exit 0
        exit 3
        ;;
    *"--user start "*) exit "${MOCK_START_RC:-0}" ;;
    *) exit 0 ;;
esac
EOF
cat > "$MOCKBIN/busctl" <<'EOF'
#!/bin/bash
# like the real busctl (getopt): a negative number before "--" is an option
for a in "$@"; do
    [ "$a" = "--" ] && break
    case "$a" in -[0-9]*) echo "busctl: unrecognized option '$a'" >&2; exit 1 ;; esac
done
case "$*" in
    *" Notify "*)
        printf '%s\n' "$*" >> "$MOCK_NOTIFYLOG"
        exit "${MOCK_NOTIFY_RC:-0}"
        ;;
esac
printf '%s\n' "$*" >> "$MOCK_BUSLOG"
exit "${MOCK_BUS_RC:-0}"
EOF
# pgrep: "matches" when its arguments contain $MOCK_PGREP_MATCH
cat > "$MOCKBIN/pgrep" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$MOCK_PGREPLOG"
if [ -n "${MOCK_PGREP_MATCH:-}" ] && [[ " $* " == *" $MOCK_PGREP_MATCH "* ]]; then
    echo 12345
    exit 0
fi
exit 1
EOF
cat > "$MOCKBIN/logger" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$MOCK_LOGGERLOG"
exit 0
EOF
chmod +x "$MOCKBIN/systemctl" "$MOCKBIN/busctl" "$MOCKBIN/pgrep" "$MOCKBIN/logger"

export PATH="$MOCKBIN:$PATH"
export MOCK_SYSLOG="$SYSLOG"
export MOCK_BUSLOG="$BUSLOG"
export MOCK_PGREPLOG="$PGREPLOG"
export MOCK_NOTIFYLOG="$NOTIFYLOG"
export MOCK_LOGGERLOG="$LOGGERLOG"

export PLASMASHELL_WATCHDOG_UNIT="mock-plasmashell.service"
export PLASMASHELL_WATCHDOG_STATE_DIR="$STATE"
export PLASMASHELL_WATCHDOG_TAG="plasmashell-watchdog-test"

fail() { echo "FAIL: $*"; exit 1; }

reset_case() {
    rm -f "$STATE/fails" "$STATE/last_restart" "$STATE/notify_pending"
    : > "$NOTIFYLOG"
    : > "$SYSLOG"
    : > "$BUSLOG"
    : > "$PGREPLOG"
    : > "$LOGGERLOG"
    export PLASMASHELL_WATCHDOG_DEST="org.kde.plasmashell"
    export PLASMASHELL_WATCHDOG_OBJECT_PATH="/PlasmaShell"
    export PLASMASHELL_WATCHDOG_SESSION_TARGET="graphical-session.target"
    export PLASMASHELL_WATCHDOG_BINARY="/bin/true"
    export PLASMASHELL_WATCHDOG_UNIT="mock-plasmashell.service"
    export PLASMASHELL_WATCHDOG_PKG_LOCKS="$WORK/no-pacman.lock"
    export PLASMASHELL_WATCHDOG_PKG_PROCS="fakepkgmgr"
    export PLASMASHELL_WATCHDOG_RESTART_INACTIVE=0
    unset PLASMASHELL_WATCHDOG_PACMAN_LOCK PLASMASHELL_WATCHDOG_PKG_LOCK_MAX_AGE
    export PLASMASHELL_WATCHDOG_THRESHOLD=2
    export PLASMASHELL_WATCHDOG_TIMEOUT=2
    export PLASMASHELL_WATCHDOG_GRACE=25
    export PLASMASHELL_WATCHDOG_COOLDOWN=60
    export MOCK_BUS_RC=0
    export MOCK_SESSION_RC=0
    export MOCK_UNIT_STATE=active
    export MOCK_START_RC=0
    export MOCK_PGREP_MATCH=""
    export MOCK_NOTIFY_RC=0
    export PLASMASHELL_WATCHDOG_NOTIFY=1
    export LANG=C
    unset LC_ALL LC_MESSAGES
}

restarted() { grep -q -- "--user start mock-plasmashell.service" "$SYSLOG"; }

# --- healthy probe: resets a stale counter, never restarts ---
reset_case
echo 5 > "$STATE/fails"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "0" ] || fail "healthy probe did not reset the counter"
if grep -qE -- "kill|--user start|reset-failed" "$SYSLOG"; then
    fail "healthy probe tried to restart"
fi

# --- failures below threshold do not restart ---
reset_case
export MOCK_BUS_RC=1
export PLASMASHELL_WATCHDOG_THRESHOLD=3
"$WATCHDOG"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "2" ] || fail "expected two recorded failures"
if restarted; then fail "restarted below threshold"; fi

# --- threshold reached: SIGKILL + reset-failed + start ---
reset_case
export MOCK_BUS_RC=1
export PLASMASHELL_WATCHDOG_THRESHOLD=2
echo 1 > "$STATE/fails"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "0" ] || fail "counter not reset after restart"
grep -q -- "--user kill -s SIGKILL mock-plasmashell.service" "$SYSLOG" || fail "SIGKILL was not sent"
grep -q -- "--user reset-failed mock-plasmashell.service" "$SYSLOG" || fail "reset-failed was not called"
grep -q -- "--user start mock-plasmashell.service" "$SYSLOG" || fail "unit was not started"
[ -n "$(cat "$STATE/last_restart" 2>/dev/null)" ] || fail "last_restart was not written"
grep -q "restarting mock-plasmashell.service" "$LOGGERLOG" || fail "restart was not logged"

# --- grace: hands off a freshly restarted shell ---
: > "$SYSLOG"
: > "$BUSLOG"
export PLASMASHELL_WATCHDOG_GRACE=300
"$WATCHDOG"
if restarted; then fail "grace period ignored"; fi
[ "$(cat "$STATE/fails")" = "0" ] || fail "counter changed during grace"
if [ -s "$BUSLOG" ]; then fail "probe ran during grace"; fi

# --- cooldown: failure is counted, but restart is suppressed ---
reset_case
now=$(date +%s)
echo "$now" > "$STATE/last_restart"
export PLASMASHELL_WATCHDOG_GRACE=0
export PLASMASHELL_WATCHDOG_COOLDOWN=300
export PLASMASHELL_WATCHDOG_THRESHOLD=1
export MOCK_BUS_RC=1
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "1" ] || fail "cooldown case: failure was not recorded"
if restarted; then fail "cooldown ignored"; fi

# --- cooldown expired: restart is allowed again ---
: > "$SYSLOG"
echo $((now - 400)) > "$STATE/last_restart"
echo 0 > "$STATE/fails"
"$WATCHDOG"
grep -q -- "--user kill -s SIGKILL mock-plasmashell.service" "$SYSLOG" || fail "restart was not allowed after cooldown"

# --- corrupted counter file is tolerated ---
reset_case
export MOCK_BUS_RC=1
export PLASMASHELL_WATCHDOG_THRESHOLD=2
printf 'garbage\n' > "$STATE/fails"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "1" ] || fail "corrupted counter was not tolerated"
if restarted; then fail "restarted on a corrupt counter"; fi

# --- invalid numeric tunables fall back to defaults ---
reset_case
export MOCK_BUS_RC=1
export PLASMASHELL_WATCHDOG_THRESHOLD="bogus"
export PLASMASHELL_WATCHDOG_TIMEOUT="nope"
export PLASMASHELL_WATCHDOG_GRACE="x"
export PLASMASHELL_WATCHDOG_COOLDOWN="y"
"$WATCHDOG"                # default threshold is 2: first failure only counts
if restarted; then fail "invalid tunables: restarted on the first failure"; fi
"$WATCHDOG"                # second failure triggers the restart
[ "$(cat "$STATE/fails")" = "0" ] || fail "invalid tunables: restart did not happen"
grep -q -- "--user start mock-plasmashell.service" "$SYSLOG" || fail "invalid tunables: unit was not restarted"

# --- inactive graphical session: skip and reset the counter ---
reset_case
echo 1 > "$STATE/fails"
export MOCK_SESSION_RC=3
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "0" ] || fail "inactive session did not reset the counter"
if restarted; then fail "restarted outside a graphical session"; fi

# --- package-manager lock: skip without touching anything ---
reset_case
echo 1 > "$STATE/fails"
: > "$WORK/pacman.lock"
export PLASMASHELL_WATCHDOG_PKG_LOCKS="$WORK/other.lock $WORK/pacman.lock"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "1" ] || fail "lock guard changed state"
[ ! -s "$SYSLOG" ] || fail "lock guard called systemctl"

# --- deprecated PACMAN_LOCK alias still works ---
reset_case
unset PLASMASHELL_WATCHDOG_PKG_LOCKS
export PLASMASHELL_WATCHDOG_PACMAN_LOCK="$WORK/pacman.lock"
"$WATCHDOG"
[ ! -s "$SYSLOG" ] || fail "PACMAN_LOCK alias ignored"

# --- stale lock is ignored and reported once ---
reset_case
touch -d '2 hours ago' "$WORK/pacman.lock"
export PLASMASHELL_WATCHDOG_PKG_LOCKS="$WORK/pacman.lock"
export PLASMASHELL_WATCHDOG_PKG_LOCK_MAX_AGE=3600
"$WATCHDOG"
[ -s "$BUSLOG" ] || fail "stale lock blocked the probe"
grep -q "stale package-manager lock" "$LOGGERLOG" || fail "stale lock was not reported"
"$WATCHDOG"
[ "$(grep -c "stale package-manager lock" "$LOGGERLOG")" = "1" ] || fail "stale lock reported more than once"
rm -f "$WORK/pacman.lock"

# --- running package-manager process: skip ---
reset_case
echo 1 > "$STATE/fails"
export MOCK_PGREP_MATCH="fakepkgmgr"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "1" ] || fail "process guard changed state"
[ ! -s "$SYSLOG" ] || fail "process guard called systemctl"

# --- missing plasmashell binary: skip ---
reset_case
echo 1 > "$STATE/fails"
export PLASMASHELL_WATCHDOG_BINARY="$WORK/no-such-binary"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "1" ] || fail "binary guard changed state"
[ ! -s "$SYSLOG" ] || fail "binary guard called systemctl"

# --- default session target is plasma-workspace.target ---
reset_case
unset PLASMASHELL_WATCHDOG_SESSION_TARGET
"$WATCHDOG"
grep -q -- "--user is-active --quiet plasma-workspace.target" "$SYSLOG" || fail "default session target is not plasma-workspace.target"

# --- default binary comes from PATH; none found: skip ---
reset_case
unset PLASMASHELL_WATCHDOG_BINARY
TOOLS="$WORK/tools"
mkdir -p "$TOOLS"
for t in bash id date mkdir flock cat stat timeout sleep head; do
    ln -sf "$(command -v "$t")" "$TOOLS/$t"
done
PATH="$MOCKBIN:$TOOLS" "$WATCHDOG"
[ ! -s "$SYSLOG" ] || fail "no plasmashell in PATH: watchdog should stay idle"
: > "$MOCKBIN/plasmashell"
chmod +x "$MOCKBIN/plasmashell"
PATH="$MOCKBIN:$TOOLS" "$WATCHDOG"
[ -s "$SYSLOG" ] || fail "plasmashell in PATH was not found"
rm -f "$MOCKBIN/plasmashell"

# --- failed unit: start it, but never send SIGKILL ---
reset_case
export MOCK_UNIT_STATE=failed
"$WATCHDOG"
grep -q -- "--user start mock-plasmashell.service" "$SYSLOG" || fail "failed unit was not started"
grep -q -- "--user reset-failed mock-plasmashell.service" "$SYSLOG" || fail "failed unit: reset-failed missing"
if grep -q -- "kill" "$SYSLOG"; then fail "failed unit: kill should not be sent"; fi
[ "$(cat "$STATE/fails")" = "0" ] || fail "failed unit: counter not reset"

# --- failed start is logged ---
reset_case
export MOCK_UNIT_STATE=failed
export MOCK_START_RC=1
"$WATCHDOG"
grep -q "failed to start mock-plasmashell.service" "$LOGGERLOG" || fail "failed start was not logged"

# --- failed real unit, but plasmashell runs outside it: hands off ---
reset_case
export PLASMASHELL_WATCHDOG_UNIT="plasma-plasmashell.service"
export MOCK_UNIT_STATE=failed
export MOCK_PGREP_MATCH="plasmashell"
"$WATCHDOG"
if grep -q -- "--user start" "$SYSLOG"; then fail "started a second shell next to an outside one"; fi
grep -q -- "-u $(id -u) -x plasmashell" "$PGREPLOG" || fail "pgrep is not limited to the current user"

# --- inactive unit: deliberate stop, hands off by default ---
reset_case
export MOCK_UNIT_STATE=inactive
"$WATCHDOG"
if grep -qE -- "kill|--user start|reset-failed" "$SYSLOG"; then
    fail "resurrected a cleanly stopped unit"
fi

# --- inactive unit with RESTART_INACTIVE=1: start it ---
reset_case
export MOCK_UNIT_STATE=inactive
export PLASMASHELL_WATCHDOG_RESTART_INACTIVE=1
"$WATCHDOG"
grep -q -- "--user start mock-plasmashell.service" "$SYSLOG" || fail "RESTART_INACTIVE=1: unit was not started"
if grep -q -- "kill" "$SYSLOG"; then fail "inactive unit: kill should not be sent"; fi

# --- activating unit: hands off ---
reset_case
export MOCK_UNIT_STATE=activating
"$WATCHDOG"
if grep -qE -- "kill|--user start|reset-failed" "$SYSLOG"; then
    fail "interfered with an activating unit"
fi
[ ! -e "$STATE/fails" ] || fail "activating unit: counter should stay untouched"

# --- notification: queued on restart, shown once the new shell answers ---
reset_case
export MOCK_BUS_RC=1
export PLASMASHELL_WATCHDOG_THRESHOLD=1
"$WATCHDOG"
restarted || fail "notify case: no restart"
[ -s "$STATE/notify_pending" ] || fail "notification was not queued on restart"
[ ! -s "$NOTIFYLOG" ] || fail "notification sent while the shell was being restarted"
export MOCK_BUS_RC=0
export PLASMASHELL_WATCHDOG_GRACE=0
"$WATCHDOG"
grep -q "Plasma was restarted" "$NOTIFYLOG" || fail "notification was not sent after recovery"
grep -q "no D-Bus reply" "$NOTIFYLOG" || fail "notification lacks the reason"
[ ! -e "$STATE/notify_pending" ] || fail "pending notification was not cleared"
"$WATCHDOG"
[ "$(grep -c Notify "$NOTIFYLOG")" = "1" ] || fail "notification sent more than once"

# --- notification localized for Russian locales ---
reset_case
export PLASMASHELL_WATCHDOG_GRACE=0
echo "$(date +%s) unit is 'failed'" > "$STATE/notify_pending"
LANG=ru_RU.UTF-8 "$WATCHDOG"
grep -q "Plasma была перезапущена" "$NOTIFYLOG" || fail "Russian notification missing"

# --- notification server unavailable: kept for the next run ---
reset_case
export PLASMASHELL_WATCHDOG_GRACE=0
export MOCK_NOTIFY_RC=1
echo "$(date +%s) test" > "$STATE/notify_pending"
"$WATCHDOG"
[ -s "$STATE/notify_pending" ] || fail "undelivered notification was dropped"

# --- stale pending notification is dropped silently ---
reset_case
export PLASMASHELL_WATCHDOG_GRACE=0
echo "$(( $(date +%s) - 3600 )) test" > "$STATE/notify_pending"
"$WATCHDOG"
[ ! -s "$NOTIFYLOG" ] || fail "stale notification was shown"
[ ! -e "$STATE/notify_pending" ] || fail "stale notification was kept"

# --- NOTIFY=0: nothing queued ---
reset_case
export PLASMASHELL_WATCHDOG_NOTIFY=0
export MOCK_BUS_RC=1
export PLASMASHELL_WATCHDOG_THRESHOLD=1
"$WATCHDOG"
restarted || fail "NOTIFY=0 case: no restart"
[ ! -e "$STATE/notify_pending" ] || fail "NOTIFY=0 still queued a notification"

echo "PASS: test-watchdog"
exit 0
