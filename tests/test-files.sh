#!/bin/bash
# Static checks: unit files, installer paths, README/script env-var drift.
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO_DIR/plasmashell-watchdog.sh"
SERVICE="$REPO_DIR/systemd/plasmashell-watchdog.service"
TIMER="$REPO_DIR/systemd/plasmashell-watchdog.timer"
DROPIN="$REPO_DIR/systemd/plasma-plasmashell.service.d/plasmashell-watchdog.conf"
INSTALL="$REPO_DIR/install.sh"

fail() { echo "FAIL: $*"; exit 1; }
has() { grep -qE -- "$2" "$1" || fail "$3"; }

for f in "$SCRIPT" "$SERVICE" "$TIMER" "$DROPIN" "$INSTALL"; do
    [ -f "$f" ] || fail "missing file: ${f#"$REPO_DIR"/}"
done

has "$SERVICE" '^ExecStart=%h/\.local/bin/plasmashell-watchdog\.sh$' "service ExecStart mismatch"
has "$SERVICE" '^Type=oneshot$' "service must be Type=oneshot"
has "$SERVICE" '^LogLevelMax=warning$' "service must keep LogLevelMax=warning"
has "$SERVICE" '^MemoryMax=' "service memory limit missing"
has "$SERVICE" '^Nice=' "service Nice missing"

has "$TIMER" '^OnUnitActiveSec=15s$' "timer interval is not 15s"
has "$TIMER" '^Unit=plasmashell-watchdog\.service$' "timer must activate the watchdog service"
has "$TIMER" '^WantedBy=plasma-workspace\.target$' "timer must be wanted by plasma-workspace.target"
has "$TIMER" '^PartOf=plasma-workspace\.target$' "timer must stop with the Plasma session"

has "$DROPIN" '^TimeoutStopSec=10$' "drop-in must set TimeoutStopSec=10"

has "$INSTALL" '\.local/bin' "installer must use .local/bin"
has "$INSTALL" 'plasma-plasmashell\.service\.d' "installer must install the drop-in"
has "$INSTALL" '--no-dropin' "installer must offer --no-dropin"
has "$INSTALL" '--system' "installer must offer --system"

# runtime must not depend on gdbus/glib2
if grep -q 'gdbus' "$SCRIPT"; then fail "script must probe with busctl, not gdbus"; fi

# README env-var tables must match the variables the script reads
script_vars="$(grep -oE 'PLASMASHELL_WATCHDOG_[A-Z_]+' "$SCRIPT" | sort -u)"
for readme in README.md README.ru.md; do
    readme_vars="$(grep -oE 'PLASMASHELL_WATCHDOG_[A-Z_]+' "$REPO_DIR/$readme" | sort -u)"
    [ "$script_vars" = "$readme_vars" ] || fail "$readme env vars differ from the script"
done

echo "PASS: test-files"
exit 0
