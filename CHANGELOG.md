# Changelog

All notable changes to this project are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.5.0] - 2026-12-19

### Changed

- Default `PLASMASHELL_WATCHDOG_THRESHOLD` lowered from 3 to 2: a hung shell
  is restarted ~20–40 s after the hang instead of ~45–60 s.

### Added

- Desktop notification after a restart, shown once the new shell answers
  (Russian or English by locale); `PLASMASHELL_WATCHDOG_NOTIFY=0` disables it.
- Arch Linux `PKGBUILD` in `packaging/arch/`.

## [0.4.0] - 2026-12-19

### Changed

- Default session target is `plasma-workspace.target` instead of
  `graphical-session.target`; the timer is `WantedBy`/`PartOf` it, so the
  watchdog no longer starts plasmashell in GNOME, Sway and other sessions.
  Reinstall (`./install.sh`) to move the timer off `timers.target`.
- A cleanly stopped (`inactive`) unit is no longer restarted by default
  (`PLASMASHELL_WATCHDOG_RESTART_INACTIVE=1` restores it); `failed` units and
  hung shells are still handled. A `plasmashell` running outside the unit is
  left alone.
- D-Bus probe uses `busctl` (systemd) instead of `gdbus`; glib2 is no longer
  required.
- `plasmashell` is looked up in `PATH` instead of `/usr/bin`.
- Package-upgrade guard: `PLASMASHELL_WATCHDOG_PKG_LOCKS` (list) replaces
  `PLASMASHELL_WATCHDOG_PACMAN_LOCK` (kept as an alias); running
  package-manager processes (`PLASMASHELL_WATCHDOG_PKG_PROCS`) are respected;
  lock files older than `PLASMASHELL_WATCHDOG_PKG_LOCK_MAX_AGE` are ignored and
  reported once.
- `pgrep` fallback only matches the current user's plasmashell.
- Timer starts 1 min after the session (`OnActiveSec`) instead of after boot;
  service `TimeoutStartSec` raised to 90 s.

### Added

- `install.sh --system [--prefix] [--destdir]` for distro packages.
- `install.sh --no-dropin` to skip the `TimeoutStopSec=10` drop-in.
- A failed restart attempt is logged at `err` level.

### Fixed

- README: stray "Telegram" in the package-manager note.

## [0.3.0] - 2026-12-19

### Added

- `AGENTS.md` with conventions and checks for coding agents.
- `tests/test-files.sh`: static checks for systemd units, installer paths and
  README/script env-var drift.
- `tests/test-watchdog.sh` cases for invalid numeric tunables.
- `.github/workflows/release.yml`: automatic GitHub release on `v*` tags.

### Changed

- Invalid, zero or non-numeric `THRESHOLD` / `TIMEOUT` and non-numeric
  `GRACE` / `COOLDOWN` now fall back to defaults instead of breaking
  comparisons.
- CI: explicit `contents: read` permission and concurrency cancellation.

## [0.2.0] - 2026-12-19

### Added

- Test suites: `tests/test-install.sh`, `tests/test-watchdog.sh`,
  `tests/selftest.sh`, `tests/run.sh`.
- Env overrides for unit, D-Bus target/path, session target, binary and
  package-manager lock.

### Fixed

- Do not send `SIGKILL` to inactive/failed units; just start them.
- Restrict the `pgrep plasmashell` fallback to the real
  `plasma-plasmashell.service`.

## [0.1.0] - 2026-12-19

### Added

- Initial release: `plasmashell-watchdog.sh`, systemd units,
  `TimeoutStopSec=10` drop-in, installer and documentation.
