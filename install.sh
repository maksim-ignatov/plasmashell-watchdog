#!/bin/bash
# Install or uninstall plasmashell-watchdog.
#   default   : for the current user (no root), enables the timer
#   --system  : file layout for distro packages (PREFIX/DESTDIR), touches no
#               running systemd
set -u

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: ./install.sh [--no-dropin]
       ./install.sh --uninstall
       ./install.sh --system [--prefix DIR] [--destdir DIR] [--no-dropin]

Per-user install (default, no root):
  ~/.local/bin/plasmashell-watchdog.sh
  ~/.config/systemd/user/plasmashell-watchdog.{service,timer}
  ~/.config/systemd/user/plasma-plasmashell.service.d/plasmashell-watchdog.conf
and enables the timer.

Options:
  --uninstall      Remove the per-user files and disable the timer.
  --no-dropin      Do not install the TimeoutStopSec=10 drop-in for
                   plasma-plasmashell.service.
  --system         Install for a distro package instead:
                     PREFIX/bin/plasmashell-watchdog
                     PREFIX/lib/systemd/user/plasmashell-watchdog.{service,timer}
                     PREFIX/lib/systemd/user/plasma-plasmashell.service.d/…
                   Does not call systemctl; users enable the timer with
                   systemctl --user enable --now plasmashell-watchdog.timer
  --prefix DIR     Prefix for --system (default /usr).
  --destdir DIR    Staging root for --system (packaging), default empty.
  -h, --help       Show this help.
EOF
}

mode=user
dropin=1
prefix=/usr
destdir=
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --uninstall) mode=uninstall ;;
        --system) mode=system ;;
        --no-dropin) dropin=0 ;;
        --prefix)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            prefix="$2"; shift ;;
        --prefix=*) prefix="${1#*=}" ;;
        --destdir)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            destdir="$2"; shift ;;
        --destdir=*) destdir="${1#*=}" ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

SRC_SCRIPT="$REPO_DIR/plasmashell-watchdog.sh"
SRC_SERVICE="$REPO_DIR/systemd/plasmashell-watchdog.service"
SRC_TIMER="$REPO_DIR/systemd/plasmashell-watchdog.timer"
SRC_DROPIN="$REPO_DIR/systemd/plasma-plasmashell.service.d/plasmashell-watchdog.conf"

# --- distro package layout -------------------------------------------------
if [ "$mode" = system ]; then
    case "$prefix" in /*) ;; *) die "--prefix must be an absolute path" ;; esac
    bin_file="$destdir$prefix/bin/plasmashell-watchdog"
    unit_dir="$destdir$prefix/lib/systemd/user"
    install -Dm0755 "$SRC_SCRIPT" "$bin_file" || die "failed to install script"
    install -d "$unit_dir" || die "cannot create $unit_dir"
    sed "s|^ExecStart=.*|ExecStart=$prefix/bin/plasmashell-watchdog|" "$SRC_SERVICE" \
        > "$unit_dir/plasmashell-watchdog.service" || die "failed to install service unit"
    chmod 0644 "$unit_dir/plasmashell-watchdog.service"
    install -m0644 "$SRC_TIMER" "$unit_dir/plasmashell-watchdog.timer" || die "failed to install timer unit"
    if [ "$dropin" -eq 1 ]; then
        install -Dm0644 "$SRC_DROPIN" "$unit_dir/plasma-plasmashell.service.d/plasmashell-watchdog.conf" \
            || die "failed to install plasmashell drop-in"
    fi
    say "Installed plasmashell-watchdog into $destdir$prefix."
    exit 0
fi

# --- per-user ---------------------------------------------------------------
[ "$(id -u)" -ne 0 ] || die "run as your normal user, not root (or use --system for packaging)"

BIN_DIR="$HOME/.local/bin"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
DROPIN_DIR="$UNIT_DIR/plasma-plasmashell.service.d"
BIN_FILE="$BIN_DIR/plasmashell-watchdog.sh"
DROPIN_FILE="$DROPIN_DIR/plasmashell-watchdog.conf"

if [ "$mode" = uninstall ]; then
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
fi

command -v systemctl >/dev/null 2>&1 || die "systemctl not found (systemd is required)"
command -v busctl >/dev/null 2>&1 || say "warning: busctl not found; the D-Bus probe will fail"
command -v plasmashell >/dev/null 2>&1 || say "warning: plasmashell not found in PATH; the watchdog will stay idle"

install -d "$BIN_DIR" "$UNIT_DIR" || die "cannot create install directories"
install -m 0755 "$SRC_SCRIPT" "$BIN_FILE" || die "failed to install script"
install -m 0644 "$SRC_SERVICE" "$UNIT_DIR/plasmashell-watchdog.service" || die "failed to install service unit"
install -m 0644 "$SRC_TIMER" "$UNIT_DIR/plasmashell-watchdog.timer" || die "failed to install timer unit"
if [ "$dropin" -eq 1 ]; then
    install -d "$DROPIN_DIR" || die "cannot create $DROPIN_DIR"
    install -m 0644 "$SRC_DROPIN" "$DROPIN_FILE" || die "failed to install plasmashell drop-in"
else
    rm -f "$DROPIN_FILE"
    rmdir "$DROPIN_DIR" 2>/dev/null || true
fi

systemctl --user daemon-reload || die "systemctl --user daemon-reload failed (is a systemd user session running?)"
# reenable drops symlinks of older versions (timers.target.wants)
systemctl --user reenable plasmashell-watchdog.timer || die "failed to enable timer"
systemctl --user start plasmashell-watchdog.timer >/dev/null 2>&1 || true
systemctl --user start plasmashell-watchdog.service >/dev/null 2>&1 || true

state=$(systemctl --user is-active plasma-plasmashell.service 2>/dev/null || true)
say "Installed plasmashell-watchdog."
say "  script : $BIN_FILE"
say "  units  : $UNIT_DIR/plasmashell-watchdog.{service,timer}"
if [ "$dropin" -eq 1 ]; then
    say "  drop-in: $DROPIN_FILE (TimeoutStopSec=10 for plasma-plasmashell.service)"
fi
say "  shell  : plasma-plasmashell.service is ${state:-unknown}"
say ""
say "Timer   : systemctl --user list-timers plasmashell-watchdog.timer"
say "Actions : journalctl --user -u plasmashell-watchdog.service -t plasmashell-watchdog"
say "Remove  : $REPO_DIR/install.sh --uninstall"
