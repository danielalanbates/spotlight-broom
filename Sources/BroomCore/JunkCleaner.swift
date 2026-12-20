// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import Darwin
import Foundation

/// Categories of user-owned Spotlight / Siri search junk that can be cleaned safely without admin rights.
public enum JunkCategory: String, CaseIterable, Equatable {
    case siriEmbeddingModels = "Siri/Spotlight embedding temp models"
    case spotlightTemp = "Spotlight worker temp files"
    case spotlightCaches = "Old Spotlight and search caches"
    case coreSpotlightCaches = "CoreSpotlight transient caches and drop reports"
}

/// One candidate junk file or directory eligible for cleanup.
public struct JunkItem: Equatable {
    public let url: URL
    public let category: JunkCategory
    public let bytes: UInt64
    public let modifiedAt: Date

    public init(url: URL, category: JunkCategory, bytes: UInt64, modifiedAt: Date) {
        self.url = url
        self.category = category
        self.bytes = bytes
        self.modifiedAt = modifiedAt
    }
}

/// Output of scanning user-owned Spotlight junk locations and CoreSpotlight metadata size.
public struct JunkScanResult: Equatable {
    public let items: [JunkItem]
    public let coreSpotlightBytes: UInt64
    public let scannedAt: Date

    public init(items: [JunkItem], coreSpotlightBytes: UInt64, scannedAt: Date) {
        self.items = items
        self.coreSpotlightBytes = coreSpotlightBytes
        self.scannedAt = scannedAt
    }

    public var count: Int { items.count }

    public var totalBytes: UInt64 {
        items.reduce(0) { $0 &+ $1.bytes }
    }

    public func totals(for category: JunkCategory) -> (count: Int, bytes: UInt64) {
        var count = 0
        var bytes: UInt64 = 0
        for item in items where item.category == category {
            count += 1
            bytes &+= item.bytes
        }
        return (count, bytes)
    }
}

/// Outcome of deleting a set of junk items.
public struct JunkCleanResult: Equatable {
    public let removedCount: Int
    public let reclaimedBytes: UInt64
    public let skippedCount: Int
    public let errors: [String]
    public let cleanedAt: Date

    public init(removedCount: Int, reclaimedBytes: UInt64, skippedCount: Int, errors: [String], cleanedAt: Date) {
        self.removedCount = removedCount
        self.reclaimedBytes = reclaimedBytes
        self.skippedCount = skippedCount
        self.errors = errors
        self.cleanedAt = cleanedAt
    }

    public var summaryLine: String {
        if removedCount == 0 {
            return "no old junk found"
        }
        let noun = removedCount == 1 ? "item" : "items"
        return "removed \(removedCount) \(noun) (\(Fmt.bytes(reclaimedBytes)))"
    }
}

/// Scans and cleans user-owned Spotlight/Siri junk files within a strict allowlist of directories.
/// Never touches live Spotlight databases, other users' data, or root-owned `.Spotlight-V100`.
public enum JunkCleaner {
    public struct Policy: Equatable {
        /// Minimum age before duplicate `SbertQuantizedEmbeddingModel_*.mlmodelc` temp folders are deleted.
        public var siriModelMinAge: TimeInterval = 10 * 60
        /// Always keep the newest N embedding model folders in case `siriactionsd` is actively using one.
        public var siriModelKeepNewest: Int = 1
        /// Minimum age for orphaned Spotlight temp files in Darwin user temp dir.
        public var tempMinAge: TimeInterval = 60 * 60
        /// Minimum age for old Spotlight/CoreSpotlight/Parsec/Help caches and drop reports.
        public var cacheMinAge: TimeInterval = 7 * 86_400
        /// CoreSpotlight metadata size (`~/Library/Metadata/CoreSpotlight`) that triggers a watch finding.
        public var coreSpotlightWatchBytes: UInt64 = 8_000_000_000
        /// CoreSpotlight metadata size that triggers a bad finding.
        public var coreSpotlightBadBytes: UInt64 = 15_000_000_000

        public init() {}
    }

    public struct Locations: Equatable {
        public let homeDirectory: URL
        public let darwinTempDirectory: URL
        public let darwinCacheDirectory: URL

