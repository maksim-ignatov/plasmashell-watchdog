#!/bin/bash
# Install or uninstall plasmashell-watchdog for the current user (no root).
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/.local/bin"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
DROPIN_DIR="$UNIT_DIR/plasma-plasmashell.service.d"
BIN_FILE="$BIN_DIR/plasmashell-watchdog.sh"
DROPIN_FILE="$DROPIN_DIR/plasmashell-watchdog.conf"

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: ./install.sh [--uninstall]

Installs plasmashell-watchdog for the current user (no root):
  ~/.local/bin/plasmashell-watchdog.sh
  ~/.config/systemd/user/plasmashell-watchdog.{service,timer}
  ~/.config/systemd/user/plasma-plasmashell.service.d/plasmashell-watchdog.conf

Options:
  --uninstall   Remove the installed files and disable the timer.
  -h, --help    Show this help.
EOF
}

[ "$(id -u)" -ne 0 ] || die "run as your normal user, not root"

case "${1:-}" in
    -h|--help)
        usage
        exit 0
        ;;
    --uninstall)
        systemctl --user disable --now plasmashell-watchdog.timer >/dev/null 2>&1 || true
        systemctl --user stop plasmashell-watchdog.service >/dev/null 2>&1 || true
        rm -f "$BIN_FILE" \
              "$UNIT_DIR/plasmashell-watchdog.service" \
              "$UNIT_DIR/plasmashell-watchdog.timer" \
              "$DROPIN_FILE"
        rmdir "$DROPIN_DIR" 2>/dev/null || true
        systemctl --user daemon-reload >/dev/null 2>&1 || true
        say "plasmashell-watchdog removed."
        exit 0
        ;;
    "")
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac

command -v systemctl >/dev/null 2>&1 || die "systemctl not found (systemd is required)"
command -v gdbus >/dev/null 2>&1 || say "warning: gdbus not found; install glib2 or the probe will fail"

install -d "$BIN_DIR" "$UNIT_DIR" "$DROPIN_DIR" || die "cannot create install directories"
install -m 0755 "$REPO_DIR/plasmashell-watchdog.sh" "$BIN_FILE" || die "failed to install script"
install -m 0644 "$REPO_DIR/systemd/plasmashell-watchdog.service" "$UNIT_DIR/plasmashell-watchdog.service" || die "failed to install service unit"
install -m 0644 "$REPO_DIR/systemd/plasmashell-watchdog.timer" "$UNIT_DIR/plasmashell-watchdog.timer" || die "failed to install timer unit"
install -m 0644 "$REPO_DIR/systemd/plasma-plasmashell.service.d/plasmashell-watchdog.conf" "$DROPIN_FILE" || die "failed to install plasmashell drop-in"

systemctl --user daemon-reload || die "systemctl --user daemon-reload failed (is a systemd user session running?)"
systemctl --user enable --now plasmashell-watchdog.timer || die "failed to enable timer"
systemctl --user start plasmashell-watchdog.service >/dev/null 2>&1 || true

state=$(systemctl --user is-active plasma-plasmashell.service 2>/dev/null || true)
say "Installed plasmashell-watchdog."
say "  script : $BIN_FILE"
say "  units  : $UNIT_DIR/plasmashell-watchdog.{service,timer}"
say "  shell  : plasma-plasmashell.service is ${state:-unknown}"
say ""
say "Timer   : systemctl --user list-timers plasmashell-watchdog.timer"
say "Actions : journalctl --user -u plasmashell-watchdog.service -t plasmashell-watchdog"
say "Remove  : $REPO_DIR/install.sh --uninstall"
