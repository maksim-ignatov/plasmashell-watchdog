# Changelog

All notable changes to this project are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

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