        public init(homeDirectory: URL, darwinTempDirectory: URL, darwinCacheDirectory: URL) {
            self.homeDirectory = homeDirectory.standardizedFileURL
            self.darwinTempDirectory = darwinTempDirectory.standardizedFileURL
            self.darwinCacheDirectory = darwinCacheDirectory.standardizedFileURL
        }

        public static var live: Locations {
            let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
            let temp = darwinConfstrURL(_CS_DARWIN_USER_TEMP_DIR)
                ?? FileManager.default.temporaryDirectory.standardizedFileURL
            let cache = darwinConfstrURL(_CS_DARWIN_USER_CACHE_DIR)
                ?? temp.deletingLastPathComponent().appendingPathComponent("C", isDirectory: true).standardizedFileURL
            return Locations(homeDirectory: home, darwinTempDirectory: temp, darwinCacheDirectory: cache)
        }

        var userCachesDirectory: URL {
            homeDirectory.appendingPathComponent("Library/Caches", isDirectory: true).standardizedFileURL
        }

        var coreSpotlightDirectory: URL {
            homeDirectory.appendingPathComponent("Library/Metadata/CoreSpotlight", isDirectory: true).standardizedFileURL
        }

        /// Exact directories inside which deletion is permitted. Nothing outside these roots is ever removed.
        func allowedDeletionRoots() -> [URL] {
            var roots: [URL] = [
                darwinTempDirectory.appendingPathComponent("com.apple.siriactionsd", isDirectory: true),
                darwinTempDirectory.appendingPathComponent("com.apple.Spotlight", isDirectory: true),
                darwinTempDirectory.appendingPathComponent("com.apple.corespotlightd", isDirectory: true),
                darwinCacheDirectory.appendingPathComponent("com.apple.Spotlight", isDirectory: true),
                darwinCacheDirectory.appendingPathComponent("com.apple.corespotlightd", isDirectory: true),
                userCachesDirectory.appendingPathComponent("com.apple.Spotlight", isDirectory: true),
                userCachesDirectory.appendingPathComponent("com.apple.corespotlightd", isDirectory: true),
                userCachesDirectory.appendingPathComponent("com.apple.parsecd", isDirectory: true),
                userCachesDirectory.appendingPathComponent("com.apple.helpd", isDirectory: true),
                userCachesDirectory.appendingPathComponent("com.apple.spotlightknowledge", isDirectory: true),
                coreSpotlightDirectory.appendingPathComponent("IndexDropReports", isDirectory: true),
            ]
            // Dynamic per-protection-class CoreSpotlight Cache/ subdirectories (never the live index DBs).
            roots += coreSpotlightCacheDirectories()
            // Top-level Spotlight worker temp entries in darwinTempDirectory (validated by name prefix).
            return roots.map { $0.standardizedFileURL }
        }

        func coreSpotlightCacheDirectories() -> [URL] {
            let fm = FileManager.default
            var found: [URL] = []
            guard let top = try? fm.contentsOfDirectory(
                at: coreSpotlightDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                return found
            }
            for child in top {
                guard !isSymlink(child) else { continue }
                let cacheDir = child
                    .appendingPathComponent("index.spotlightV3", isDirectory: true)
                    .appendingPathComponent("Cache", isDirectory: true)
                    .standardizedFileURL
                if isRealDirectory(cacheDir) {
                    found.append(cacheDir)
                }
            }
            return found
        }
    }

    private static let tempWorkerPrefixes = ["mds.", "mds_", "mdworker", "mdbulkimport", "mdflagwriter"]

    /// Scans all allowlisted Spotlight junk locations and measures `CoreSpotlight` total size.
    public static func scan(
        locations: Locations = .live,
        policy: Policy = Policy(),
        now: Date = Date()
    ) -> JunkScanResult {
        var items: [JunkItem] = []
        items += scanSiriEmbeddingModels(locations: locations, policy: policy, now: now)
        items += scanSpotlightTemp(locations: locations, policy: policy, now: now)
        items += scanSpotlightCaches(locations: locations, policy: policy, now: now)
        items += scanCoreSpotlightCaches(locations: locations, policy: policy, now: now)
        items.sort { $0.bytes > $1.bytes }

        let coreBytes = directorySize(at: locations.coreSpotlightDirectory)
        return JunkScanResult(items: items, coreSpotlightBytes: coreBytes, scannedAt: now)
    }

