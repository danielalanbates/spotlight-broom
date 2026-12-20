# Roadmap and pathways

This records the options considered, so a future session does not have to rediscover them.

## Done in 0.1.0

- Process-table rules (zombie, stuck state, stalled, runaway, overdue, memory, daemon missing).
- Unified-log failure counting, with PIDs linked to the process table.
- Menu bar UI, a plain-text report for copy and paste, cleanup of user-owned workers, admin restart of daemons.
- One-instance guard, archive-on-install, ad-hoc signing.

## Options considered

| Option | Status | Notes |
|---|---|---|
| `log stream` (continuous) instead of polling `log show` | Not done | Lower latency, but it holds a process open. Polling every 5 min was chosen for simplicity. Revisit if polling misses short bursts. |
| `mdutil -a -s` index health | Not done | Some volumes show "disabled" on purpose. Parse only "unavailable" or errors, and check that it is not a deliberate disable. |
| Confirmed `mdutil -X` / reindex action | Done in 0.3.0 | "Rebuild Spotlight index (admin)..." asks for confirmation, then runs `mdutil -i off`, `mdutil -X`, `killall mds_stores mds`, and `mdutil -i on` on `/` and `/System/Volumes/Data`. |
| Auto-cleanup of old Spotlight junk files | Done in 0.3.0 | Owner's explicit request (2026-12-19). Strict allowlist for user-owned Spotlight/Siri temp and cache junk (`JunkCleaner.swift`), on by default, switchable, plus `--clean-junk` CLI mode. |
| Endpoint Security framework for exact process-failure events | Rejected for now | Needs a special entitlement and a Developer ID. The author no longer has an Apple Developer membership, so this is not available. |
| User notifications when a new bad finding appears | Not done | `UNUserNotificationCenter` is unreliable for unsigned or ad-hoc apps. Options: a signed build, or an in-app badge only. |
| Auto-cleanup of abandoned workers | Done in 0.2.0 | Owner's explicit request (2026-12-10). Limited to abandoned user-owned workers, on by default, switchable. Daemons never auto-killed. |
| Auto-cleanup of other stuck workers (stalled, runaway) | Rejected for now | Needs the owner's explicit request. Only abandoned workers are auto-killed. |
| Launch at login by default | Rejected | Off by default. The user can enable it. |
| Survey the existing GitHub ecosystem | Done 2026-12-10 | No open-license app found that watches stuck Spotlight workers. Nearest: `rohiitgit/nohog` (MIT, Spotlight exclusions for dev folders, 2 stars), not the same job. |

## Suggested next pathway

1. Collect real findings for a week, then tune thresholds (see docs/DETECTION.md).
2. Add the `mdutil` unavailable check.
3. Decide on the notification approach.
