# AGENTS.md: handoff for Spotlight Broom

Read this before changing anything. It is written for a future AI session, or for Muse working remotely from GitHub.

## What this is

A macOS menu bar app (Swift 5.10, SwiftPM, AppKit, no dependencies). It samples Spotlight processes with `ps` every 60 s, reads the unified log for Spotlight failures every 5 min, and applies rules to find processes that have failed but are still running. See README.md for the user view and docs/DETECTION.md for the rules.

Version 0.1.0 is the first release. The tests pass and a live `--report` run was checked on the author's Mac on 2026-12-10. Menu bar rendering was checked in a screenshot. Cleanup and admin restart are only partly verified; see "Not verified".

## Where things live

| Thing | Location |
|---|---|
| Source of truth | Google Drive `My Drive/Code/spotlight-broom` (the author's personal Drive) |
| Git remote | `github.com/danielalanbates/spotlight-broom` (public) |
| Build copy | `~/Downloads/spotlight-broom-build`, throwaway. Recreated by the build script. |
| Installed app | `/Applications/Spotlight Broom.app` |
| Archived builds | `~/Downloads/spotlight-broom-archive/`, one folder for all old builds |
| Release zip | `~/Downloads/spotlight-broom-build/dist/SpotlightBroom-<version>.zip`, also attached to the GitHub release |

The Downloads folder gets cleaned out occasionally. Never keep the only copy of anything there. Source lives in Drive and on GitHub.

## Rules for working on this repo

1. Edit the source in Drive. Do not build inside Drive: `scripts/build-app.sh` copies to Downloads first.
2. Run `scripts/build-app.sh --no-install` to test and compile. Install only when you are asked to.
3. One instance only. Before launching the app, `pgrep -x SpotlightBroom`. Stop any extra copy. Do not leave two running.
4. Old builds go to the archive folder. The build script does this on install. Keep exactly one installed copy.
5. Do not auto-open the app in a loop, and do not add a LaunchAgent that starts it by default. "Launch at login" stays off unless the user turns it on.
6. Cleanup stays user-initiated. Never add auto-kill. Never touch processes owned by other users, and never kill `mds`, `mds_stores` or `corespotlightd` from the normal cleanup path. The `BroomCore` code enforces this.
7. Do not close other apps to get a result. Do not minimize the terminal.
8. Commit with the trailer `Co-Authored-By: Claude Haiku 5.5 <noreply@anthropic.com>`. Use `gh` for GitHub. Public releases come from merged, tested work only.
9. Keep personal data out of git. Paths come from `$HOME` and `Bundle`, not hard-coded user names. Put personal config under `local/`, which is gitignored.
10. Every source file carries the copyright header. The license is PolyForm NC 1.0.0 plus the BatesAI commercial addendum. The contact line is help@batesai.org and https://batesai.org.
11. Document the decisions you make here, so the next session can continue.

## Layout

```
Package.swift                       SwiftPM: BroomCore (library), SpotlightBroom (app), BroomCoreTests
Sources/BroomCore/
  ProcessParser.swift               ps parsing, duration parsing, SpotlightNames, ProcessSampler
  Shell.swift                       Process runner with a timeout
  LogScanner.swift                  unified log scan and failure parsing (pids named in failures)
  Monitor.swift                     BroomMonitor: per-PID tracks and the rules, Fmt
  Scan.swift                        Scan.pass (one pass), Report (text), Cleanup (kill and admin restart)
Sources/SpotlightBroom/
  main.swift                        CLI flags (--report, --render-icon), single-instance guard, app start
  AppDelegate.swift                 status item, menu, timer, actions. Scans run on one serial queue.
  BroomIcon.swift                   the broom drawn as a template image
Tests/BroomCoreTests/               15 XCTest cases: parsing, rules, log parsing, cleanup safety
scripts/build-app.sh                copy, test, build, sign (ad hoc), zip, archive, install
scripts/Info.plist.template         LSUIElement=true, version substituted at build time
docs/DETECTION.md                   rules, thresholds, rationale, how to tune
docs/ROADMAP.md                     options considered and the next pathways
```

## Commands

```
scripts/build-app.sh --no-install                   # tests + build in ~/Downloads
"$HOME/Downloads/spotlight-broom-build/dist/Spotlight Broom.app/Contents/MacOS/SpotlightBroom" --report
"$HOME/Downloads/spotlight-broom-build/dist/Spotlight Broom.app/Contents/MacOS/SpotlightBroom" --render-icon /path/out.png
```

## Facts found while building this (2026-12-10, macOS 27.2.1)

- `mds` has `KeepAlive` set in `/System/Library/LaunchDaemons/com.apple.metadata.mds.plist`, so killing it is recoverable.
- There are two `mds_stores` processes (PIDs 554 and 3020). Several are normal, one per store, so the app does not flag a count.
- On the author's Mac, `mdbulkimport` PID 988 had been running since about 2026-12-04 (6 d 11 h) with 3 min of CPU time. The app flags it as stalled. It was NOT killed. The owner decides.
- The unified log showed about 286 Spotlight failure-type lines in 30 minutes earlier in the day. One 5-minute window later had 7. The default threshold of 100 per 5 min is a guess and needs tuning on more data.
- `mdutil -a -s` lists `/Volumes/EXTERNAL` and `DeviceFS` as "Indexing and searching disabled", which is probably deliberate. The app does not use mdutil output yet.

## Not verified (say so in any report)

- Menu cleanup on a real stuck worker. `Cleanup.terminate` is tested only on a spawned `/bin/sleep`.
- Admin restart. It needs the user's password, so it has not been run. It is the least-tested path.
- Launch at login via `SMAppService`. Not toggled.
- Behavior over days of running. The tests use synthetic samples.

## Next steps (in order)

1. Run the app for a day and record real false positives in docs/DETECTION.md.
2. Tune `logFailureLines` from observed data.
3. Decide whether "clean up" should also offer `mdutil -E` as a separate, confirmed action.
4. Consider a notification when a new bad finding first appears. This needs a signed app for reliable delivery; see docs/ROADMAP.md.

## Contact

Daniel Bates, BatesAI · help@batesai.org · https://batesai.org