    /// Deletes only items that pass allowlist, symlink, and non-root safety checks.
    public static func clean(
        _ items: [JunkItem],
        locations: Locations = .live,
        now: Date = Date()
    ) -> JunkCleanResult {
        let fm = FileManager.default
        let allowedRoots = locations.allowedDeletionRoots()
        var removedCount = 0
        var reclaimedBytes: UInt64 = 0
        var skippedCount = 0
        var errors: [String] = []

        for item in items {
            let url = item.url.standardizedFileURL
            guard isAllowedDeletionTarget(url, locations: locations, allowedRoots: allowedRoots),
                  !isSymlink(url) else {
                skippedCount += 1
                errors.append("skipped unsafe path: \(url.lastPathComponent)")
                continue
            }
            guard fm.fileExists(atPath: url.path) else {
                continue
            }
            do {
                try fm.removeItem(at: url)
                removedCount += 1
                reclaimedBytes &+= item.bytes
            } catch {
                skippedCount += 1
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return JunkCleanResult(
            removedCount: removedCount,
            reclaimedBytes: reclaimedBytes,
            skippedCount: skippedCount,
            errors: errors,
            cleanedAt: now
        )
    }

    /// Convenience one-shot scan + clean.
    public static func sweep(
        locations: Locations = .live,
        policy: Policy = Policy(),
        now: Date = Date()
    ) -> (scan: JunkScanResult, clean: JunkCleanResult) {
        let scanned = scan(locations: locations, policy: policy, now: now)
        let cleaned = clean(scanned.items, locations: locations, now: now)
        return (scanned, cleaned)
    }

    // MARK: - Scanners

    private static func scanSiriEmbeddingModels(
        locations: Locations,
        policy: Policy,
        now: Date
    ) -> [JunkItem] {
        let dir = locations.darwinTempDirectory.appendingPathComponent("com.apple.siriactionsd", isDirectory: true)
        guard isRealDirectory(dir) else { return [] }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }

        var candidates: [(url: URL, modified: Date)] = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix("SbertQuantizedEmbeddingModel_"),
                  name.hasSuffix(".mlmodelc"),
                  !isSymlink(entry) else { continue }
            let mod = modificationDate(of: entry) ?? .distantPast
            candidates.append((entry.standardizedFileURL, mod))
        }
        // Sort newest first so we always preserve the active copy.
        candidates.sort { $0.modified > $1.modified }
        let keep = max(0, policy.siriModelKeepNewest)
        guard candidates.count > keep else { return [] }

        var out: [JunkItem] = []
        for entry in candidates.dropFirst(keep) {
            guard now.timeIntervalSince(entry.modified) >= policy.siriModelMinAge else { continue }
            let bytes = entrySize(at: entry.url)
            out.append(JunkItem(url: entry.url, category: .siriEmbeddingModels, bytes: bytes, modifiedAt: entry.modified))
        }
        return out
    }

    private static func scanSpotlightTemp(
        locations: Locations,
        policy: Policy,
        now: Date
    ) -> [JunkItem] {
        var out: [JunkItem] = []
        let scopedDirs = [
            locations.darwinTempDirectory.appendingPathComponent("com.apple.Spotlight", isDirectory: true),
            locations.darwinTempDirectory.appendingPathComponent("com.apple.corespotlightd", isDirectory: true),
        ]
        for dir in scopedDirs {
            out += staleChildren(in: dir, category: .spotlightTemp, minAge: policy.tempMinAge, now: now)
        }
        // Top-level orphaned Spotlight worker temp files in DARWIN_USER_TEMP_DIR (prefix-filtered).
        let fm = FileManager.default
        if isRealDirectory(locations.darwinTempDirectory),
           let entries = try? fm.contentsOfDirectory(
               at: locations.darwinTempDirectory,
               includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
               options: []
           ) {
            for entry in entries {
                let lower = entry.lastPathComponent.lowercased()
                guard tempWorkerPrefixes.contains(where: { lower.hasPrefix($0) }),
                      !isSymlink(entry) else { continue }
                guard let mod = modificationDate(of: entry),
                      now.timeIntervalSince(mod) >= policy.tempMinAge else { continue }
                let bytes = entrySize(at: entry)
                out.append(JunkItem(url: entry.standardizedFileURL, category: .spotlightTemp, bytes: bytes, modifiedAt: mod))
            }
        }
        return out
    }

