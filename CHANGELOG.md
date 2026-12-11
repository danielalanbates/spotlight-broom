# Changelog

## 0.2.0 · 2026-12-10

- Auto-clean of abandoned workers, on by default. Targets only your own transient workers alive 1 h or more with no CPU progress for 10 min. Toggle in the menu. Last action shows in the menu.
- New finding kind: `abandoned` (bad).
- Status item sets a stable autosave name and `isVisible = true`. This did not change the MenuBarAgent state (see AGENTS.md).
- 18 tests.

## 0.1.0 · 2026-12-10

First release.

- Menu bar broom icon, with a count of bad and watch findings. Tinted red when something is bad.
- Process checks every 60 s: stalled workers, zombies, stuck U/D/T states, runaway CPU, overdue workers, high memory, missing `mds`.
- Unified-log scan every 5 min: failure-line count, and failed PIDs that are still running.
- Menu: clean up stuck user-owned workers, restart Spotlight daemons (admin), rescan, copy report, launch at login (off by default), quit.
- `--report` and `--render-icon` command-line modes.
- 15 unit tests. Build script with test, release build, ad-hoc signing, zip, archive, install.
- Licensed PolyForm Noncommercial 1.0.0 plus the BatesAI Commercial Use Addendum.
