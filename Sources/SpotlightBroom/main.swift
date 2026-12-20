// Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
// Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.

import AppKit
import BroomCore

let arguments = CommandLine.arguments
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

// Command-line modes. They never start the menu bar UI.
if arguments.contains("--report") {
    print(Scan.oneShotReport(version: appVersion))
    exit(0)
}
if arguments.contains("--clean-junk") {
    print(Scan.oneShotCleanJunk(version: appVersion))
    exit(0)
}
if let i = arguments.firstIndex(of: "--render-icon"), i + 1 < arguments.count {
    let url = URL(fileURLWithPath: arguments[i + 1])
    if let data = BroomIcon.pngData(side: 360) {
        try? data.write(to: url)
    }
    exit(0)
}

// One instance only: if another copy is already in the menu bar, this one exits.
let bundleID = Bundle.main.bundleIdentifier ?? "com.batesai.spotlightbroom"
if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
let delegate = AppDelegate()
app.delegate = delegate
app.run()
