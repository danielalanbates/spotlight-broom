// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import Foundation

public enum Severity: Int, Comparable {
    case watch = 1
    case bad = 2

    public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum DiagnosisKind: String {
    case zombie = "zombie"
    case stuckState = "stuck state"
    case stalled = "stalled"
    /// Old and idle for long enough to be dead weight. Auto-clean targets this kind only.
    case abandoned = "abandoned"
    case runaway = "runaway CPU"
    case overdue = "overdue"
    case memoryHigh = "high memory"
    case daemonMissing = "daemon missing"
    case logFailures = "log failures"
    case failedButRunning = "failed but running"
    case coreSpotlightBloat = "CoreSpotlight bloat"
}

public struct Diagnosis: Equatable {
    public let kind: DiagnosisKind
    public let severity: Severity
    public let pid: Int32?
    public let uid: UInt32?
    public let name: String
    public let detail: String
}

/// The state of one scan, copied out of the monitor so the UI can read it safely.
public struct ScanSnapshot {
    public let date: Date
    public let records: [ProcessRecord]
    public let diagnoses: [Diagnosis]
    public let logSummary: LogSummary?
    public let logDate: Date?
    public let junkScan: JunkScanResult?

    public init(date: Date, records: [ProcessRecord], diagnoses: [Diagnosis],
                logSummary: LogSummary?, logDate: Date?, junkScan: JunkScanResult? = nil) {
        self.date = date
        self.records = records
        self.diagnoses = diagnoses
        self.logSummary = logSummary
        self.logDate = logDate
        self.junkScan = junkScan
    }

    /// Auto-clean targets: abandoned workers owned by the current user. Never daemons, zombies or other users.
    public func abandonedWorkers() -> [ProcessRecord] {
        var seen = Set<Int32>()
        var targets: [ProcessRecord] = []
        for d in diagnoses where d.kind == .abandoned && d.uid == Cleanup.currentUID {
            guard let pid = d.pid, SpotlightNames.isWorker(d.name), !seen.contains(pid),
                  let record = records.first(where: { $0.pid == pid && $0.state.contains("Z") == false }) else { continue }
            seen.insert(pid)
            targets.append(record)
        }
        return targets
    }
}

/// Turns successive `ps` snapshots into diagnoses. Not thread-safe: use one serial queue.
public final class BroomMonitor {
    public struct Thresholds {
        /// Workers older than this are "overdue" (watch). They normally exit in seconds.
        public var transientMaxAge: Double = 15 * 60
        /// A worker past `transientMaxAge` with no CPU progress for this long is "stalled" (bad).
        public var stallObservation: Double = 30
        /// CPU seconds between two samples that count as progress.
        public var progressEpsilon: Double = 0.05
        /// Consecutive samples in U (uninterruptible), D or T (stopped) before flagging.
        public var stuckStateSamples = 2
        /// Instantaneous CPU percent treated as runaway.
        public var runawayPercent: Double = 90
        /// Consecutive runaway samples before flagging.
        public var runawaySamples = 3
        /// Resident size (KB) at which a Spotlight process gets a memory watch.
        public var memoryHighKB = 2 * 1024 * 1024
        /// Failure lines in the log window before the whole system is flagged.
        public var logFailureLines = 100
        /// Auto-clean: a transient worker alive at least this long...
        public var autoCleanAge: Double = 60 * 60
        /// ...and with no CPU progress for at least this long is abandoned (dead weight).
        public var autoCleanQuiet: Double = 10 * 60
        /// Log scan window in seconds.
        public var logWindow: Double = 5 * 60

        public init() {}
    }

    private struct Track {
        var lastSeen: Date
        var lastCPU: Double
        var lastElapsed: Double
        var lastProgress: Date
        var runawayStreak: Int
        var stuckStreak: Int
    }

