# Changelog

## 0.1.0 · 2026-12-10

First release.

- Menu bar broom icon, with a count of bad and watch findings. Tinted red when something is bad.
- Process checks every 60 s: stalled workers, zombies, stuck U/D/T states, runaway CPU, overdue workers, high memory, missing `mds`.
- Unified-log scan every 5 min: failure-line count, and failed PIDs that are still running.
- Menu: clean up stuck user-owned workers, restart Spotlight daemons (admin), rescan, copy report, launch at login (off by default), quit.
- `--report` and `--render-icon` command-line modes.
- 15 unit tests. Build script with test, release build, ad-hoc signing, zip, archive, install.
- Licensed PolyForm Noncommercial 1.0.0 plus the BatesAI Commercial Use Addendum.
