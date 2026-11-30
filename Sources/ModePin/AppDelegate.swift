import AppKit
import IOKit
import ModePinCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// A display that hasn't taken the override after this many tries is left
    /// alone until it's reconnected or you choose Re-apply Now, so a refusing
    /// display never flickers in a loop.
    static let maxAttempts = 3
    /// The override is only applied once the display has stayed settled this
    /// long, so it never interrupts macOS while it's setting the display up.
    static let settleTime: TimeInterval = 2
    /// How many 1-second checks to wait for the added mode to show up after an apply.
    static let maxModeSwitchChecks = 20
    /// After waking, macOS reports the display ready before the monitor has
    /// finished waking up, and an override applied then leaves it dark.
    static let wakeDelay: TimeInterval = 10

    struct Tracking {
        var attempts = 0
        var settledSince: Date?
        /// Set after an apply: checks spent waiting to select the first mode.
        var modeSwitchChecks: Int?
    }

    var profiles = Profile.load()
    /// Keyed by each profile's original EDID.
    var tracking: [EDID: Tracking] = [:]
    /// From the screens sleeping until they wake, ModePin touches nothing (also not in dark wake).
    var screensAsleep = false
    /// No override is applied before this (see wakeDelay).
    var holdUntil = Date.distantPast
    /// The last state logged per display, so each change is logged once.
    var loggedState: [EDID: String] = [:]
    var statusItem: NSStatusItem!
    var notificationPort: IONotificationPortRef?
    var pendingCheck: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").count > 1 {
            exit(0)
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "display", accessibilityDescription: "ModePin")
        statusItem.menu = NSMenu()
        statusItem.menu?.delegate = self
        observeDisplays()
        log("ModePin started")
        check(after: 0)
    }

    // MARK: Keeping the override applied

    private func observeDisplays() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.check(after: 0.5)
        }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                log("Going to sleep (\(name.rawValue))")
                screensAsleep = true
                pendingCheck?.cancel()
                for key in tracking.keys { tracking[key]?.settledSince = nil }
            }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let self else { return }
                log("Woke (\(notification.name.rawValue))")
                if notification.name != NSWorkspace.sessionDidBecomeActiveNotification {
                    screensAsleep = false
                    holdUntil = Date().addingTimeInterval(Self.wakeDelay)
                }
                check(after: 1)
            }
        }

        // Display connect/disconnect at the IOKit level: fires for a dock being
        // replugged even before macOS reconfigures its screens.
        let port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, .main)
        notificationPort = port
        let callback: IOServiceMatchingCallback = { context, iterator in
            drain(iterator)
            Unmanaged<AppDelegate>.fromOpaque(context!).takeUnretainedValue().resetAttempts()
        }
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            IOServiceAddMatchingNotification(port, type, IOServiceMatching(AVDisplay.serviceClass), callback,
                                             Unmanaged.passUnretained(self).toOpaque(), &iterator)
            drain(iterator)
        }

        // Safety net; reading EDIDs doesn't touch the display.
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.check(after: 0) }
    }

    private func resetAttempts() {
        for key in tracking.keys {
            tracking[key]?.attempts = 0
            tracking[key]?.settledSince = nil
        }
        check(after: 0.3)
    }

    /// Coalesces bursts of events (a replug fires several) into one check.
    private func check(after delay: TimeInterval) {
        pendingCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.enforce() }
        pendingCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func enforce() {
        // Waking up comes back here.
        guard !screensAsleep, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }

        var followUp: TimeInterval?
        func checkAgain(after delay: TimeInterval) { followUp = min(followUp ?? delay, delay) }

        for display in AVDisplay.connected() {
            guard let current = display.currentEDID(),
                  let profile = profiles.first(where: { $0.matches(current) }),
                  let custom = profile.customEDID else { continue }
            var t = tracking[profile.originalEDID, default: Tracking()]
            defer { tracking[profile.originalEDID] = t }

            if current == custom {
                note(profile, "active")
                t.attempts = 0
                // After an apply, select the first mode once macOS lists it.
                if let checks = t.modeSwitchChecks {
                    if ScreenModes.select(profile.modes[0], on: current) {
                        t.modeSwitchChecks = nil
                    } else if checks + 1 >= Self.maxModeSwitchChecks {
                        log("\(current.name): \(profile.modes[0]) never showed up in the display's mode list")
                        t.modeSwitchChecks = nil
                    } else {
                        t.modeSwitchChecks = checks + 1
                        checkAgain(after: 1)
                    }
                }
                continue
            }

            guard t.attempts < Self.maxAttempts else {
                note(profile, "not accepted after \(Self.maxAttempts) attempts")
                continue
            }
            if holdUntil > Date() {
                note(profile, "needs the override; waiting \(Int(Self.wakeDelay)) s after wake")
                checkAgain(after: holdUntil.timeIntervalSinceNow)
                continue
            }
            guard ScreenModes.isSettled(current) else {
                note(profile, "needs the override; not ready (\(ScreenModes.state(of: current)))")
                t.settledSince = nil
                checkAgain(after: 0.5)
                continue
            }
            let since = t.settledSince ?? Date()
            t.settledSince = since
            guard Date().timeIntervalSince(since) >= Self.settleTime else {
                checkAgain(after: 0.5)
                continue
            }

            t.attempts += 1
            t.settledSince = nil
            loggedState[profile.originalEDID] = nil
            t.modeSwitchChecks = 0
            do {
                try display.setVirtualEDID(custom)
                log("\(current.name): applied \(profile.modes.map(\.description).joined(separator: ", ")) (attempt \(t.attempts))")
            } catch {
                log("\(current.name): \(error.localizedDescription)")
            }
            // Confirm the display came back with the new EDID; retry if it didn't.
            checkAgain(after: 2)
        }
        if let followUp { check(after: followUp) }
    }

    private func note(_ profile: Profile, _ state: String) {
        guard loggedState[profile.originalEDID] != state else { return }
        loggedState[profile.originalEDID] = state
        log("\(profile.originalEDID.name): \(state)")
    }

    // MARK: Menu

    private struct Pick {
        let display: AVDisplay
        let edid: EDID
        var mode: DisplayMode?
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let displays = AVDisplay.connected().compactMap { display in display.currentEDID().map { (display, $0) } }
        if displays.isEmpty { menu.addItem(withTitle: "No external displays", action: nil, keyEquivalent: "") }
        for (display, edid) in displays { menu.addItem(item(for: display, edid)) }
        menu.addItem(.separator())
        menu.addItem(menuItem("Re-apply Now", #selector(reapply), key: "r"))
        let quit = menuItem("Quit ModePin", #selector(NSApplication.terminate(_:)), key: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    private func item(for display: AVDisplay, _ edid: EDID) -> NSMenuItem {
        let profile = profiles.first { $0.matches(edid) }
        let state = if let profile {
            edid == profile.customEDID ? "active"
                : (tracking[profile.originalEDID]?.attempts ?? 0) >= Self.maxAttempts ? "not accepted" : "applying…"
        } else {
            "no added modes"
        }
        let item = NSMenuItem(title: "\(edid.name): \(state)", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for mode in profile?.modes ?? [] {
            submenu.addItem(menuItem("Remove \(mode)", #selector(removeMode(_:)), represented: Pick(display: display, edid: edid, mode: mode)))
        }
        submenu.addItem(menuItem("Add Mode…", #selector(addMode(_:)), represented: Pick(display: display, edid: edid)))
        if profile != nil {
            submenu.addItem(menuItem("Forget This Display", #selector(forget(_:)), represented: Pick(display: display, edid: edid)))
        }
        item.submenu = submenu
        return item
    }

    private func menuItem(_ title: String, _ action: Selector, key: String = "", represented: Any? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.representedObject = represented
        return item
    }

    // MARK: Actions

    @objc private func reapply() {
        resetAttempts()
    }

    @objc private func addMode(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Add a mode to \(pick.edid.name)"
        alert.informativeText = "For example 5120x1440@60. After connecting, ModePin switches to the first added mode."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "5120x1440@60"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard let mode = DisplayMode(parsing: field.stringValue) else {
            return showError("“\(field.stringValue)” isn't a mode like 5120x1440@60.")
        }
        var profile = profiles.first { $0.matches(pick.edid) }
            ?? Profile(originalEDID: pick.edid.removingAddedModes ?? pick.edid, modes: [])
        guard !profile.modes.contains(mode) else { return }
        profile.modes.append(mode)
        do {
            _ = try profile.originalEDID.adding(profile.modes)
        } catch {
            return showError(error.localizedDescription)
        }
        save(profile, replacing: profile.originalEDID)
        log("\(pick.edid.name): added \(mode)")
    }

    @objc private func removeMode(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick, let mode = pick.mode,
              var profile = profiles.first(where: { $0.matches(pick.edid) }) else { return }
        profile.modes.removeAll { $0 == mode }
        if profile.modes.isEmpty { return forget(sender) }
        save(profile, replacing: profile.originalEDID)
        log("\(pick.edid.name): removed \(mode)")
    }

    /// Restores the display's own EDID and deletes its profile.
    @objc private func forget(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? Pick,
              let profile = profiles.first(where: { $0.matches(pick.edid) }) else { return }
        if pick.edid != profile.originalEDID {
            do { try pick.display.clearVirtualEDID() } catch { return showError(error.localizedDescription) }
        }
        save(nil, replacing: profile.originalEDID)
        log("\(pick.edid.name): forgotten")
    }

    private func save(_ profile: Profile?, replacing original: EDID) {
        profiles.removeAll { $0.originalEDID == original }
        if let profile { profiles.append(profile) }
        do { try Profile.save(profiles) } catch { showError(error.localizedDescription) }
        resetAttempts()
    }

    private func showError(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "ModePin"
        alert.informativeText = message
        alert.runModal()
    }
}

/// IOKit only re-arms a notification once its iterator has been emptied.
private func drain(_ iterator: io_iterator_t) {
    var entry = IOIteratorNext(iterator)
    while entry != IO_OBJECT_NULL {
        IOObjectRelease(entry)
        entry = IOIteratorNext(iterator)
    }
}
