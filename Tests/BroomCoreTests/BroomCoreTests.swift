// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import Foundation
import Testing
@testable import BroomCore

@Suite("BroomCore")
struct BroomCoreTests {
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

    @Test func durations() throws {
        #expect(ProcessParser.parseDuration("06-11:10:42") == Double(6 * 86_400 + 11 * 3600 + 10 * 60 + 42))
        let parsed = try #require(ProcessParser.parseDuration("178:40.46"))
        #expect(abs(parsed - (178 * 60 + 40.46)) < 0.001)
        #expect(ProcessParser.parseDuration("05:07") == 307)
        #expect(ProcessParser.parseDuration("abc") == nil)
    }

    @Test func parsesSpotlightLineWithSpacesInArguments() throws {
        let line = "  988     1 501 06-11:10:15   3:07.95 SN   0 /System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/Metadata.framework/Versions/A/Support/mdbulkimport -s mdworker-bundle -c MDSImporterBundleFinder"
        let r = try #require(ProcessParser.parseLine(line))
        #expect(r.pid == 988)
        #expect(r.uid == 501)
        #expect(r.name == "mdbulkimport")
        #expect(r.state == "SN")
        #expect(r.elapsed == Double(6 * 86_400 + 11 * 3600 + 10 * 60 + 15))
        #expect(abs(r.cpuSeconds - 187.95) < 0.001)
    }

    @Test func ignoresNonSpotlightLines() {
        #expect(ProcessParser.parseLine("    1     0   0 01:00:00 00:00.01 Ss   100 /sbin/launchd") == nil)
    }

    // MARK: Rules

