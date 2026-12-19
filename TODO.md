# TODO

Review before making the project public. Ordered by importance.

## Must fix

- [x] 1. Do not start plasmashell in non-Plasma sessions (GNOME, Sway, …):
      default session target `plasma-workspace.target`; bind the timer to it.
- [x] 2. Do not resurrect a deliberately stopped shell: restart only `failed`
      units; `inactive` is opt-in; hands off when plasmashell runs outside
      the unit (`plasmashell --replace`, `systemdBoot=false`).
- [x] 3. README: stray "Telegram" in the pacman guard note.

## Portability

- [x] 4. Package-manager guard beyond pacman: detect running package-manager
      processes (dpkg/rpm locks always exist, so file existence is useless
      there); ignore stale lock files instead of disabling the watchdog forever.
- [x] 5. Find `plasmashell` via `PATH` instead of hard-coded `/usr/bin`
      (NixOS etc.).
- [x] 6. Probe with `busctl` (ships with systemd) instead of `gdbus` (glib2).
- [x] 7. `pgrep` fallback must only match the current user's plasmashell.
- [x] 8. Packaging: `install.sh --system --prefix --destdir` for distro
      packages (no hard-coded `%h/.local/bin`).
- [x] 9. Make the `TimeoutStopSec=10` drop-in opt-out (`--no-dropin`) and
      document that it changes Plasma's own unit.

## Minor

- [x] 10. Log a failed restart attempt.
- [x] 11. Timer does not run outside a Plasma session (covered by 1).

## Left to the owner

- [x] 12. (accepted as is) Commit e-mail `maksim.ignatov.kz@gmail.com` becomes public; switch to
      the GitHub noreply address if that is not wanted (old commits keep it
      unless history is rewritten).
- [x] 13. `PKGBUILD` in `packaging/arch/` (v0.4.0, builds with `makepkg`).
- [ ] 15. Publish to AUR (needs an AUR account + SSH key; registration was
      paused on 2026-12-19, watch aur-general / Arch news): push
      `packaging/arch/{PKGBUILD,.SRCINFO,plasmashell-watchdog.install}` to
      `ssh://aur@aur.archlinux.org/plasmashell-watchdog.git`.
- [ ] 16. GitHub repo description and topics (`kde`, `plasma`, `systemd`,
      `watchdog`) — set in the repo settings.
- [x] 14. Run `shellcheck` (clean, via `uvx --from shellcheck-py shellcheck`).