    public let thresholds: Thresholds
    private var tracks: [String: Track] = [:]
    private var logSummary: LogSummary?
    private var logDate: Date?
    private var junkScan: JunkScanResult?
    private var junkPolicy = JunkCleaner.Policy()
    private var records: [ProcessRecord] = []
    private var diagnoses: [Diagnosis] = []
    private var sampledAt: Date?

    public init(thresholds: Thresholds = Thresholds()) {
        self.thresholds = thresholds
    }

    /// Stores a log scan. It stays in effect until the window expires.
    public func setLog(_ summary: LogSummary?, at date: Date) {
        guard let summary else { return }
        logSummary = summary
        logDate = date
    }

    /// Stores the latest Spotlight junk / CoreSpotlight size scan.
    public func setJunkScan(_ scan: JunkScanResult?, policy: JunkCleaner.Policy = JunkCleaner.Policy()) {
        junkScan = scan
        junkPolicy = policy
    }

    /// Feeds one process snapshot and returns the diagnoses for it.
    @discardableResult
    public func ingest(_ current: [ProcessRecord], at date: Date) -> [Diagnosis] {
        var seen = Set<String>()
        var found: [Diagnosis] = []
        for r in current {
            let key = "\(r.pid):\(r.name)"
            seen.insert(key)
            var t: Track
            if let old = tracks[key], r.cpuSeconds + 0.01 >= old.lastCPU, r.elapsed + 1 >= old.lastElapsed {
                t = old
            } else {
                // New process, or a reused PID (CPU or age went backwards): start fresh.
                t = Track(lastSeen: date, lastCPU: r.cpuSeconds, lastElapsed: r.elapsed,
                          lastProgress: date, runawayStreak: 0, stuckStreak: 0)
            }
            let dt = date.timeIntervalSince(t.lastSeen)
            let dCPU = max(0, r.cpuSeconds - t.lastCPU)
            if dCPU > thresholds.progressEpsilon { t.lastProgress = date }
            let percent = dt > 0 ? dCPU / dt * 100 : 0
            t.runawayStreak = percent >= thresholds.runawayPercent ? t.runawayStreak + 1 : 0
            let stuck = r.state.contains(where: { "UDT".contains($0) })
            t.stuckStreak = stuck ? t.stuckStreak + 1 : 0
            t.lastSeen = date
            t.lastCPU = r.cpuSeconds
            t.lastElapsed = r.elapsed
            tracks[key] = t
            found += evaluate(r, t, at: date)
        }
        tracks = tracks.filter { seen.contains($0.key) }

        if !current.isEmpty && !current.contains(where: { $0.name == "mds" }) {
            found.append(Diagnosis(kind: .daemonMissing, severity: .bad, pid: nil, uid: nil, name: "mds",
                                   detail: "No mds process is running. launchd should restart it (KeepAlive is set)."))
        }
        if let log = recentLog(at: date), log.failureLines >= thresholds.logFailureLines {
            found.append(Diagnosis(kind: .logFailures, severity: .bad, pid: nil, uid: nil, name: "spotlight",
                                   detail: "\(log.failureLines) failure-type log lines from Spotlight in the last \(Int(thresholds.logWindow / 60)) min."))
        }
        if let junk = junkScan {
            if junk.coreSpotlightBytes >= junkPolicy.coreSpotlightBadBytes {
                found.append(Diagnosis(kind: .coreSpotlightBloat, severity: .bad, pid: nil, uid: nil, name: "CoreSpotlight",
                                       detail: "User CoreSpotlight metadata is \(Fmt.bytes(junk.coreSpotlightBytes)). Consider rebuilding the Spotlight index."))
            } else if junk.coreSpotlightBytes >= junkPolicy.coreSpotlightWatchBytes {
                found.append(Diagnosis(kind: .coreSpotlightBloat, severity: .watch, pid: nil, uid: nil, name: "CoreSpotlight",
                                       detail: "User CoreSpotlight metadata is \(Fmt.bytes(junk.coreSpotlightBytes))."))
            }
        }
        found.sort { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            return (lhs.pid ?? 0) < (rhs.pid ?? 0)
        }
        records = current
        diagnoses = found
        sampledAt = date
        return found
    }

