# plasmashell-watchdog

[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![ci](https://github.com/maksim-ignatov/plasmashell-watchdog/actions/workflows/ci.yml/badge.svg)](https://github.com/maksim-ignatov/plasmashell-watchdog/actions/workflows/ci.yml)

A small, quiet systemd user watchdog that revives a hung **KDE Plasma** shell.

If the panel is frozen, icons do not react, and `plasmashell` is alive but no
longer answers on D-Bus — this restarts it automatically.

*Read this in other languages: [Русский](README.ru.md).*

## The problem

In KDE Plasma 6.8.x `plasmashell` can deadlock after a QML drag-and-drop error
in the Kickoff launcher (`kicker/ItemListView.qml: TypeError: Cannot read
property 'dragActive' of null`) or in the task manager
(`taskmanager/main.qml: Don't know how to encode variant of type QMetaType()
as mime type ""`).

Symptoms:

- the panel / taskbar does not react to clicks;
- the process is still running, but `org.kde.plasmashell` returns `NoReply` on
  D-Bus, so `spectacle`, `kquitapp6` and other clients hang;
- `systemctl --user restart plasma-plasmashell.service` appears to hang for
  ~90 seconds, because the deadlocked shell ignores `SIGTERM`;
- `kquitapp6 plasmashell` hangs forever waiting for a D-Bus reply;
- systemd's `Restart=on-failure` does not help: the process never exits.

Manual recovery from a terminal (works even without this project):

```bash
systemctl --user kill -s SIGKILL plasma-plasmashell.service
# systemd (Restart=on-failure) brings up a fresh shell within a second or two
```

## What it does

Every 15 seconds a systemd timer runs a one-shot check:

1. skips unless a graphical session is active (`graphical-session.target`);
2. probes `org.kde.plasmashell` with a read-only D-Bus `Introspect` call
   (~5 ms, 5 s timeout);
3. counts consecutive failures; after **3 in a row** (~45–60 s) it sends
   `SIGKILL`, and systemd starts a fresh shell;
4. leaves the new shell alone for **25 s** and never restarts more often than
   once per **60 s**.

It writes to the journal only when it actually restarts something.

## Quiet by default

- Runs entirely in the user session — no root, no daemon, no extra packages.
  Dependencies: `bash`, `systemd`, `gdbus` (`glib2`), `logger`, `flock`,
  `timeout`.
- One `oneshot` process every 15 s that exits immediately; a `flock` lock
  prevents overlapping runs.
- Low priority and capped: `Nice=15`, `IOSchedulingClass=idle`,
  `CPUQuota=20%`, `MemoryMax=96M`.
- Every external call has a timeout; the whole run is capped at 60 s.
- `LogLevelMax=warning`: the journal stays quiet while everything is healthy.
- Hands off when the unit is `activating`/`deactivating`, during a `pacman`
  transaction, or outside an active graphical session (greeter, logout,
  shutdown).
- Installs a drop-in with `TimeoutStopSec=10`, so manual
  `systemctl --user restart plasma-plasmashell.service` finishes in ≤10 s
  instead of ~90 s.

## Install

```bash
git clone https://github.com/maksim-ignatov/plasmashell-watchdog.git
cd plasmashell-watchdog
./install.sh
```

The installer is user-level (no `sudo`) and copies:

- `~/.local/bin/plasmashell-watchdog.sh`
- `~/.config/systemd/user/plasmashell-watchdog.{service,timer}`
- `~/.config/systemd/user/plasma-plasmashell.service.d/plasmashell-watchdog.conf`

Then it reloads the user manager, enables and starts the timer.

### Uninstall

```bash
./install.sh --uninstall
```

## Usage

```bash
# is the timer armed?
systemctl --user list-timers plasmashell-watchdog.timer

# run one check right now (silent if all is well)
systemctl --user start plasmashell-watchdog.service

# restarts only (actions are logged at warning level)
journalctl --user -u plasmashell-watchdog.service -t plasmashell-watchdog

# result of the last run
systemctl --user show plasmashell-watchdog.service -p Result -p ExecMainExitTimestamp
```

### Tests

```bash
./tests/run.sh
```

| Suite | What it covers | Requirements |
|---|---|---|
| `tests/test-files.sh` | static checks: systemd units, drop-in, installer paths, README/script env-var drift | none |
| `tests/test-install.sh` | install into a throwaway `HOME` + mocked `systemctl`, idempotent reinstall, `--uninstall`, unrelated files preserved, `--help`, bad option, root refusal | none |
| `tests/test-watchdog.sh` | healthy probe, failure counting, threshold → `SIGKILL` + `reset-failed` + `start`, grace, cooldown, corrupt state, inactive session, pacman lock, missing binary, inactive unit, activating unit — with mocked `systemctl`/`gdbus`/`logger` | none |
| `tests/selftest.sh` | real systemd integration: detects a hung throwaway unit, kills it, verifies a new PID, grace period | systemd user session + session D-Bus (skips otherwise) |

`tests/run.sh` exits non-zero if anything fails; a skipped suite is not a
failure.

## Configuration

Defaults can be overridden with a systemd drop-in:

```bash
systemctl --user edit plasmashell-watchdog.service
```

```ini
[Service]
Environment=PLASMASHELL_WATCHDOG_THRESHOLD=2
Environment=PLASMASHELL_WATCHDOG_TIMEOUT=5
Environment=PLASMASHELL_WATCHDOG_GRACE=25
Environment=PLASMASHELL_WATCHDOG_COOLDOWN=60
```

| Variable | Default | Meaning |
|---|---|---|
| `PLASMASHELL_WATCHDOG_THRESHOLD` | `3` | Consecutive failed probes before a restart |
| `PLASMASHELL_WATCHDOG_TIMEOUT` | `5` | D-Bus probe timeout, seconds |
| `PLASMASHELL_WATCHDOG_GRACE` | `25` | Seconds to leave a freshly restarted shell alone |
| `PLASMASHELL_WATCHDOG_COOLDOWN` | `60` | Minimum seconds between restarts |
| `PLASMASHELL_WATCHDOG_UNIT` | `plasma-plasmashell.service` | Unit to watch |
| `PLASMASHELL_WATCHDOG_DEST` | `org.kde.plasmashell` | D-Bus name to probe |
| `PLASMASHELL_WATCHDOG_OBJECT_PATH` | `/PlasmaShell` | D-Bus object path to probe |
| `PLASMASHELL_WATCHDOG_SESSION_TARGET` | `graphical-session.target` | Session target that must be active |
| `PLASMASHELL_WATCHDOG_BINARY` | `/usr/bin/plasmashell` | Binary that must exist |
| `PLASMASHELL_WATCHDOG_PACMAN_LOCK` | `/var/lib/pacman/db.lck` | Package-manager lock to respect |
| `PLASMASHELL_WATCHDOG_STATE_DIR` | `$XDG_RUNTIME_DIR/plasmashell-watchdog` | State directory |
| `PLASMASHELL_WATCHDOG_TAG` | `plasmashell-watchdog` | `logger` tag |

The check interval is set in
`~/.config/systemd/user/plasmashell-watchdog.timer` (`OnUnitActiveSec=15s`).

## Requirements

- KDE Plasma 6 with a systemd user manager (tested on Plasma 6.8.3 / 6.8.4,
  Wayland, CachyOS/Arch, NVIDIA, systemd 262);
- `gdbus` from `glib2` (already present on most Plasma installations);
- `bash`, `flock`, `logger`, `timeout` (standard userland).

The Telegram/pacman guard is Arch-specific; on other distributions it is a
harmless no-op.

## Scope

This is a workaround for an upstream Plasma bug, not a fix. It keeps a hung
shell from ruining the session; the root cause (QML drag-and-drop in the
Kickoff launcher and task manager) belongs to KDE. Until it is fixed upstream,
avoiding drag-and-drop in the launcher/taskbar lowers the chance of triggering
it.

Not affiliated with KDE.

## Changelog

See [CHANGELOG.md](CHANGELOG.md).

## License

MIT — see [LICENSE](LICENSE).