    private static func scanSpotlightCaches(
        locations: Locations,
        policy: Policy,
        now: Date
    ) -> [JunkItem] {
        let dirs = [
            locations.userCachesDirectory.appendingPathComponent("com.apple.Spotlight", isDirectory: true),
            locations.userCachesDirectory.appendingPathComponent("com.apple.corespotlightd", isDirectory: true),
            locations.userCachesDirectory.appendingPathComponent("com.apple.parsecd", isDirectory: true),
            locations.userCachesDirectory.appendingPathComponent("com.apple.helpd", isDirectory: true),
            locations.userCachesDirectory.appendingPathComponent("com.apple.spotlightknowledge", isDirectory: true),
            locations.darwinCacheDirectory.appendingPathComponent("com.apple.Spotlight", isDirectory: true),
            locations.darwinCacheDirectory.appendingPathComponent("com.apple.corespotlightd", isDirectory: true),
        ]
        var out: [JunkItem] = []
        for dir in dirs {
            out += staleChildren(in: dir, category: .spotlightCaches, minAge: policy.cacheMinAge, now: now)
        }
        return out
    }

    private static func scanCoreSpotlightCaches(
        locations: Locations,
        policy: Policy,
        now: Date
    ) -> [JunkItem] {
        var out: [JunkItem] = []
        let dropReports = locations.coreSpotlightDirectory.appendingPathComponent("IndexDropReports", isDirectory: true)
        out += staleChildren(in: dropReports, category: .coreSpotlightCaches, minAge: policy.cacheMinAge, now: now)
        for cacheDir in locations.coreSpotlightCacheDirectories() {
            out += staleChildren(in: cacheDir, category: .coreSpotlightCaches, minAge: policy.cacheMinAge, now: now)
        }
        return out
    }

    private static func staleChildren(
        in directory: URL,
        category: JunkCategory,
        minAge: TimeInterval,
        now: Date
    ) -> [JunkItem] {
        guard isRealDirectory(directory) else { return [] }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }
        var out: [JunkItem] = []
        for entry in entries {
            guard !isSymlink(entry) else { continue }
            guard let mod = modificationDate(of: entry),
                  now.timeIntervalSince(mod) >= minAge else { continue }
            let bytes = entrySize(at: entry)
            out.append(JunkItem(url: entry.standardizedFileURL, category: category, bytes: bytes, modifiedAt: mod))
        }
        return out
    }

    // MARK: - Safety & Size Helpers

    private static func isAllowedDeletionTarget(
        _ url: URL,
        locations: Locations,
        allowedRoots: [URL]
    ) -> Bool {
        let path = url.standardizedFileURL.path
        for root in allowedRoots {
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            if path.hasPrefix(prefix), path.count > prefix.count {
                return true
            }
        }
        // Allow top-level prefix-matched Spotlight worker temp entries directly inside darwinTempDirectory.
        let parent = url.standardizedFileURL.deletingLastPathComponent().path
        if parent == locations.darwinTempDirectory.path {
            let lower = url.lastPathComponent.lowercased()
            if tempWorkerPrefixes.contains(where: { lower.hasPrefix($0) }) {
                return true
            }
        }
        return false
    }

    private static func isSymlink(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        return values?.isSymbolicLink == true
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard !isSymlink(url) else { return false }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
        return values?.isDirectory == true
    }

    private static func modificationDate(of url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }

    private static func entrySize(at url: URL) -> UInt64 {
        guard !isSymlink(url) else { return 0 }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        if values?.isDirectory == true {
            return directorySize(at: url)
        }
        if let alloc = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize {
            return UInt64(max(0, alloc))
        }
        if let size = values?.fileSize {
            return UInt64(max(0, size))
        }
        return 0
    }

    public static func directorySize(at url: URL) -> UInt64 {
        guard isRealDirectory(url) else { return 0 }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) else {
            return 0
        }
        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
            ) else { continue }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values.isRegularFile == true else { continue }
            let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
            total &+= UInt64(max(0, size))
        }
        return total
    }

    private static func darwinConfstrURL(_ name: Int32) -> URL? {
        let len = confstr(name, nil, 0)
        guard len > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: len)
        guard confstr(name, &buffer, len) > 0 else { return nil }
        let path = String(cString: buffer)
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }
}
