// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import Darwin
import Foundation

/// One scan pass, plus the one-shot CLI modes used by `SpotlightBroom --report` and `--clean-junk`.
public enum Scan {
    /// Optional log scan, optional junk scan, then a process snapshot. Returns the resulting state.
    @discardableResult
    public static func pass(_ monitor: BroomMonitor, withLog: Bool, withJunk: Bool = false) -> ScanSnapshot {
        if withLog, let summary = LogScanner.scan() {
            monitor.setLog(summary, at: Date())
        }
        if withJunk {
            monitor.setJunkScan(JunkCleaner.scan())
        }
        if let records = ProcessSampler.snapshot() {
            monitor.ingest(records, at: Date())
        }
        return monitor.snapshot()
    }

    /// Two passes `wait` seconds apart, so CPU progress can be measured, then a text report.
    public static func oneShotReport(version: String, wait: TimeInterval = 31) -> String {
        let monitor = BroomMonitor()
        pass(monitor, withLog: true, withJunk: true)
        Thread.sleep(forTimeInterval: wait)
        let snapshot = pass(monitor, withLog: false, withJunk: false)
        return Report.text(snapshot: snapshot, version: version)
    }

    /// Scans and deletes eligible user-owned Spotlight junk files, returning a plain-text summary.
    public static func oneShotCleanJunk(version: String) -> String {
        let (scanned, cleaned) = JunkCleaner.sweep()
        var lines = ["Spotlight Broom \(version) junk cleanup"]
        lines.append("CoreSpotlight data: \(Fmt.bytes(scanned.coreSpotlightBytes))")
        lines.append("Found: \(scanned.count) old item\(scanned.count == 1 ? "" : "s") (\(Fmt.bytes(scanned.totalBytes)))")
        lines.append("Result: \(cleaned.summaryLine)")
        for category in JunkCategory.allCases {
            let t = scanned.totals(for: category)
            if t.count > 0 {
                lines.append("- \(category.rawValue): \(t.count) (\(Fmt.bytes(t.bytes)))")
            }
        }
        for err in cleaned.errors {
            lines.append("- note: \(err)")
        }
        return lines.joined(separator: "\n")
    }
}

public enum Report {
    public static func text(snapshot s: ScanSnapshot, version: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines = ["Spotlight Broom \(version) report, \(formatter.string(from: s.date))"]
        let bad = s.diagnoses.filter { $0.severity == .bad }.count
        let watch = s.diagnoses.count - bad
        lines.append("Spotlight processes: \(s.records.count) · bad: \(bad) · watch: \(watch)")
        if let log = s.logSummary {
            lines.append("Log (last 5 min): \(log.failureLines) failure lines; PIDs named: \(log.failingPIDs.sorted())")
        } else {
            lines.append("Log: not scanned yet")
        }
        if let junk = s.junkScan {
            let noun = junk.count == 1 ? "item" : "items"
            lines.append("CoreSpotlight data: \(Fmt.bytes(junk.coreSpotlightBytes)) · old Spotlight junk: \(junk.count) \(noun) (\(Fmt.bytes(junk.totalBytes)))")
        }
        if s.diagnoses.isEmpty {
            lines.append("No problems found.")
        }
        for d in s.diagnoses {
            let pid = d.pid.map { " pid \($0)" } ?? ""
            lines.append("- \(d.severity == .bad ? "BAD" : "WATCH") \(d.name)\(pid): \(d.kind.rawValue). \(d.detail)")
        }
        lines.append("Processes:")
        for r in s.records.sorted(by: { $0.pid < $1.pid }) {
            lines.append("- pid \(r.pid) \(r.name) uid \(r.uid) state \(r.state) cpu \(Fmt.age(r.cpuSeconds)) age \(Fmt.age(r.elapsed)) rss \(r.rssKB / 1024) MB")
        }
        return lines.joined(separator: "\n")
    }
}

public enum Cleanup {
    /// The user ID this process runs as.
    public static var currentUID: UInt32 { UInt32(getuid()) }

    /// Stops the given processes. Only processes owned by the current user, with a Spotlight name, that are
    /// not zombies are touched. Sends SIGTERM, waits `grace` seconds, then SIGKILL to anything still alive.
    public static func terminate(_ targets: [ProcessRecord], grace: TimeInterval = 2) -> [String] {
        var log: [String] = []
        var pending: [ProcessRecord] = []
        for r in targets {
            guard r.uid == currentUID, SpotlightNames.all.contains(r.name), !r.state.contains("Z") else {
                log.append("skipped \(r.name) pid \(r.pid): not a user-owned Spotlight process")
                continue
            }
            if kill(r.pid, SIGTERM) == 0 {
                pending.append(r)
            } else {
                log.append("\(r.name) pid \(r.pid): not signalled (\(String(cString: strerror(errno))))")
            }
        }
        if !pending.isEmpty { Thread.sleep(forTimeInterval: grace) }
        for r in pending {
            if kill(r.pid, 0) == 0 {
                kill(r.pid, SIGKILL)
                log.append("\(r.name) pid \(r.pid): still running after SIGTERM, sent SIGKILL")
            } else {
                log.append("\(r.name) pid \(r.pid): exited")
            }
        }
        return log
    }

    /// Restarts the root-owned Spotlight daemons. launchd relaunches them (KeepAlive). Asks for an admin password.
    public static func restartSystemDaemons() -> (ok: Bool, message: String) {
        let script = "do shell script \"/usr/bin/killall mds_stores mds; /usr/bin/true\" with administrator privileges"
        let result = Shell.run("/usr/bin/osascript", ["-e", script], timeout: 300)
        if result.status == 0 {
            return (true, "Spotlight daemons restarted. launchd relaunches them.")
        }
        return (false, result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Removes the root-owned `.Spotlight-V100` index store on `/` and `/System/Volumes/Data` via `mdutil -X`,
    /// restarts Spotlight daemons so deleted files are released immediately, and re-enables indexing.
    public static func rebuildSystemIndex() -> (ok: Bool, message: String) {
        let beforeFree = availableDiskBytes()
        let cmd = "/usr/bin/mdutil -i off /; "
            + "/usr/bin/mdutil -i off /System/Volumes/Data; "
            + "/usr/bin/mdutil -X /; "
            + "/usr/bin/mdutil -X /System/Volumes/Data; "
            + "/usr/bin/killall mds mds_stores 2>/dev/null || /usr/bin/true; "
            + "/bin/sleep 2; "
            + "/usr/bin/mdutil -i on /; "
            + "/usr/bin/mdutil -i on /System/Volumes/Data; "
            + "/usr/bin/true"
        let script = "do shell script \"\(cmd)\" with administrator privileges"
        let result = Shell.run("/usr/bin/osascript", ["-e", script], timeout: 300)
        if result.status == 0 {
            let afterFree = availableDiskBytes()
            if let before = beforeFree, let after = afterFree {
                if after > before {
                    let freed = after - before
                    return (true, "Reclaimed \(Fmt.bytes(freed)) (free: \(Fmt.bytes(after))). Spotlight is rebuilding a fresh index.")
                }
                return (true, "Spotlight index cleared and daemons restarted (free: \(Fmt.bytes(after))). Rebuilding fresh index.")
            }
            return (true, "Spotlight index cleared and daemons restarted. macOS will rebuild a fresh index in the background.")
        }
        return (false, result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func availableDiskBytes() -> UInt64? {
        let url = URL(fileURLWithPath: "/System/Volumes/Data")
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
              let avail = values.volumeAvailableCapacity, avail >= 0 else { return nil }
        return UInt64(avail)
    }
}