    @Test func stalledWorkerIsBad() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 3600, cpu: 2.0)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 3631, cpu: 2.0)], at: t0.addingTimeInterval(31))
        #expect(d.contains { $0.kind == .stalled && $0.severity == .bad && $0.pid == 100 })
    }

    @Test func oldIdleWorkerIsAbandonedAfterTenMinutes() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 7200, cpu: 2.0)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 7200 + 700, cpu: 2.0)], at: t0.addingTimeInterval(700))
        #expect(d.contains { $0.kind == .abandoned && $0.severity == .bad && $0.pid == 100 })
        #expect(!d.contains { $0.kind == .stalled && $0.pid == 100 })
    }

    @Test func oldIdleWorkerIsOnlyStalledBeforeTenMinutes() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 7200, cpu: 2.0)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 7200 + 300, cpu: 2.0)], at: t0.addingTimeInterval(300))
        #expect(d.contains { $0.kind == .stalled && $0.pid == 100 })
        #expect(!d.contains { $0.kind == .abandoned })
    }

    @Test func abandonedWorkersSelectsOnlyOwnTransientWorkers() {
        let m = BroomMonitor()
        let me = Cleanup.currentUID
        let daemonOld = rec(pid: 411, name: "mds", elapsed: 7200, cpu: 2.0, uid: me)
        let otherUser = rec(pid: 500, name: "mdworker", elapsed: 7200, cpu: 2.0, uid: me &+ 1)
        let mine = rec(pid: 600, name: "mdworker_shared", elapsed: 7200, cpu: 2.0, uid: me)
        m.ingest([daemonOld, otherUser, mine], at: t0)
        m.ingest([daemonOld, otherUser, mine], at: t0.addingTimeInterval(700))
        let targets = m.snapshot().abandonedWorkers().map { $0.pid }
        #expect(targets == [600])
    }

    @Test func workerThatIsStillUsingCPUIsOnlyOverdue() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 3600, cpu: 2.0)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 3631, cpu: 9.0)], at: t0.addingTimeInterval(31))
        #expect(d.contains { $0.kind == .overdue && $0.severity == .watch })
        #expect(!d.contains { $0.kind == .stalled })
    }

    @Test func youngWorkerIsNotFlagged() {
        let m = BroomMonitor()
        m.ingest([mds(), rec(elapsed: 60)], at: t0)
        let d = m.ingest([mds(), rec(elapsed: 91)], at: t0.addingTimeInterval(31))
        #expect(!d.contains { $0.pid == 100 })
    }

    @Test func zombieIsBad() {
        let m = BroomMonitor()
        let d = m.ingest([mds(), rec(elapsed: 5, state: "Z")], at: t0)
        #expect(d.contains { $0.kind == .zombie && $0.severity == .bad })
    }

    @Test func stuckStateNeedsTwoSamples() {
        let m = BroomMonitor()
        let first = m.ingest([mds(), rec(elapsed: 5, state: "U")], at: t0)
        #expect(!first.contains { $0.kind == .stuckState })
        let second = m.ingest([mds(), rec(elapsed: 65, state: "U")], at: t0.addingTimeInterval(60))
        #expect(second.contains { $0.kind == .stuckState && $0.severity == .bad })
    }

    @Test func runawayNeedsThreeSamplesAboveThreshold() {
        let m = BroomMonitor()
        var last: [Diagnosis] = []
        for step in 0...3 {
            last = m.ingest([mds(), rec(pid: 200, name: "mds_stores", elapsed: 100 + Double(step), cpu: Double(step), state: "R", uid: 0)],
                            at: t0.addingTimeInterval(Double(step)))
        }
        #expect(last.contains { $0.kind == .runaway && $0.pid == 200 })
    }

    @Test func daemonMissingWhenNoMds() {
        let m = BroomMonitor()
        let d = m.ingest([rec(elapsed: 5)], at: t0)
        #expect(d.contains { $0.kind == .daemonMissing })
    }

    @Test func failedButRunningUsesLogPIDs() {
        let m = BroomMonitor()
        m.setLog(LogSummary(failureLines: 3, failingPIDs: [4242], examples: []), at: t0)
        let d = m.ingest([mds(), rec(pid: 4242, name: "mdworker_shared", elapsed: 10)], at: t0)
        #expect(d.contains { $0.kind == .failedButRunning && $0.pid == 4242 && $0.severity == .bad })
    }

    @Test func logFailureVolumeFlagsSystem() {
        let m = BroomMonitor(thresholds: { var t = BroomMonitor.Thresholds(); t.logFailureLines = 5; return t }())
        m.setLog(LogSummary(failureLines: 9, failingPIDs: [], examples: []), at: t0)
        let d = m.ingest([mds()], at: t0)
        #expect(d.contains { $0.kind == .logFailures })
    }

    // MARK: Log parsing

    @Test func logParserCountsFailuresAndPIDs() {
        let text = """
        2026-12-10 20:30:23.468 Df mds[411:75e6e8] [com.apple.xpc:connection] [0x77] invalidated after a failed init
        2026-12-10 20:30:23.466 Df mds[411:75df5f] failed to do a bootstrap look-up: xpc_error=[3: No such process]
        2026-12-10 20:31:08.433 Df mds[411:75ea0d] client process (pid 28690) either cancelled the connection or exited
        2026-12-10 20:32:52.190 E  mds[411:75eeaa] Error for 501 in resolving <private> from pid 4242
        """
        let s = LogScanner.parse(text)
        #expect(s.failureLines == 3)
        #expect(s.failingPIDs == [4242])
    }

    // MARK: Cleanup safety

    @Test func cleanupRefusesOtherUsersZombiesAndNonSpotlightNames() {
        let other = rec(pid: 300, name: "mdworker", uid: Cleanup.currentUID &+ 1)
        let zombie = rec(pid: 301, name: "mdworker", state: "Z")
        let notSpotlight = rec(pid: 302, name: "Safari", uid: Cleanup.currentUID)
        let log = Cleanup.terminate([other, zombie, notSpotlight], grace: 0)
        #expect(log.count == 3)
        #expect(log.allSatisfy { $0.hasPrefix("skipped") })
    }

    @Test func cleanupTerminatesOwnedWorker() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["300"]
        try process.run()
        let target = rec(pid: process.processIdentifier, name: "mdworker", elapsed: 3600, uid: Cleanup.currentUID)
        _ = Cleanup.terminate([target], grace: 0.5)
        process.waitUntilExit()
        #expect(!process.isRunning)
    }

    // MARK: Spotlight Junk Cleanup

    private func makeSandbox() throws -> (root: URL, locations: JunkCleaner.Locations) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spotlight-broom-tests-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let temp = root.appendingPathComponent("var/T", isDirectory: true)
        let cache = root.appendingPathComponent("var/C", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        return (root, JunkCleaner.Locations(homeDirectory: home, darwinTempDirectory: temp, darwinCacheDirectory: cache))
    }

    private func writeFile(_ url: URL, bytes: Int, modified: Date) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    @Test func junkCleanerKeepsNewestSiriModelAndRemovesOlderDuplicates() throws {
        let (root, loc) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let siriDir = loc.darwinTempDirectory.appendingPathComponent("com.apple.siriactionsd", isDirectory: true)

        let newest = siriDir.appendingPathComponent("SbertQuantizedEmbeddingModel_NEW.mlmodelc", isDirectory: true)
        let older1 = siriDir.appendingPathComponent("SbertQuantizedEmbeddingModel_OLD1.mlmodelc", isDirectory: true)
        let older2 = siriDir.appendingPathComponent("SbertQuantizedEmbeddingModel_OLD2.mlmodelc", isDirectory: true)
        let other = siriDir.appendingPathComponent("TemporaryItems", isDirectory: true)

        try writeFile(newest.appendingPathComponent("weights.bin"), bytes: 2048, modified: t0.addingTimeInterval(-120))
        try writeFile(older1.appendingPathComponent("weights.bin"), bytes: 2048, modified: t0.addingTimeInterval(-1800))
        try writeFile(older2.appendingPathComponent("weights.bin"), bytes: 2048, modified: t0.addingTimeInterval(-7200))
        try writeFile(other.appendingPathComponent("keep.txt"), bytes: 64, modified: t0.addingTimeInterval(-7200))

        try fm.setAttributes([.modificationDate: t0.addingTimeInterval(-120)], ofItemAtPath: newest.path)
        try fm.setAttributes([.modificationDate: t0.addingTimeInterval(-1800)], ofItemAtPath: older1.path)
        try fm.setAttributes([.modificationDate: t0.addingTimeInterval(-7200)], ofItemAtPath: older2.path)
        try fm.setAttributes([.modificationDate: t0.addingTimeInterval(-7200)], ofItemAtPath: other.path)

        let (scanned, cleaned) = JunkCleaner.sweep(locations: loc, now: t0)
        #expect(scanned.count == 2)
        #expect(cleaned.removedCount == 2)
        #expect(fm.fileExists(atPath: newest.path))
        #expect(fm.fileExists(atPath: other.path))
        #expect(!fm.fileExists(atPath: older1.path))
        #expect(!fm.fileExists(atPath: older2.path))
    }

    @Test func junkCleanerRespectsAgeAndProtectsLiveCoreSpotlightDB() throws {
        let (root, loc) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let oldDate = t0.addingTimeInterval(-10 * 86_400)
        let freshDate = t0.addingTimeInterval(-3600)

        let oldSpotCache = loc.homeDirectory.appendingPathComponent("Library/Caches/com.apple.Spotlight/old.cache")
        let freshSpotCache = loc.homeDirectory.appendingPathComponent("Library/Caches/com.apple.Spotlight/fresh.cache")
        let oldParsec = loc.homeDirectory.appendingPathComponent("Library/Caches/com.apple.parsecd/stale.dat")
        let oldCoreCache = loc.homeDirectory.appendingPathComponent("Library/Metadata/CoreSpotlight/Priority/index.spotlightV3/Cache/old.tmp")
        let oldDropReport = loc.homeDirectory.appendingPathComponent("Library/Metadata/CoreSpotlight/IndexDropReports/drop.plist")
        let liveDB = loc.homeDirectory.appendingPathComponent("Library/Metadata/CoreSpotlight/Priority/index.spotlightV3/store.db")

        try writeFile(oldSpotCache, bytes: 1024, modified: oldDate)
        try writeFile(freshSpotCache, bytes: 1024, modified: freshDate)
        try writeFile(oldParsec, bytes: 1024, modified: oldDate)
        try writeFile(oldCoreCache, bytes: 1024, modified: oldDate)
        try writeFile(oldDropReport, bytes: 1024, modified: oldDate)
        try writeFile(liveDB, bytes: 4096, modified: oldDate)

        let (scanned, cleaned) = JunkCleaner.sweep(locations: loc, now: t0)
        #expect(scanned.count == 4)
        #expect(cleaned.removedCount == 4)
        #expect(!fm.fileExists(atPath: oldSpotCache.path))
        #expect(!fm.fileExists(atPath: oldParsec.path))
        #expect(!fm.fileExists(atPath: oldCoreCache.path))
        #expect(!fm.fileExists(atPath: oldDropReport.path))
        #expect(fm.fileExists(atPath: freshSpotCache.path))
        #expect(fm.fileExists(atPath: liveDB.path))
    }

    @Test func junkCleanerRemovesOnlyStaleSpotlightWorkerTempFiles() throws {
        let (root, loc) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let oldWorker = loc.darwinTempDirectory.appendingPathComponent("mdworker_shared.1234")
        let freshWorker = loc.darwinTempDirectory.appendingPathComponent("mdworker_shared.5678")
        let unrelated = loc.darwinTempDirectory.appendingPathComponent("unrelated.tmp")

        try writeFile(oldWorker, bytes: 512, modified: t0.addingTimeInterval(-7200))
        try writeFile(freshWorker, bytes: 512, modified: t0.addingTimeInterval(-300))
        try writeFile(unrelated, bytes: 512, modified: t0.addingTimeInterval(-172_800))

        let (_, cleaned) = JunkCleaner.sweep(locations: loc, now: t0)
        #expect(cleaned.removedCount == 1)
        #expect(!fm.fileExists(atPath: oldWorker.path))
        #expect(fm.fileExists(atPath: freshWorker.path))
        #expect(fm.fileExists(atPath: unrelated.path))
    }

    @Test func junkCleanerRefusesSymlinksAndOutsidePaths() throws {
        let (root, loc) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let outside = root.appendingPathComponent("important.txt")
        try writeFile(outside, bytes: 256, modified: t0.addingTimeInterval(-30 * 86_400))

        let spotCacheDir = loc.homeDirectory.appendingPathComponent("Library/Caches/com.apple.Spotlight", isDirectory: true)
        try fm.createDirectory(at: spotCacheDir, withIntermediateDirectories: true)
        let link = spotCacheDir.appendingPathComponent("evil-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)

        let scanned = JunkCleaner.scan(locations: loc, now: t0)
        #expect(scanned.count == 0)

        let forged = [
            JunkItem(url: outside, category: .spotlightCaches, bytes: 256, modifiedAt: t0),
            JunkItem(url: link, category: .spotlightCaches, bytes: 256, modifiedAt: t0),
        ]
        let cleaned = JunkCleaner.clean(forged, locations: loc, now: t0)
        #expect(cleaned.removedCount == 0)
        #expect(cleaned.skippedCount == 2)
        #expect(fm.fileExists(atPath: outside.path))
    }

    @Test func coreSpotlightBloatDiagnosisAndBytesFormat() {
        let m = BroomMonitor()
        m.setJunkScan(JunkScanResult(items: [], coreSpotlightBytes: 9_000_000_000, scannedAt: t0))
        let watchDiag = m.ingest([mds()], at: t0)
        #expect(watchDiag.contains { $0.kind == .coreSpotlightBloat && $0.severity == .watch })

        m.setJunkScan(JunkScanResult(items: [], coreSpotlightBytes: 16_000_000_000, scannedAt: t0))
        let badDiag = m.ingest([mds()], at: t0.addingTimeInterval(60))
        #expect(badDiag.contains { $0.kind == .coreSpotlightBloat && $0.severity == .bad })

        #expect(Fmt.bytes(0) == "0 B")
        #expect(Fmt.bytes(56_400_000) == "56.4 MB")
        #expect(Fmt.bytes(3_900_000_000) == "3.9 GB")
    }
}
