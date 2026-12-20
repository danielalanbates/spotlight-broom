// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import AppKit
import BroomCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let monitor = BroomMonitor()
    /// Serial queue: every scan and every cleanup runs here, so the monitor is never touched concurrently.
    private let scanQueue = DispatchQueue(label: "com.batesai.spotlightbroom.scan", qos: .utility)
    private var snapshot: ScanSnapshot?
    private var ticks = 0
    private var timer: Timer?
    /// White broom when all is well, red when there are bad findings. Not template images, so the
    /// colour is fixed here and `contentTintColor` does nothing.
    private let whiteBroom = BroomIcon.image()
    private let redBroom = BroomIcon.image(fill: .systemRed)
    private var lastAutoClean: String?
    private var lastJunkClean: String?
    private var lastIndexRebuild: String?
    private let autoCleanKey = "autoCleanAbandoned"
    private let autoCleanJunkKey = "autoCleanJunk"
    private var autoClean: Bool { UserDefaults.standard.bool(forKey: autoCleanKey) }
    private var autoCleanJunk: Bool { UserDefaults.standard.bool(forKey: autoCleanJunkKey) }
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [autoCleanKey: true, autoCleanJunkKey: true])
        // A stable autosave name gives macOS a fixed key for this item in the menu bar settings.
        item.autosaveName = "SpotlightBroom"
        item.isVisible = true
        item.button?.image = whiteBroom
        item.button?.imagePosition = .imageLeading
        render()
        primeAndScan()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
        logStatusItemState()
    }

    /// Writes where AppKit placed the status item, so "not visible in the menu bar" can be diagnosed from the log.
    private func logStatusItemState() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            let frame = self.item.button?.window?.frame ?? .zero
            let screens = NSScreen.screens.map { NSStringFromRect($0.frame) }.joined(separator: " ")
            NSLog("SpotlightBroom status item: isVisible=%@ windowFrame=%@ button=%@ screens=%@",
                  String(self.item.isVisible), NSStringFromRect(frame),
                  String(self.item.button != nil), screens)
        }
    }

    // MARK: Scanning

    /// First verdict: two passes 31 s apart, so a stalled worker can be told apart from a busy one.
    private func primeAndScan() {
        scanQueue.async { [weak self] in
            guard let self else { return }
            _ = self.passAndClean(withLog: true, withJunk: true)
            Thread.sleep(forTimeInterval: 31)
            let snap = self.passAndClean(withLog: false, withJunk: false)
            DispatchQueue.main.async { self.apply(snap) }
        }
    }

    private func tick() {
        ticks += 1
        scan(withLog: ticks % 5 == 0, withJunk: ticks % 15 == 0) // log every 5 min, junk every 15 min
    }

    private func scan(withLog: Bool, withJunk: Bool = false) {
        scanQueue.async { [weak self] in
            guard let self else { return }
            let snap = self.passAndClean(withLog: withLog, withJunk: withJunk)
            DispatchQueue.main.async { self.apply(snap) }
        }
    }

    private func apply(_ snap: ScanSnapshot) {
        snapshot = snap
        render()
    }

    /// One pass on the scan queue. With auto-clean options on, abandoned workers and old Spotlight junk are cleaned.
    private func passAndClean(withLog: Bool, withJunk: Bool = false) -> ScanSnapshot {
        var snap = Scan.pass(monitor, withLog: withLog, withJunk: withJunk)
        let targets = autoClean ? snap.abandonedWorkers() : []
        if !targets.isEmpty {
            let lines = Cleanup.terminate(targets)
            snap = Scan.pass(monitor, withLog: false, withJunk: false)
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
            let summary = "\(stamp): " + lines.joined(separator: "; ")
            DispatchQueue.main.async { [weak self] in
                self?.lastAutoClean = summary
                self?.render()
            }
        }
        if withJunk, autoCleanJunk, let items = snap.junkScan?.items, !items.isEmpty {
            let cleaned = JunkCleaner.clean(items)
            if cleaned.removedCount > 0 {
                monitor.setJunkScan(JunkCleaner.scan())
                snap = monitor.snapshot()
                let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
                let summary = "\(stamp): \(cleaned.summaryLine)"
                DispatchQueue.main.async { [weak self] in
                    self?.lastJunkClean = summary
                    self?.render()
                }
            }
        }
        return snap
    }

    // MARK: Rendering

    private func render() {
        guard let button = item.button else { return }
        let diagnoses = snapshot?.diagnoses ?? []
        let bad = diagnoses.filter { $0.severity == .bad }.count
        let watch = diagnoses.count - bad
        button.image = bad > 0 ? redBroom : whiteBroom
        if snapshot == nil {
            button.title = ""
            button.toolTip = "Spotlight Broom: checking…"
        } else if bad > 0 {
            button.title = " \(bad)"
            button.toolTip = "Spotlight Broom: \(bad) bad, \(watch) watch"
        } else if watch > 0 {
            button.title = " \(watch)"
            button.toolTip = "Spotlight Broom: \(watch) to watch"
        } else {
            button.title = ""
            button.toolTip = "Spotlight Broom: healthy"
        }
        item.menu = buildMenu()
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let diagnoses = snapshot?.diagnoses ?? []
        let bad = diagnoses.filter { $0.severity == .bad }.count
        let watch = diagnoses.count - bad

        let headline: String
        if snapshot == nil {
            headline = "Checking Spotlight…"
        } else if diagnoses.isEmpty {
            headline = "Spotlight looks healthy"
        } else {
            headline = "\(bad) bad · \(watch) to watch"
        }
        menu.addItem(info(headline))
        for d in diagnoses.prefix(12) {
            let pid = d.pid.map { " \($0)" } ?? ""
            menu.addItem(info("\(d.severity == .bad ? "●" : "○") \(d.name)\(pid): \(d.kind.rawValue)"))
            menu.addItem(info(d.detail, indent: 2))
        }
        if let junk = snapshot?.junkScan {
            var line = "CoreSpotlight data: \(Fmt.bytes(junk.coreSpotlightBytes))"
            if junk.count > 0 {
                let noun = junk.count == 1 ? "item" : "items"
                line += " · \(junk.count) junk \(noun) (\(Fmt.bytes(junk.totalBytes)))"
            }
            menu.addItem(info(line))
        }
        if let last = lastAutoClean {
            menu.addItem(info("Last auto-clean \(last)"))
        }
        if let lastJunk = lastJunkClean {
            menu.addItem(info("Last junk clean \(lastJunk)"))
        }
        if let lastRebuild = lastIndexRebuild {
            menu.addItem(info("Last index rebuild \(lastRebuild)"))
        }
        menu.addItem(.separator())

        let cleanable = cleanupTargets().count
        let cleanTitle = cleanable == 0 ? "Clean up stuck workers"
            : "Clean up \(cleanable) stuck worker\(cleanable == 1 ? "" : "s")"
        menu.addItem(action(cleanTitle, #selector(cleanUp), enabled: cleanable > 0))
        let auto = action("Auto-clean abandoned workers", #selector(toggleAutoClean))
        auto.state = autoClean ? .on : .off
        menu.addItem(auto)

        let junkCount = snapshot?.junkScan?.count ?? 0
        let junkBytes = snapshot?.junkScan?.totalBytes ?? 0
        let junkTitle = junkCount == 0
            ? "Clean Spotlight junk now"
            : "Clean Spotlight junk (\(junkCount) \(junkCount == 1 ? "item" : "items") · \(Fmt.bytes(junkBytes)))"
        menu.addItem(action(junkTitle, #selector(cleanJunkNow)))
        let autoJunk = action("Auto-clean old Spotlight junk", #selector(toggleAutoCleanJunk))
        autoJunk.state = autoCleanJunk ? .on : .off
        menu.addItem(autoJunk)

        menu.addItem(.separator())
        menu.addItem(action("Restart Spotlight daemons (admin)…", #selector(restartDaemons)))
        menu.addItem(action("Rebuild Spotlight index (admin)…", #selector(rebuildIndex)))
        menu.addItem(action("Rescan now", #selector(rescan), key: "r"))
        menu.addItem(action("Copy report", #selector(copyReport), key: "c", enabled: snapshot != nil))
        menu.addItem(.separator())

        let login = action("Launch at login", #selector(toggleLaunchAtLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(action("Quit Spotlight Broom", #selector(quit), key: "q"))
        return menu
    }

    private func info(_ title: String, indent: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.indentationLevel = indent
        return item
    }

    private func action(_ title: String, _ selector: Selector, key: String = "", enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        item.isEnabled = enabled
        return item
    }

    /// Only user-owned, transient workers that are bad and not zombies. Daemons are never cleaned here.
    private func cleanupTargets() -> [ProcessRecord] {
        guard let s = snapshot else { return [] }
        var seen = Set<Int32>()
        var targets: [ProcessRecord] = []
        for d in s.diagnoses where d.severity == .bad && d.kind != .zombie && d.uid == Cleanup.currentUID {
            guard let pid = d.pid, SpotlightNames.isWorker(d.name), !seen.contains(pid),
                  let record = s.records.first(where: { $0.pid == pid }) else { continue }
            seen.insert(pid)
            targets.append(record)
        }
        return targets
    }

    // MARK: Actions

    @objc private func cleanUp() {
        let targets = cleanupTargets()
        scanQueue.async { [weak self] in
            guard let self else { return }
            _ = Cleanup.terminate(targets)
            Thread.sleep(forTimeInterval: 3)
            let snap = self.passAndClean(withLog: false)
            DispatchQueue.main.async { self.apply(snap) }
        }
    }

    @objc private func restartDaemons() {
        scanQueue.async { [weak self] in
            guard let self else { return }
            let result = Cleanup.restartSystemDaemons()
            Thread.sleep(forTimeInterval: 5)
            let snap = self.passAndClean(withLog: false)
            DispatchQueue.main.async {
                self.apply(snap)
                if !result.ok { self.alert("Spotlight daemons were not restarted", result.message) }
            }
        }
    }

    @objc private func toggleAutoClean() {
        UserDefaults.standard.set(!autoClean, forKey: autoCleanKey)
        render()
    }

    @objc private func toggleAutoCleanJunk() {
        UserDefaults.standard.set(!autoCleanJunk, forKey: autoCleanJunkKey)
        render()
    }

    @objc private func cleanJunkNow() {
        scanQueue.async { [weak self] in
            guard let self else { return }
            let (_, cleaned) = JunkCleaner.sweep()
            self.monitor.setJunkScan(JunkCleaner.scan())
            let snap = self.monitor.snapshot()
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
            let summary = "\(stamp): \(cleaned.summaryLine)"
            DispatchQueue.main.async {
                self.lastJunkClean = summary
                self.apply(snap)
            }
        }
    }

    @objc private func rebuildIndex() {
        let confirm = NSAlert()
        confirm.messageText = "Rebuild the Spotlight index?"
        confirm.informativeText = "This clears the system .Spotlight-V100 store via mdutil, restarts mds and mds_stores to release disk space, and starts a clean reindex in the background. macOS will prompt for your admin password."
        confirm.alertStyle = .informational
        confirm.addButton(withTitle: "Rebuild Index")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        scanQueue.async { [weak self] in
            guard let self else { return }
            let result = Cleanup.rebuildSystemIndex()
            Thread.sleep(forTimeInterval: 3)
            let snap = self.passAndClean(withLog: false, withJunk: true)
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
            DispatchQueue.main.async {
                if result.ok {
                    self.lastIndexRebuild = "\(stamp): \(result.message)"
                }
                self.apply(snap)
                if result.ok {
                    self.notice("Spotlight index reset", result.message)
                } else {
                    self.alert("Spotlight index was not rebuilt", result.message)
                }
            }
        }
    }

    @objc private func rescan() {
        scan(withLog: true, withJunk: true)
    }

    @objc private func copyReport() {
        guard let s = snapshot else { return }
        let text = Report.text(snapshot: s, version: version)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            alert("Launch at login failed", error.localizedDescription)
        }
        item.menu = buildMenu()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func alert(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.alertStyle = .warning
        a.runModal()
    }

    private func notice(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.alertStyle = .informational
        a.runModal()
    }
}
