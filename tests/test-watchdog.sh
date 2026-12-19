#!/bin/bash
# Hermetic behaviour tests for plasmashell-watchdog.sh.
# systemctl, gdbus and logger are mocked; no real units or session are touched.
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WATCHDOG="$REPO_DIR/plasmashell-watchdog.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/plasmashell-watchdog-test.XXXXXX")" || exit 1
MOCKBIN="$WORK/bin"
STATE="$WORK/state"
SYSLOG="$WORK/systemctl.log"
GDBUSLOG="$WORK/gdbus.log"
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
    *) exit 0 ;;
esac
EOF
cat > "$MOCKBIN/gdbus" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$MOCK_GDBUSLOG"
exit "${MOCK_GDBUS_RC:-0}"
EOF
cat > "$MOCKBIN/logger" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$MOCK_LOGGERLOG"
exit 0
EOF
chmod +x "$MOCKBIN/systemctl" "$MOCKBIN/gdbus" "$MOCKBIN/logger"

export PATH="$MOCKBIN:$PATH"
export MOCK_SYSLOG="$SYSLOG"
export MOCK_GDBUSLOG="$GDBUSLOG"
export MOCK_LOGGERLOG="$LOGGERLOG"

export PLASMASHELL_WATCHDOG_UNIT="mock-plasmashell.service"
export PLASMASHELL_WATCHDOG_STATE_DIR="$STATE"
export PLASMASHELL_WATCHDOG_TAG="plasmashell-watchdog-test"

fail() { echo "FAIL: $*"; exit 1; }

reset_case() {
    rm -f "$STATE/fails" "$STATE/last_restart"
    : > "$SYSLOG"
    : > "$GDBUSLOG"
    : > "$LOGGERLOG"
    export PLASMASHELL_WATCHDOG_DEST="org.kde.plasmashell"
    export PLASMASHELL_WATCHDOG_OBJECT_PATH="/PlasmaShell"
    export PLASMASHELL_WATCHDOG_SESSION_TARGET="graphical-session.target"
    export PLASMASHELL_WATCHDOG_BINARY="/bin/true"
    export PLASMASHELL_WATCHDOG_PACMAN_LOCK="$WORK/no-pacman.lock"
    export PLASMASHELL_WATCHDOG_THRESHOLD=2
    export PLASMASHELL_WATCHDOG_TIMEOUT=2
    export PLASMASHELL_WATCHDOG_GRACE=25
    export PLASMASHELL_WATCHDOG_COOLDOWN=60
    export MOCK_GDBUS_RC=0
    export MOCK_SESSION_RC=0
    export MOCK_UNIT_STATE=active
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
export MOCK_GDBUS_RC=1
export PLASMASHELL_WATCHDOG_THRESHOLD=3
"$WATCHDOG"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "2" ] || fail "expected two recorded failures"
if restarted; then fail "restarted below threshold"; fi

# --- threshold reached: SIGKILL + reset-failed + start ---
reset_case
export MOCK_GDBUS_RC=1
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
: > "$GDBUSLOG"
export PLASMASHELL_WATCHDOG_GRACE=300
"$WATCHDOG"
if restarted; then fail "grace period ignored"; fi
[ "$(cat "$STATE/fails")" = "0" ] || fail "counter changed during grace"
if [ -s "$GDBUSLOG" ]; then fail "probe ran during grace"; fi

# --- cooldown: failure is counted, but restart is suppressed ---
reset_case
now=$(date +%s)
echo "$now" > "$STATE/last_restart"
export PLASMASHELL_WATCHDOG_GRACE=0
export PLASMASHELL_WATCHDOG_COOLDOWN=300
export PLASMASHELL_WATCHDOG_THRESHOLD=1
export MOCK_GDBUS_RC=1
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
export MOCK_GDBUS_RC=1
export PLASMASHELL_WATCHDOG_THRESHOLD=2
printf 'garbage\n' > "$STATE/fails"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "1" ] || fail "corrupted counter was not tolerated"
if restarted; then fail "restarted on a corrupt counter"; fi

# --- invalid numeric tunables fall back to defaults ---
reset_case
export MOCK_GDBUS_RC=1
export PLASMASHELL_WATCHDOG_THRESHOLD="bogus"
export PLASMASHELL_WATCHDOG_TIMEOUT="nope"
export PLASMASHELL_WATCHDOG_GRACE="x"
export PLASMASHELL_WATCHDOG_COOLDOWN="y"
echo 2 > "$STATE/fails"   # default threshold is 3 -> this failure triggers a restart
"$WATCHDOG"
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
export PLASMASHELL_WATCHDOG_PACMAN_LOCK="$WORK/pacman.lock"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "1" ] || fail "pacman guard changed state"
[ ! -s "$SYSLOG" ] || fail "pacman guard called systemctl"

# --- missing plasmashell binary: skip ---
reset_case
echo 1 > "$STATE/fails"
export PLASMASHELL_WATCHDOG_BINARY="$WORK/no-such-binary"
"$WATCHDOG"
[ "$(cat "$STATE/fails")" = "1" ] || fail "binary guard changed state"
[ ! -s "$SYSLOG" ] || fail "binary guard called systemctl"

# --- inactive unit: start it, but never send SIGKILL ---
reset_case
export MOCK_UNIT_STATE=inactive
"$WATCHDOG"
grep -q -- "--user start mock-plasmashell.service" "$SYSLOG" || fail "inactive unit was not started"
grep -q -- "--user reset-failed mock-plasmashell.service" "$SYSLOG" || fail "inactive unit: reset-failed missing"
if grep -q -- "kill" "$SYSLOG"; then fail "inactive unit: kill should not be sent"; fi
[ "$(cat "$STATE/fails")" = "0" ] || fail "inactive unit: counter not reset"

# --- activating unit: hands off ---
reset_case
export MOCK_UNIT_STATE=activating
"$WATCHDOG"
if grep -qE -- "kill|--user start|reset-failed" "$SYSLOG"; then
    fail "interfered with an activating unit"
fi
[ ! -e "$STATE/fails" ] || fail "activating unit: counter should stay untouched"

echo "PASS: test-watchdog"
exit 0
