# Detection rules

Every rule is in `Sources/BroomCore/Monitor.swift`. Every threshold is a field of `BroomMonitor.Thresholds`. The defaults are below, with the reason for each.

## Inputs

1. **Process snapshot** (every 60 s): `ps -axww -o pid=,ppid=,uid=,etime=,time=,stat=,rss=,args=`, filtered to the Spotlight names. Names come from `SpotlightNames` in `ProcessParser.swift`.
   - Daemons: `mds`, `mds_stores`, `corespotlightd`. Several `mds_stores` can be normal.
   - Workers: `mdworker`, `mdworker_shared`, `mdbulkimport`, `mdflagwriter`. These should exit after their job.
2. **Unified log** (every 5 min, last 5 min): `log show --last 5m` for processes `mds*`, `mdworker*`, `mdbulkimport`, `mdflagwriter`. A line counts as a failure when it contains "fail" or "error". Any `pid N` named in those lines is kept.

Each process is tracked by `pid:name`. A track restarts if CPU time or elapsed time goes backwards, which means the PID was reused.

## Rules

| Kind | Severity | Condition | Default | Why |
|---|---|---|---|---|
| zombie | bad | state contains `Z` | immediate | The process is dead but not reaped. Only its parent can clear it, so the app reports it and does not kill it. |
| stuck state | bad | state contains `U`, `D` or `T` on consecutive samples | 2 samples | Uninterruptible wait, or stopped. A single sample can be a brief I/O wait. |
| runaway CPU | bad | instantaneous CPU ≥ 90% on consecutive samples | 3 samples | Instantaneous CPU is computed from the change in cumulative CPU time over the sample interval. ps's `%cpu` is a lifetime average, so it is not used. |
| high memory | watch | RSS ≥ 2 GB | 2,097,152 KB | Early warning only. |
| overdue | watch | worker elapsed ≥ 15 min and it is still making CPU progress | 15 min | Normal workers exit in seconds. A long import can legitimately take longer. |
| stalled | bad | worker elapsed ≥ 15 min and no CPU progress for ≥ 30 s | 30 s | "Old and idle" is the signature of a stuck worker. The 30 s window comes from the priming pass at startup. |
| abandoned | bad | worker elapsed ≥ 1 h and no CPU progress for ≥ 10 min | 1 h, 10 min | Dead weight. This is the only kind auto-clean acts on. Stalled workers below the thresholds still need a click. |
| failed but running | bad | worker PID named in a failure log line from the last 5 min, and still running | — | Connects the log to the process table, which is the literal "failed and kept running" case. |
| log failures | bad | ≥ 100 failure lines in the last 5 min | 100 | A system-wide signal. This value is a guess, since the baseline varies. |
| daemon missing | bad | a non-empty process list with no `mds` | — | `mds` should always be there. |
| CoreSpotlight bloat | watch / bad | `~/Library/Metadata/CoreSpotlight` ≥ 8 GB (watch) or ≥ 15 GB (bad) | 8 GB / 15 GB | Surfaces runaway user Spotlight metadata growth before disk exhaustion. |

## Auto-clean old Spotlight junk (0.3.0)

- On by default. Switch: menu item "Auto-clean old Spotlight junk". Stored in user defaults under `autoCleanJunk`.
- Runs on startup and every 15 minutes on `scanQueue`. Also available via "Clean Spotlight junk now" and CLI `--clean-junk`.
- Strict allowlist in `Sources/BroomCore/JunkCleaner.swift` (no symlinks followed, no arbitrary paths deleted):
  - Duplicate `$TMPDIR/com.apple.siriactionsd/SbertQuantizedEmbeddingModel_*.mlmodelc` folders: keeps newest 1 copy (`siriModelKeepNewest = 1`), removes older copies past 10 min (`siriModelMinAge = 600 s`).
  - Orphaned Spotlight temp files in `$TMPDIR/com.apple.Spotlight`, `$TMPDIR/com.apple.corespotlightd`, and prefix-matched `mds*`/`mdworker*`/`mdbulkimport*`/`mdflagwriter*` entries older than 1 h (`tempMinAge = 3600 s`).
  - Old Spotlight/CoreSpotlight/Parsec/Help caches (`~/Library/Caches/com.apple.{Spotlight,corespotlightd,parsecd,helpd,spotlightknowledge}` and `$CACHEDIR/com.apple.{Spotlight,corespotlightd}`) older than 7 d (`cacheMinAge = 7 d`).
  - Transient `~/Library/Metadata/CoreSpotlight/*/index.spotlightV3/Cache/*` and `IndexDropReports/*` entries older than 7 d. Live `index.spotlightV3` databases are never deleted.
- Clearing root-owned `/System/Volumes/Data/.Spotlight-V100` requires admin privileges and stays an explicit confirmed menu action ("Rebuild Spotlight index (admin)...").

## Auto-clean (0.2.0)

- On by default. Switch: menu item "Auto-clean abandoned workers". Stored in user defaults under `autoCleanAbandoned`.
- Each scan pass: abandoned workers owned by you are sent SIGTERM, then SIGKILL after 2 s if still alive. The pass then repeats. The menu shows the last action under "Last auto-clean".
- Never targets: daemons (`mds`, `mds_stores`, `corespotlightd`), zombies, other users' processes, or any process whose name is not a transient worker.
- A worker first seen already old needs 10 min of observation before it is abandoned. The app cannot see before launch.
- launchd respawns workers on demand. A worker that gets stuck again will be abandoned again 1 h + 10 min later, so the loop is slow by design.

## Priming

The first verdict needs two samples about 31 s apart. The app does this at launch, and `--report` does it too. Without it, a stalled worker cannot be told apart from one that has just started.

## Known false positives and gaps

- A worker doing I/O with no CPU for 30 s and older than 15 min is called "stalled". For a huge import this could happen. The menu shows the detail so you can decide.
- The log counter counts any line with "fail" or "error" from these processes. Some are harmless (for example, a client exiting).
- The app cannot see processes that Spotlight starts under a name not in `SpotlightNames`. Add it there, and add a test.

## Tuning

1. Run the app for a day. Note every finding you judged wrong.
2. Change the default in `Monitor.swift`, and add a test that captures the case.
3. Run `scripts/build-app.sh --no-install`, then record the change in CHANGELOG.md.
