# Spotlight Broom

A menu bar broom for macOS that checks Spotlight (`mds`, `mdworker`, `mds_stores` and friends) for processes that have failed but keep running. It shows a count in the menu bar. Clicking it lists each problem, and you choose whether to clean up.

- Menu bar only, no Dock icon, one instance at a time.
- Checks every 60 seconds. Reads the unified log for Spotlight failures every 5 minutes.
- Auto-clean is on by default. It stops only abandoned workers: your own transient workers that have been alive for 1 hour or more with no CPU progress for 10 minutes. Turn it off in the menu. Everything else waits for your click.
- The icon is hidden while a fullscreen app (for example a game) covers the menu bar. macOS does not draw status items then.

## What it flags

| Severity | Finding | Meaning |
|---|---|---|
| bad | stalled | A transient worker (`mdworker`, `mdworker_shared`, `mdbulkimport`, `mdflagwriter`) has run for at least 15 min and made no CPU progress in the last 30 s or more. |
| bad | abandoned | Alive 1 h or more with no CPU progress for 10 min. Dead weight. Auto-clean stops these. |
| bad | zombie | Defunct process. Its parent has not reaped it. |
| bad | stuck state | State `U`, `D` or `T` for two checks in a row. |
| bad | runaway CPU | At least 90% CPU for three checks in a row. |
| bad | failed but running | A worker is named in a Spotlight failure line in the last 5 min and is still running. |
| bad | log failures | 100 or more failure lines from Spotlight in the last 5 min. |
| bad | daemon missing | No `mds` process is running. |
| watch | overdue | A worker has run for 15 min or more but is still making progress. |
| watch | high memory | Resident size of 2 GB or more. |

Details, thresholds and the reasons for each are in [docs/DETECTION.md](docs/DETECTION.md).

## Menu

- **Auto-clean abandoned workers.** On by default. Checked mark means on. Each auto-clean shows as "Last auto-clean" at the top of the menu.
- **Clean up stuck workers.** Sends SIGTERM, then SIGKILL after 2 s, only to bad transient workers owned by you. launchd respawns workers on demand.
- **Restart Spotlight daemons (admin).** Runs `killall mds_stores mds` after an admin password prompt. launchd relaunches both (`mds` has KeepAlive set). This does not rebuild the index.
- **Rescan now**, **Copy report** (plain text, handy to paste into a bug report or an AI session), **Launch at login** (off by default), **Quit**.

## Command line

```
"/Applications/Spotlight Broom.app/Contents/MacOS/SpotlightBroom" --report
```

Prints one report and exits. It takes about 35 seconds, because it needs two samples to tell a stalled worker from a busy one.

## Install

Build from source (see below), or open the release zip. Releases are ad-hoc signed and not notarized. The first open needs right-click → Open, or System Settings → Privacy & Security → Open Anyway.

## Build from source

```
git clone https://github.com/danielalanbates/spotlight-broom
cd spotlight-broom
scripts/build-app.sh            # tests, release build, copy to /Applications, archive the old build
scripts/build-app.sh --no-install
```

The script copies the source to `~/Downloads/spotlight-broom-build` before building, so build output never goes into a cloud-synced folder. Old installs are moved to `~/Downloads/spotlight-broom-archive/`. Requires the Xcode command line tools (Swift 5.10 or later). No third-party dependencies.

## Limits

- The heuristics are heuristics. A worker that is legitimately slow on a huge import can look stalled. The menu shows the detail so you can judge.
- It does not repair the Spotlight index. It stops and restarts processes. A full rebuild (`mdutil -E /`) is a separate, heavier step that this app does not run.
- Process parsing uses `ps`. Output format changes in a future macOS could break it. Tests cover the current format.

## Contributing and continuing

Read [AGENTS.md](AGENTS.md) first. It is the handoff for people and AI agents.

## License

PolyForm Noncommercial 1.0.0 plus the BatesAI Commercial Use Addendum. See [LICENSE](LICENSE). Noncommercial use is free. Commercial use needs a license from BatesAI.

Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
Contact: help@batesai.org · https://batesai.org