    public func snapshot() -> ScanSnapshot {
        ScanSnapshot(date: sampledAt ?? Date(), records: records, diagnoses: diagnoses,
                     logSummary: logSummary, logDate: logDate, junkScan: junkScan)
    }

    private func recentLog(at date: Date) -> LogSummary? {
        guard let summary = logSummary, let d = logDate,
              date.timeIntervalSince(d) <= thresholds.logWindow + 60 else { return nil }
        return summary
    }

    private func evaluate(_ r: ProcessRecord, _ t: Track, at date: Date) -> [Diagnosis] {
        var out: [Diagnosis] = []
        func add(_ kind: DiagnosisKind, _ severity: Severity, _ detail: String) {
            out.append(Diagnosis(kind: kind, severity: severity, pid: r.pid, uid: r.uid, name: r.name, detail: detail))
        }
        if r.state.contains("Z") {
            add(.zombie, .bad, "Defunct (zombie). Parent pid \(r.ppid) has not reaped it; only the parent can clear it.")
        } else if t.stuckStreak >= thresholds.stuckStateSamples {
            add(.stuckState, .bad, "State \(r.state) for \(t.stuckStreak) checks (uninterruptible or stopped).")
        }
        if t.runawayStreak >= thresholds.runawaySamples {
            add(.runaway, .bad, "At or above \(Int(thresholds.runawayPercent))% CPU for \(t.runawayStreak) checks.")
        }
        if r.rssKB >= thresholds.memoryHighKB {
            add(.memoryHigh, .watch, "Resident memory \(r.rssKB / 1024) MB.")
        }
        if SpotlightNames.isWorker(r.name), r.elapsed >= thresholds.transientMaxAge {
            let quiet = date.timeIntervalSince(t.lastProgress)
            if r.elapsed >= thresholds.autoCleanAge, quiet >= thresholds.autoCleanQuiet {
                add(.abandoned, .bad, "Alive \(Fmt.age(r.elapsed)) with no CPU progress for \(Fmt.age(quiet)). Dead weight.")
            } else if quiet >= thresholds.stallObservation {
                add(.stalled, .bad, "Running \(Fmt.age(r.elapsed)) with no CPU progress for \(Fmt.age(quiet)). Workers normally exit in seconds.")
            } else {
                add(.overdue, .watch, "Running \(Fmt.age(r.elapsed)). Workers normally exit in seconds.")
            }
        }
        if SpotlightNames.isWorker(r.name), let log = recentLog(at: date), log.failingPIDs.contains(r.pid) {
            add(.failedButRunning, .bad, "Logged a Spotlight failure in the last \(Int(thresholds.logWindow / 60)) min and is still running.")
        }
        return out
    }
}

public enum Fmt {
    /// Human-readable duration: "45 s", "37 min", "2 h 5 min", "6 d 11 h".
    public static func age(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86_400 { return "\(s / 3600) h \((s % 3600) / 60) min" }
        return "\(s / 86_400) d \((s % 86_400) / 3600) h"
    }

    /// Human-readable decimal byte size matching macOS Storage / Finder ("0 B", "420 KB", "56.4 MB", "3.9 GB").
    public static func bytes(_ count: UInt64) -> String {
        if count < 1_000 { return "\(count) B" }
        let kb = Double(count) / 1_000
        if kb < 1_000 { return String(format: "%.0f KB", kb) }
        let mb = kb / 1_000
        if mb < 1_000 { return String(format: mb >= 100 ? "%.0f MB" : "%.1f MB", mb) }
        let gb = mb / 1_000
        return String(format: gb >= 100 ? "%.0f GB" : "%.1f GB", gb)
    }
}
