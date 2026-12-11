// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import Darwin
import Foundation

/// One scan pass, plus the one-shot report used by `SpotlightBroom --report`.
public enum Scan {
    /// Optional log scan, then a process snapshot. Returns the resulting state.
    @discardableResult
    public static func pass(_ monitor: BroomMonitor, withLog: Bool) -> ScanSnapshot {
        if withLog, let summary = LogScanner.scan() {
            monitor.setLog(summary, at: Date())
        }
        if let records = ProcessSampler.snapshot() {
            monitor.ingest(records, at: Date())
        }
        return monitor.snapshot()
    }

    /// Two passes `wait` seconds apart, so CPU progress can be measured, then a text report.
    public static func oneShotReport(version: String, wait: TimeInterval = 31) -> String {
        let monitor = BroomMonitor()
        pass(monitor, withLog: true)
        Thread.sleep(forTimeInterval: wait)
        let snapshot = pass(monitor, withLog: false)
        return Report.text(snapshot: snapshot, version: version)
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
}
