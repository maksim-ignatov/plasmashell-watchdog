# AGENTS.md

Guidance for coding agents working on this repository.

## What this is

A tiny user-level systemd watchdog that restarts a hung KDE Plasma shell
(`plasmashell` alive but silent on D-Bus). Keep the runtime small,
dependency-free and quiet.

## Layout

- `plasmashell-watchdog.sh` — the entire runtime (bash + systemd's `busctl`,
  procps, util-linux, coreutils; no glib/gdbus).
- `systemd/` — service, timer, and a drop-in for `plasma-plasmashell.service`.
- `install.sh` — user-level installer (`--uninstall`, `--no-dropin`) and
  `--system` file layout for distro packages.
- `tests/` — `run.sh` runs all suites.
- `README.md` / `README.ru.md` — user docs; keep both in sync when behavior
  or env vars change.

## Checks

Run the suite and mirror CI before committing:

```bash
./tests/run.sh
bash -n plasmashell-watchdog.sh install.sh tests/*.sh
shellcheck plasmashell-watchdog.sh install.sh tests/*.sh
```

`tests/test-files.sh`, `tests/test-install.sh` and `tests/test-watchdog.sh`
are hermetic (throwaway `HOME`, mocked `systemctl`/`busctl`/`pgrep`/`logger`).
`tests/selftest.sh` uses real user systemd and exits 77 when it is missing.
Tests must stay hermetic: use throwaway units and `PLASMASHELL_WATCHDOG_*`
overrides, and leave the real `plasmashell`, real user unit files and real
session untouched.

## Conventions

- Runtime: probe the shell only in an active Plasma session
  (`plasma-workspace.target`), log only on action, wrap external calls in
  `timeout`.
- Never resurrect a shell the user stopped on purpose: `inactive` units and
  a `plasmashell` running outside the unit are hands-off by default.
- Keep it distro-neutral: no hard-coded binary paths, no single-distro
  assumptions.
- Tunables are `PLASMASHELL_WATCHDOG_*` env vars. When adding or changing one,
  update the script, both READMEs, and `tests/test-watchdog.sh` /
  `tests/test-files.sh`.
- New behavior needs a test: mocked in `tests/test-watchdog.sh`,
  real-systemd in `tests/selftest.sh`.
- Versioning is pre-1.0: annotated tags `v0.x.y`; never move a published tag.
  Record notable changes in `CHANGELOG.md` under `Unreleased`.
- The watchdog mitigates an upstream KDE bug; it is not a Plasma fix. Keep
  the root-cause note in the READMEs accurate.
