// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import XCTest
@testable import BroomCore

final class BroomCoreTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func rec(pid: Int32 = 100, name: String = "mdbulkimport", elapsed: Double = 60, cpu: Double = 0,
                     state: String = "S", rss: Int = 1000, uid: UInt32 = 501, ppid: Int32 = 1) -> ProcessRecord {
        ProcessRecord(pid: pid, ppid: ppid, uid: uid, elapsed: elapsed, cpuSeconds: cpu, state: state,
                      rssKB: rss, name: name, command: name)
    }

    /// A healthy mds daemon, so daemonMissing does not fire in tests that do not care about it.
    private func mds(elapsed: Double = 86_400) -> ProcessRecord {
        rec(pid: 411, name: "mds", elapsed: elapsed, cpu: 10, state: "Ss", uid: 0)
    }

    // MARK: Parsing

    func testDurations() {
        XCTAssertEqual(ProcessParser.parseDuration("06-11:10:42"), Double(6 * 86_400 + 11 * 3600 + 10 * 60 + 42))
        XCTAssertEqual(try XCTUnwrap(ProcessParser.parseDuration("178:40.46")), 178 * 60 + 40.46, accuracy: 0.001)
        XCTAssertEqual(ProcessParser.parseDuration("05:07"), 307)
        XCTAssertNil(ProcessParser.parseDuration("abc"))
    }

    func testParsesSpotlightLineWithSpacesInArguments() throws {
        let line = "  988     1 501 06-11:10:15   3:07.95 SN   0 /System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/Metadata.framework/Versions/A/Support/mdbulkimport -s mdworker-bundle -c MDSImporterBundleFinder"
        let r = try XCTUnwrap(ProcessParser.parseLine(line))
        XCTAssertEqual(r.pid, 988)
        XCTAssertEqual(r.uid, 501)
        XCTAssertEqual(r.name, "mdbulkimport")
        XCTAssertEqual(r.state, "SN")
        XCTAssertEqual(r.elapsed, Double(6 * 86_400 + 11 * 3600 + 10 * 60 + 15))
        XCTAssertEqual(try XCTUnwrap(Optional(r.cpuSeconds)), 187.95, accuracy: 0.001)
    }

    func testIgnoresNonSpotlightLines() {
        XCTAssertNil(ProcessParser.parseLine("    1     0   0 01:00:00 00:00.01 Ss   100 /sbin/launchd"))
    }

    // MARK: Rules

    func testStalledWorkerIsBad() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 3600, cpu: 2.0)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 3631, cpu: 2.0)], at: t0.addingTimeInterval(31))
        XCTAssertTrue(d.contains { $0.kind == .stalled && $0.severity == .bad && $0.pid == 100 })
    }

    func testOldIdleWorkerIsAbandonedAfterTenMinutes() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 7200, cpu: 2.0)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 7200 + 700, cpu: 2.0)], at: t0.addingTimeInterval(700))
        XCTAssertTrue(d.contains { $0.kind == .abandoned && $0.severity == .bad && $0.pid == 100 })
        XCTAssertFalse(d.contains { $0.kind == .stalled && $0.pid == 100 })
    }

    func testOldIdleWorkerIsOnlyStalledBeforeTenMinutes() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 7200, cpu: 2.0)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 7200 + 300, cpu: 2.0)], at: t0.addingTimeInterval(300))
        XCTAssertTrue(d.contains { $0.kind == .stalled && $0.pid == 100 })
        XCTAssertFalse(d.contains { $0.kind == .abandoned })
    }

    func testAbandonedWorkersSelectsOnlyOwnTransientWorkers() {
        let m = BroomMonitor()
        let me = Cleanup.currentUID
        let daemonOld = rec(pid: 411, name: "mds", elapsed: 7200, cpu: 2.0, uid: me)
        let otherUser = rec(pid: 500, name: "mdworker", elapsed: 7200, cpu: 2.0, uid: me &+ 1)
        let mine = rec(pid: 600, name: "mdworker_shared", elapsed: 7200, cpu: 2.0, uid: me)
        m.ingest([daemonOld, otherUser, mine], at: t0)
        m.ingest([daemonOld, otherUser, mine], at: t0.addingTimeInterval(700))
        let targets = m.snapshot().abandonedWorkers().map { $0.pid }
        XCTAssertEqual(targets, [600])
    }

    func testWorkerThatIsStillUsingCPUIsOnlyOverdue() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 3600, cpu: 2.0)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 3631, cpu: 9.0)], at: t0.addingTimeInterval(31))
        XCTAssertTrue(d.contains { $0.kind == .overdue && $0.severity == .watch })
        XCTAssertFalse(d.contains { $0.kind == .stalled })
    }

    func testYoungWorkerIsNotFlagged() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 60)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 91)], at: t0.addingTimeInterval(31))
        XCTAssertFalse(d.contains { $0.pid == 100 })
    }

    func testZombieIsBad() {
        let m = BroomMonitor()
        let d = m.ingest([mds(), rec(elapsed: 5, state: "Z")], at: t0)
        XCTAssertTrue(d.contains { $0.kind == .zombie && $0.severity == .bad })
    }

    func testStuckStateNeedsTwoSamples() {
        let m = BroomMonitor()
        let first = m.ingest([mds(), rec(elapsed: 5, state: "U")], at: t0)
        XCTAssertFalse(first.contains { $0.kind == .stuckState })
        let second = m.ingest([mds(), rec(elapsed: 65, state: "U")], at: t0.addingTimeInterval(60))
        XCTAssertTrue(second.contains { $0.kind == .stuckState && $0.severity == .bad })
    }

    func testRunawayNeedsThreeSamplesAboveThreshold() {
        let m = BroomMonitor()
        var last: [Diagnosis] = []
        for step in 0...3 {
            last = m.ingest([mds(), rec(pid: 200, name: "mds_stores", elapsed: 100 + Double(step), cpu: Double(step), state: "R", uid: 0)],
                            at: t0.addingTimeInterval(Double(step)))
        }
        XCTAssertTrue(last.contains { $0.kind == .runaway && $0.pid == 200 })
    }

    func testDaemonMissingWhenNoMds() {
        let m = BroomMonitor()
        let d = m.ingest([rec(elapsed: 5)], at: t0)
        XCTAssertTrue(d.contains { $0.kind == .daemonMissing })
    }

    func testFailedButRunningUsesLogPIDs() {
        let m = BroomMonitor()
        m.setLog(LogSummary(failureLines: 3, failingPIDs: [4242], examples: []), at: t0)
        let d = m.ingest([mds(), rec(pid: 4242, name: "mdworker_shared", elapsed: 10)], at: t0)
        XCTAssertTrue(d.contains { $0.kind == .failedButRunning && $0.pid == 4242 && $0.severity == .bad })
    }

    func testLogFailureVolumeFlagsSystem() {
        let m = BroomMonitor(thresholds: { var t = BroomMonitor.Thresholds(); t.logFailureLines = 5; return t }())
        m.setLog(LogSummary(failureLines: 9, failingPIDs: [], examples: []), at: t0)
        let d = m.ingest([mds()], at: t0)
        XCTAssertTrue(d.contains { $0.kind == .logFailures })
    }

    // MARK: Log parsing

    func testLogParserCountsFailuresAndPIDs() {
        let text = """
        2026-12-10 20:30:23.468 Df mds[411:75e6e8] [com.apple.xpc:connection] [0x77] invalidated after a failed init
        2026-12-10 20:30:23.466 Df mds[411:75df5f] failed to do a bootstrap look-up: xpc_error=[3: No such process]
        2026-12-10 20:31:08.433 Df mds[411:75ea0d] client process (pid 28690) either cancelled the connection or exited
        2026-12-10 20:32:52.190 E  mds[411:75eeaa] Error for 501 in resolving <private> from pid 4242
        """
        let s = LogScanner.parse(text)
        XCTAssertEqual(s.failureLines, 3)
        XCTAssertEqual(s.failingPIDs, [4242])
    }

    // MARK: Cleanup safety

    func testCleanupRefusesOtherUsersZombiesAndNonSpotlightNames() {
        let other = rec(pid: 300, name: "mdworker", uid: Cleanup.currentUID &+ 1)
        let zombie = rec(pid: 301, name: "mdworker", state: "Z")
        let notSpotlight = rec(pid: 302, name: "Safari", uid: Cleanup.currentUID)
        let log = Cleanup.terminate([other, zombie, notSpotlight], grace: 0)
        XCTAssertEqual(log.count, 3)
        XCTAssertTrue(log.allSatisfy { $0.hasPrefix("skipped") })
    }

    func testCleanupTerminatesOwnedWorker() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["300"]
        try process.run()
        let target = rec(pid: process.processIdentifier, name: "mdworker", elapsed: 3600, uid: Cleanup.currentUID)
        _ = Cleanup.terminate([target], grace: 0.5)
        process.waitUntilExit()
        XCTAssertFalse(process.isRunning)
    }
}
