// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import Foundation

/// One Spotlight-related process, as reported by `ps`.
public struct ProcessRecord: Equatable {
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    /// Seconds since the process started (ps `etime`).
    public let elapsed: Double
    /// Cumulative CPU seconds (ps `time`).
    public let cpuSeconds: Double
    /// Raw ps state flags, e.g. "S", "Ss", "SN", "U", "Z".
    public let state: String
    public let rssKB: Int
    /// Executable basename, e.g. "mdworker_shared".
    public let name: String
    /// Full argument string.
    public let command: String

    public init(pid: Int32, ppid: Int32, uid: UInt32, elapsed: Double, cpuSeconds: Double,
                state: String, rssKB: Int, name: String, command: String) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.elapsed = elapsed
        self.cpuSeconds = cpuSeconds
        self.state = state
        self.rssKB = rssKB
        self.name = name
        self.command = command
    }
}

public enum SpotlightNames {
    /// Long-lived daemons. Several mds_stores processes can be normal (one per store).
    public static let daemons: Set<String> = ["mds", "mds_stores", "corespotlightd"]
    /// Short-lived workers. One that outlives its job is the usual "stuck" case.
    public static let workers: Set<String> = ["mdworker", "mdworker_shared", "mdbulkimport", "mdflagwriter"]
    public static var all: Set<String> { daemons.union(workers) }
    public static func isWorker(_ name: String) -> Bool { workers.contains(name) }
}

public enum ProcessParser {
    /// Arguments for `/bin/ps`: pid, ppid, uid, elapsed, cpu time, state, RSS, full args.
    public static let psArguments = ["-axww", "-o", "pid=,ppid=,uid=,etime=,time=,stat=,rss=,args="]

    /// Parses ps output and keeps only Spotlight processes.
    public static func parse(_ text: String) -> [ProcessRecord] {
        text.split(whereSeparator: { $0.isNewline }).compactMap { parseLine(String($0)) }
    }

    public static func parseLine(_ line: String) -> ProcessRecord? {
        let parts = line.split(separator: " ", maxSplits: 7, omittingEmptySubsequences: true)
        guard parts.count == 8,
              let pid = Int32(parts[0]),
              let ppid = Int32(parts[1]),
              let uid = UInt32(parts[2]),
              let elapsed = parseDuration(String(parts[3])),
              let cpu = parseDuration(String(parts[4])),
              let rss = Int(parts[6]) else { return nil }
        let command = String(parts[7]).trimmingCharacters(in: .whitespaces)
        let executable = command.split(separator: " ", maxSplits: 1).first.map(String.init) ?? command
        let name = (executable as NSString).lastPathComponent
        guard SpotlightNames.all.contains(name) else { return nil }
        return ProcessRecord(pid: pid, ppid: ppid, uid: uid, elapsed: elapsed, cpuSeconds: cpu,
                             state: String(parts[5]), rssKB: rss, name: name, command: command)
    }

    /// Parses ps durations: `[[dd-]hh:]mm:ss[.cc]`. Works for both `etime` and `time`.
    public static func parseDuration(_ text: String) -> Double? {
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        var days = 0.0
        if let dash = rest.firstIndex(of: "-") {
            guard let d = Double(rest[rest.startIndex..<dash]) else { return nil }
            days = d
            rest = rest[rest.index(after: dash)...]
        }
        let parts = rest.split(separator: ":", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var total = days * 86_400
        var unit = 1.0
        for part in parts.reversed() {
            guard let value = Double(part) else { return nil }
            total += value * unit
            unit *= 60
        }
        return total
    }
}

public enum ProcessSampler {
    /// Runs `ps` once. Returns nil if ps itself failed.
    public static func snapshot() -> [ProcessRecord]? {
        let result = Shell.run("/bin/ps", ProcessParser.psArguments, timeout: 15)
        guard result.status == 0 else { return nil }
        return ProcessParser.parse(result.stdout)
    }
}
