// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import Foundation

/// What the unified log says about Spotlight failures in the scan window.
public struct LogSummary: Equatable {
    /// Lines from Spotlight processes that contain "fail" or "error".
    public let failureLines: Int
    /// PIDs named in those failure lines ("pid 4242").
    public let failingPIDs: Set<Int32>
    /// A few example lines, for the report.
    public let examples: [String]

    public init(failureLines: Int, failingPIDs: Set<Int32>, examples: [String]) {
        self.failureLines = failureLines
        self.failingPIDs = failingPIDs
        self.examples = examples
    }
}

public enum LogScanner {
    public static let predicate = #"process BEGINSWITH "mds" OR process == "mdworker_shared" OR process == "mdworker" OR process == "mdbulkimport" OR process == "mdflagwriter""#

    private static let pidPattern = try! NSRegularExpression(pattern: #"\bpid (\d+)"#)

    /// Reads the last `window` of the unified log. Returns nil if `log` failed.
    public static func scan(window: String = "5m", timeout: TimeInterval = 60) -> LogSummary? {
        let result = Shell.run("/usr/bin/log",
                               ["show", "--last", window, "--style", "compact", "--predicate", predicate],
                               timeout: timeout)
        guard result.status == 0 else { return nil }
        return parse(result.stdout)
    }

    public static func parse(_ text: String) -> LogSummary {
        var count = 0
        var pids = Set<Int32>()
        var examples: [String] = []
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let s = String(line)
            let lower = s.lowercased()
            guard lower.contains("fail") || lower.contains("error") else { continue }
            count += 1
            let full = NSRange(s.startIndex..<s.endIndex, in: s)
            for match in pidPattern.matches(in: s, range: full) {
                if let r = Range(match.range(at: 1), in: s), let pid = Int32(s[r]) {
                    pids.insert(pid)
                }
            }
            if examples.count < 5 { examples.append(String(s.prefix(240))) }
        }
        return LogSummary(failureLines: count, failingPIDs: pids, examples: examples)
    }
}
