#!/bin/bash
# Hermetic tests for install.sh / --uninstall.
# Uses a throwaway HOME and mocked systemctl/id; the real user session is untouched.
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALL="$REPO_DIR/install.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/plasmashell-watchdog-install.XXXXXX")" || exit 1
MOCKBIN="$WORK/mockbin"
ROOTBIN="$WORK/rootbin"
LOG="$WORK/systemctl.log"
mkdir -p "$MOCKBIN" "$ROOTBIN"

# shellcheck disable=SC2329  # invoked via trap
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

cat > "$MOCKBIN/systemctl" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$MOCK_SYSLOG"
exit 0
EOF
: > "$MOCKBIN/busctl"
cat > "$ROOTBIN/id" <<'EOF'
#!/bin/bash
printf '0\n'
EOF
chmod +x "$MOCKBIN/systemctl" "$MOCKBIN/busctl" "$ROOTBIN/id"

fail() { echo "FAIL: $*"; exit 1; }

run_install() {
    # usage: run_install <home> <log> [args...]
    home="$1"
    log="$2"
    shift 2
    MOCK_SYSLOG="$log" HOME="$home" XDG_CONFIG_HOME="$home/.config" \
        PATH="$MOCKBIN:$PATH" "$INSTALL" "$@"
}

assert_installed() {
    home="$1"
    [ -x "$home/.local/bin/plasmashell-watchdog.sh" ] || fail "script is missing or not executable"
    cmp -s "$REPO_DIR/plasmashell-watchdog.sh" "$home/.local/bin/plasmashell-watchdog.sh" || fail "installed script differs from repo"
    cmp -s "$REPO_DIR/systemd/plasmashell-watchdog.service" "$home/.config/systemd/user/plasmashell-watchdog.service" || fail "service unit differs from repo"
    cmp -s "$REPO_DIR/systemd/plasmashell-watchdog.timer" "$home/.config/systemd/user/plasmashell-watchdog.timer" || fail "timer unit differs from repo"
    cmp -s "$REPO_DIR/systemd/plasma-plasmashell.service.d/plasmashell-watchdog.conf" "$home/.config/systemd/user/plasma-plasmashell.service.d/plasmashell-watchdog.conf" || fail "drop-in differs from repo"
}

# --- fresh HOME: install creates everything, uninstall removes everything ---
: > "$LOG"
home="$WORK/home-fresh"
out="$(cd "$WORK" && run_install "$home" "$LOG" 2>&1)" || fail "fresh install failed: $out"
assert_installed "$home"
case "$out" in
    *"Installed plasmashell-watchdog."*) ;;
    *) fail "installer did not print its success summary" ;;
esac
grep -q -- "--user daemon-reload" "$LOG" || fail "daemon-reload was not called"
grep -q -- "--user reenable plasmashell-watchdog.timer" "$LOG" || fail "timer was not (re)enabled"
grep -q -- "--user start plasmashell-watchdog.timer" "$LOG" || fail "timer was not started"
grep -q -- "--user start plasmashell-watchdog.service" "$LOG" || fail "first probe was not run"

# idempotent second install
: > "$LOG"
run_install "$home" "$LOG" >/dev/null 2>&1 || fail "second install failed"
assert_installed "$home"

# uninstall
: > "$LOG"
run_install "$home" "$LOG" --uninstall >/dev/null 2>&1 || fail "uninstall failed"
[ ! -e "$home/.local/bin/plasmashell-watchdog.sh" ] || fail "script was not removed"
[ ! -e "$home/.config/systemd/user/plasmashell-watchdog.service" ] || fail "service was not removed"
[ ! -e "$home/.config/systemd/user/plasmashell-watchdog.timer" ] || fail "timer was not removed"
[ ! -e "$home/.config/systemd/user/plasma-plasmashell.service.d" ] || fail "empty drop-in dir was not removed"
grep -q -- "--user disable --now plasmashell-watchdog.timer" "$LOG" || fail "timer was not disabled"
grep -q -- "--user daemon-reload" "$LOG" || fail "daemon-reload was not called on uninstall"

# --- populated HOME: unrelated files survive install and uninstall ---
home="$WORK/home-populated"
mkdir -p "$home/.local/bin" "$home/.config/systemd/user/plasma-plasmashell.service.d"
echo keep > "$home/.local/bin/other-tool"
echo keep > "$home/.config/systemd/user/other.service"
echo keep > "$home/.config/systemd/user/plasma-plasmashell.service.d/other.conf"
: > "$LOG"
run_install "$home" "$LOG" >/dev/null 2>&1 || fail "install into populated HOME failed"
assert_installed "$home"
[ -f "$home/.local/bin/other-tool" ] || fail "unrelated bin file lost on install"
[ -f "$home/.config/systemd/user/other.service" ] || fail "unrelated unit lost on install"
[ -f "$home/.config/systemd/user/plasma-plasmashell.service.d/other.conf" ] || fail "unrelated drop-in lost on install"

