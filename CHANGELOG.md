# Changelog

## 0.3.0 · 2026-12-19

- Auto-clean old user-owned Spotlight junk files, on by default (runs on startup and every 15 minutes; toggleable via "Auto-clean old Spotlight junk" in the menu):
  - Keeps the newest `SbertQuantizedEmbeddingModel_*.mlmodelc` in `$TMPDIR/com.apple.siriactionsd` and removes older duplicate copies past 10 min.
  - Removes stale Spotlight worker temp files in `$TMPDIR` older than 1 h.
  - Removes old Spotlight, CoreSpotlight, Parsec, and Help caches plus `CoreSpotlight/IndexDropReports` and `index.spotlightV3/Cache` entries older than 7 days (never touches live CoreSpotlight databases or symlinks).
- CoreSpotlight metadata size tracking in the menu and `--report`, with `CoreSpotlight bloat` findings (watch at 8 GB, bad at 15 GB).
- New menu actions: "Clean Spotlight junk now" and confirmed "Rebuild Spotlight index (admin)..." (`mdutil -i off`, `mdutil -X`, `killall mds_stores mds`, `mdutil -i on` on `/` and `/System/Volumes/Data`).
- New CLI mode: `--clean-junk` for one-shot user Spotlight junk cleanup (friendly for Muse and remote AI automation).
- 23 unit tests (5 new sandboxed junk-cleanup, symlink-safety, and bloat-threshold tests).

## 0.2.1 · 2026-12-11

- Menu bar broom is now white (owner's request). It has a thin dark edge so it stays visible on light bars. It is no longer a template image, so macOS does not recolour it. Turns red when there are bad findings.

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
