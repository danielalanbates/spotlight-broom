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
    private var lastAutoClean: String?
    private let autoCleanKey = "autoCleanAbandoned"
    private var autoClean: Bool { UserDefaults.standard.bool(forKey: autoCleanKey) }
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [autoCleanKey: true])
        // A stable autosave name gives macOS a fixed key for this item in the menu bar settings.
        item.autosaveName = "SpotlightBroom"
        item.isVisible = true
        item.button?.image = BroomIcon.image()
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
            _ = self.passAndClean(withLog: true)
            Thread.sleep(forTimeInterval: 31)
            let snap = self.passAndClean(withLog: false)
            DispatchQueue.main.async { self.apply(snap) }
        }
    }

    private func tick() {
        ticks += 1
        scan(withLog: ticks % 5 == 0) // log scan every 5 minutes
    }

    private func scan(withLog: Bool) {
        scanQueue.async { [weak self] in
            guard let self else { return }
            let snap = self.passAndClean(withLog: withLog)
            DispatchQueue.main.async { self.apply(snap) }
        }
    }

    private func apply(_ snap: ScanSnapshot) {
        snapshot = snap
        render()
    }

    /// One pass on the scan queue. With auto-clean on, abandoned workers are stopped and the pass is repeated.
    private func passAndClean(withLog: Bool) -> ScanSnapshot {
        var snap = Scan.pass(monitor, withLog: withLog)
        let targets = autoClean ? snap.abandonedWorkers() : []
        if !targets.isEmpty {
            let lines = Cleanup.terminate(targets)
            snap = Scan.pass(monitor, withLog: false)
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
            let summary = "\(stamp): " + lines.joined(separator: "; ")
            DispatchQueue.main.async { [weak self] in
                self?.lastAutoClean = summary
                self?.render()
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
        if snapshot == nil {
            button.title = ""
            button.contentTintColor = nil
            button.toolTip = "Spotlight Broom: checking…"
        } else if bad > 0 {
            button.title = " \(bad)"
            button.contentTintColor = .systemRed
            button.toolTip = "Spotlight Broom: \(bad) bad, \(watch) watch"
        } else if watch > 0 {
            button.title = " \(watch)"
            button.contentTintColor = nil
            button.toolTip = "Spotlight Broom: \(watch) to watch"
        } else {
            button.title = ""
            button.contentTintColor = nil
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
        if let last = lastAutoClean {
            menu.addItem(info("Last auto-clean \(last)"))
        }
        menu.addItem(.separator())

        let cleanable = cleanupTargets().count
        let cleanTitle = cleanable == 0 ? "Clean up stuck workers"
            : "Clean up \(cleanable) stuck worker\(cleanable == 1 ? "" : "s")"
        menu.addItem(action(cleanTitle, #selector(cleanUp), enabled: cleanable > 0))
        let auto = action("Auto-clean abandoned workers", #selector(toggleAutoClean))
        auto.state = autoClean ? .on : .off
        menu.addItem(auto)
        menu.addItem(action("Restart Spotlight daemons (admin)…", #selector(restartDaemons)))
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

    @objc private func rescan() {
        scan(withLog: true)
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
}