run_install "$home" "$LOG" --uninstall >/dev/null 2>&1 || fail "uninstall from populated HOME failed"
[ ! -e "$home/.local/bin/plasmashell-watchdog.sh" ] || fail "script was not removed (populated)"
[ -f "$home/.local/bin/other-tool" ] || fail "unrelated bin file removed"
[ -f "$home/.config/systemd/user/other.service" ] || fail "unrelated unit removed"
[ -f "$home/.config/systemd/user/plasma-plasmashell.service.d/other.conf" ] || fail "unrelated drop-in removed"
[ -d "$home/.config/systemd/user/plasma-plasmashell.service.d" ] || fail "non-empty drop-in dir was removed"

# second uninstall is harmless
run_install "$home" "$LOG" --uninstall >/dev/null 2>&1 || fail "second uninstall failed"
[ -f "$home/.local/bin/other-tool" ] || fail "unrelated bin file removed by second uninstall"

# --- --no-dropin: no drop-in, and an old one is removed ---
home="$WORK/home-nodropin"
run_install "$home" "$LOG" >/dev/null 2>&1 || fail "install before --no-dropin failed"
[ -f "$home/.config/systemd/user/plasma-plasmashell.service.d/plasmashell-watchdog.conf" ] || fail "drop-in missing before --no-dropin"
run_install "$home" "$LOG" --no-dropin >/dev/null 2>&1 || fail "--no-dropin install failed"
[ -x "$home/.local/bin/plasmashell-watchdog.sh" ] || fail "--no-dropin: script missing"
[ ! -e "$home/.config/systemd/user/plasma-plasmashell.service.d" ] || fail "--no-dropin: drop-in was not removed"

# --- --system: packaging layout under DESTDIR, no systemctl, root allowed ---
: > "$LOG"
dest="$WORK/pkgroot"
MOCK_SYSLOG="$LOG" HOME="$WORK/nohome" PATH="$ROOTBIN:$MOCKBIN:$PATH" \
    "$INSTALL" --system --prefix /usr --destdir "$dest" >/dev/null 2>&1 || fail "--system install failed"
[ -x "$dest/usr/bin/plasmashell-watchdog" ] || fail "--system: script missing"
grep -q '^ExecStart=/usr/bin/plasmashell-watchdog$' "$dest/usr/lib/systemd/user/plasmashell-watchdog.service" || fail "--system: ExecStart not rewritten"
cmp -s "$REPO_DIR/systemd/plasmashell-watchdog.timer" "$dest/usr/lib/systemd/user/plasmashell-watchdog.timer" || fail "--system: timer differs"
[ -f "$dest/usr/lib/systemd/user/plasma-plasmashell.service.d/plasmashell-watchdog.conf" ] || fail "--system: drop-in missing"
[ ! -e "$WORK/nohome" ] || fail "--system touched HOME"
[ ! -s "$LOG" ] || fail "--system called systemctl"

dest="$WORK/pkgroot-nodropin"
"$INSTALL" --system --destdir="$dest" --no-dropin >/dev/null 2>&1 || fail "--system --no-dropin failed"
[ ! -e "$dest/usr/lib/systemd/user/plasma-plasmashell.service.d" ] || fail "--system --no-dropin installed the drop-in"

out="$("$INSTALL" --system --prefix relative 2>&1)" && fail "relative --prefix was accepted"

# --- help, bad option, root refusal ---
: > "$LOG"
out="$(run_install "$home" "$LOG" --help 2>&1)"
case "$out" in
    *"Usage:"*) ;;
    *) fail "--help did not print usage" ;;
esac
[ ! -s "$LOG" ] || fail "--help called systemctl"

out="$(run_install "$home" "$LOG" --bogus 2>&1)"
rc=$?
[ "$rc" -eq 2 ] || fail "unknown option: expected exit 2, got $rc"
[ ! -s "$LOG" ] || fail "unknown option called systemctl"

out="$(MOCK_SYSLOG="$LOG" HOME="$home" XDG_CONFIG_HOME="$home/.config" PATH="$ROOTBIN:$PATH" "$INSTALL" 2>&1)"
rc=$?
[ "$rc" -ne 0 ] || fail "root install was not refused"
case "$out" in
    *"not root"*) ;;
    *) fail "root install refusal message is missing" ;;
esac

echo "PASS: test-install"
exit 0
