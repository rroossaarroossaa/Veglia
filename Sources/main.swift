// Veglia (Italian for "vigil", a night kept awake by candlelight) — a menu bar app that
// keeps the Mac awake while Claude Code or another coding agent is working.
//
// Why: you walk away from the laptop while an agent keeps working (or keeps talking to
// you through a bot). On battery a MacBook sleeps a minute after the display goes dark,
// and the work stops. Veglia notices a running agent and holds an IOKit power assertion
// for exactly as long as it lives — the same mechanism as the system `caffeinate` tool,
// with an indicator in the menu bar.
//
// What it watches:
//   • known command-line agents (Claude Code, Codex CLI, Gemini CLI, …) open in a terminal,
//     even while they wait for a message, see AgentScan.swift; any can be unticked;
//   • any windowed app ticked under "Watch apps" (renders, exports);
//   • optionally any open terminal (off by default: many people keep a terminal open
//     all day, and the Mac would never sleep).
//
// No Xcode project: `Sources/*.swift`, built by `build.sh` with swiftc.

import Cocoa
import IOKit.pwr_mgt
import ServiceManagement

// UserDefaults keys.
private enum Pref {
    static let alwaysOn = "alwaysOn"              // stay awake always
    static let keepDisplay = "keepDisplay"        // keep the display on
    static let watched = "watchedApps"            // bundle ids of windowed apps to watch
    static let disabledAgents = "disabledAgents"  // ids from AgentScan.known the user unticked
    static let terminals = "watchTerminals"       // hold while any terminal is open
    static let lidMode = "lidMode"                // work with the lid closed (needs the system helper)
}

/// Terminal apps that count as "a terminal is open".
private let terminalBundles: Set<String> = [
    "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp",
    "com.mitchellh.ghostty", "org.alacritty", "io.alacritty", "net.kovidgoyal.kitty",
    "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.termius-dmg.mac",
]

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    fileprivate let menu = NSMenu()
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let agentsItem = NSMenuItem(title: L.t(.watchAgents), action: nil, keyEquivalent: "")
    private let agentsMenu = NSMenu()
    private let appsItem = NSMenuItem(title: L.t(.watchApps), action: nil, keyEquivalent: "")
    private let appsMenu = NSMenu()
    private let terminalsItem = NSMenuItem(title: L.t(.terminals), action: #selector(toggleTerminals), keyEquivalent: "")
    private let alwaysItem = NSMenuItem(title: L.t(.alwaysOn), action: #selector(toggleAlways), keyEquivalent: "")
    private let displayItem = NSMenuItem(title: L.t(.keepDisplay), action: #selector(toggleDisplay), keyEquivalent: "")
    private let lidItem = NSMenuItem(title: L.t(.lidMode), action: #selector(toggleLid), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: L.t(.launchAtLogin), action: #selector(toggleLogin), keyEquivalent: "")
    private let languageItem = NSMenuItem(title: L.t(.language), action: nil, keyEquivalent: "")
    private let languageMenu = NSMenu()
    private let batteryItem = NSMenuItem(title: L.t(.batteryMenu), action: nil, keyEquivalent: "")
    fileprivate let batteryMenu = NSMenu()
    private let supportItem = NSMenuItem(title: L.t(.support), action: #selector(openSupport), keyEquivalent: "")
    private let quitItem = NSMenuItem(title: L.t(.quit), action: #selector(quit), keyEquivalent: "q")

    // IOKit assertions. 0 means not held.
    private var systemAssertion: IOPMAssertionID = 0
    private var displayAssertion: IOPMAssertionID = 0
    private var holding = false
    private var holdingSince: Date?
    private var timer: Timer?

    // Who is currently keeping the Mac awake, for the status line.
    private var activeAgents: [String] = []
    private var runningWatched: [String] = []
    private var terminalOpen = false

    private var alwaysOn: Bool { UserDefaults.standard.bool(forKey: Pref.alwaysOn) }
    private var keepDisplay: Bool {
        // Off by default: the display dims as usual while the Mac keeps working,
        // which spares the battery.
        UserDefaults.standard.bool(forKey: Pref.keepDisplay)
    }
    private var watchTerminals: Bool { UserDefaults.standard.bool(forKey: Pref.terminals) }
    private var lidMode: Bool { UserDefaults.standard.bool(forKey: Pref.lidMode) }
    private var watched: [String] {
        get { UserDefaults.standard.stringArray(forKey: Pref.watched) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Pref.watched) }
    }
    private var disabledAgents: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Pref.disabledAgents) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Pref.disabledAgents) }
    }

    // Flag directory and flag file for the lid helper. The helper (root, launchd) watches
    // the directory: flag present → `pmset disablesleep 1`, absent → 0. See lid/install-helper.sh.
    private var flagDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        // A test build has its own bundle id and must not touch the flag of the installed copy.
        let id = Bundle.main.bundleIdentifier ?? "com.rosathings.veglia"
        return base.appendingPathComponent(id == "com.rosathings.veglia" ? "Veglia" : id, isDirectory: true)
    }
    private var flagFile: URL { flagDir.appendingPathComponent("lid-awake") }
    private var helperInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/com.rosathings.veglia.lid.plist")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.imagePosition = .imageOnly

        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())
        agentsItem.submenu = agentsMenu
        agentsMenu.delegate = self
        menu.addItem(agentsItem)
        appsItem.submenu = appsMenu
        appsMenu.delegate = self
        menu.addItem(appsItem)
        terminalsItem.target = self
        menu.addItem(terminalsItem)
        menu.addItem(.separator())
        for item in [alwaysItem, displayItem, lidItem, loginItem] {
            item.target = self
            menu.addItem(item)
        }
        batteryItem.submenu = batteryMenu
        batteryMenu.delegate = self
        menu.addItem(batteryItem)
        menu.addItem(.separator())
        // Language submenu: "Same as system" plus 20 languages by their native names. Built once.
        languageItem.submenu = languageMenu
        languageMenu.delegate = self
        let sys = NSMenuItem(title: L.t(.systemLanguage), action: #selector(pickLanguage(_:)), keyEquivalent: "")
        sys.target = self
        sys.representedObject = ""
        languageMenu.addItem(sys)
        languageMenu.addItem(.separator())
        for entry in L.names {
            let item = NSMenuItem(title: entry.native, action: #selector(pickLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.code
            languageMenu.addItem(item)
        }
        menu.addItem(languageItem)
        menu.addItem(.separator())
        supportItem.target = self
        menu.addItem(supportItem)
        quitItem.target = self
        menu.addItem(quitItem)
        menu.delegate = self
        statusItem.menu = menu
        applyLanguage()

        quitOnSIGTERM()
        addEditShortcuts()
        Alerts.shared.start()
        check()
        // Every 5 seconds see which agents and watched apps are alive. Cheap.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
        #if TESTING
        DispatchQueue.main.async { self.showForPicture() }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        release()
        // On quit the lid must put the Mac to sleep again, otherwise it could stay up all night.
        try? FileManager.default.removeItem(at: flagFile)
    }

    // MARK: — what we watch

    /// Ordinary windowed apps (what shows in the Dock), excluding Veglia itself.
    private func regularApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil
                && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }
    }

    /// Names of ticked apps that are running right now.
    private func watchedRunning() -> [String] {
        let ids = Set(watched)
        return regularApps()
            .filter { ids.contains($0.bundleIdentifier!) }
            .compactMap { $0.localizedName }
    }

    private func anyTerminalRunning() -> Bool {
        regularApps().contains { terminalBundles.contains($0.bundleIdentifier!) }
    }

    // MARK: — holding the system awake

    private func check() {
        // If `ps` fails, keep the previous answer: a hiccup must not put a working Mac to sleep.
        if let list = AgentScan.processList() {
            activeAgents = AgentScan.running(in: list, disabled: disabledAgents)
        }
        runningWatched = watchedRunning()
        terminalOpen = watchTerminals && anyTerminalRunning()
        var wanted = alwaysOn || !activeAgents.isEmpty || !runningWatched.isEmpty || terminalOpen
        let power = Power.read()
        let threshold = batteryAlerts.step(power, holding: wanted)
        var lastCall = false
        lastCall = applyLidGuard(power, &wanted)
        // One message at a time: the last call before sleep replaces the ordinary warning.
        if let percent = power?.percent, lastCall || threshold != nil {
            Alerts.shared.send(lastCall ? .sleep : .low, percent: percent)
        }
        if wanted && !holding { hold() }
        if !wanted && holding { release() }
        // The display setting may have changed on the fly: re-create the assertions.
        if holding && ((displayAssertion != 0) != keepDisplay) { release(); hold() }
        syncLidFlag()
        // The helper needs a moment to allow sleep again, so this waits for it across checks.
        if lidGuard.paused && !sleepRequested && !Power.sleepDisabled {
            sleepRequested = true
            Power.sleepNow()
        }
        updateIcon()
    }

    private var batteryAlerts = BatteryAlerts()

    private var lidGuard = LidGuard()
    private var sleepRequested = false
    private var termSignal: DispatchSourceSignal?

    /// Lets go of the Mac when the battery is nearly empty under a closed lid.
    /// True when the last warning before sleep is due.
    private func applyLidGuard(_ power: PowerReading?, _ wanted: inout Bool) -> Bool {
        let action = lidGuard.step(power, working: wanted && lidMode && helperInstalled, now: Date())
        if lidGuard.paused { wanted = false } else { sleepRequested = false }
        return action == .announce
    }

    /// The helper lets the Mac sleep once the process named in the flag is gone, so a crash
    /// cannot leave a closed Mac awake. Helpers installed by earlier versions lack this.
    private var helperCurrent: Bool {
        let script = try? String(contentsOfFile: "/Library/PrivilegedHelperTools/veglia-lid.sh", encoding: .utf8)
        return helperInstalled && (script?.contains("veglia-lid 2") ?? false)
    }

    /// `pkill` (used by the installer) skips applicationWillTerminate; quit properly instead.
    private func quitOnSIGTERM() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        termSignal = source
    }

    /// The lid-helper flag exists exactly while the lid mode is on and we are holding.
    /// So a closed Mac stays awake only during work, not around the clock.
    private func syncLidFlag() {
        let want = lidMode && holding && helperInstalled
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: flagFile.path)
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        if want {
            if (try? String(contentsOf: flagFile, encoding: .utf8)) != pid {
                try? fm.createDirectory(at: flagDir, withIntermediateDirectories: true)
                try? pid.write(to: flagFile, atomically: true, encoding: .utf8)
            }
            return
        }
        if want && !exists {
            try? fm.createDirectory(at: flagDir, withIntermediateDirectories: true)
            fm.createFile(atPath: flagFile.path, contents: Data())
        } else if !want && exists {
            try? fm.removeItem(at: flagFile)
        }
    }

    private func hold() {
        let reason = "Veglia: an agent or a watched app is running" as CFString
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &systemAssertion)
        // Refused by the system: do not light the candle, the next check tries again.
        guard result == kIOReturnSuccess else { systemAssertion = 0; return }
        if keepDisplay {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &displayAssertion)
        }
        holding = true
        holdingSince = Date()
    }

    private func release() {
        if systemAssertion != 0 { IOPMAssertionRelease(systemAssertion); systemAssertion = 0 }
        if displayAssertion != 0 { IOPMAssertionRelease(displayAssertion); displayAssertion = 0 }
        holding = false
        holdingSince = nil
    }

    // MARK: — appearance

    private func updateIcon() {
        // Our own candle (icons/menubar-candle.html): filled while watching, outline while
        // resting. A template image adapts to light and dark menu bars by itself.
        let name = holding ? "candle-on" : "candle-off"
        let image = Bundle.main.image(forResource: name)
        image?.isTemplate = true
        image?.size = NSSize(width: 20, height: 20)
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = !holding
        statusItem.button?.toolTip = holding ? L.t(.tipOn) : L.t(.tipOff)
    }

    /// Status line: who exactly is holding the Mac.
    private func statusText() -> String {
        if lidGuard.paused { return L.t(.batteryIdle) }
        guard holding else { return L.t(.idle) }
        var who = activeAgents + runningWatched
        if terminalOpen { who.append(L.t(.terminalName)) }
        var text: String
        if who.isEmpty {
            text = L.t(.manual)
        } else {
            let names = who.joined(separator: ", ")
            text = String(format: L.t(who.count == 1 ? .runningOne : .runningMany), names)
        }
        if let since = holdingSince {
            let minutes = Int(Date().timeIntervalSince(since) / 60)
            if minutes >= 1 { text += " · " + String(format: L.t(.minutes), minutes) }
        }
        return text
    }

    /// "Watch agents" submenu: every known agent with a tick; the ones running right now
    /// get a dot in front of the name.
    private func rebuildAgentsMenu() {
        agentsMenu.removeAllItems()
        let hint = NSMenuItem(title: L.t(.agentsHint), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        agentsMenu.addItem(hint)
        agentsMenu.addItem(.separator())
        let disabled = disabledAgents
        let active = Set(activeAgents)
        for agent in AgentScan.known {
            let title = (active.contains(agent.name) ? "● " : "") + agent.name
            let item = NSMenuItem(title: title, action: #selector(toggleAgent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = agent.id
            item.state = disabled.contains(agent.id) ? .off : .on
            agentsMenu.addItem(item)
        }
    }

    /// "Watch apps" submenu: running apps first, then ticked apps that are currently
    /// closed (so they can be unticked).
    private func rebuildAppsMenu() {
        appsMenu.removeAllItems()
        let hint = NSMenuItem(title: L.t(.watchHint), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        appsMenu.addItem(hint)
        appsMenu.addItem(.separator())

        let ids = Set(watched)
        let running = regularApps().sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        var seen = Set<String>()
        for app in running {
            let id = app.bundleIdentifier!
            seen.insert(id)
            let item = NSMenuItem(title: app.localizedName ?? id, action: #selector(toggleApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = ids.contains(id) ? .on : .off
            if let icon = app.icon {
                let small = icon.copy() as! NSImage
                small.size = NSSize(width: 18, height: 18)
                item.image = small
            }
            appsMenu.addItem(item)
        }
        let closed = watched.filter { !seen.contains($0) }
        if !closed.isEmpty {
            appsMenu.addItem(.separator())
            for id in closed {
                let name = (id.split(separator: ".").last).map(String.init) ?? id
                let item = NSMenuItem(title: name + " " + L.t(.closed), action: #selector(toggleApp(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = id
                item.state = .on
                appsMenu.addItem(item)
            }
        }
    }

    /// "Battery warnings" submenu: this Mac always, Telegram and a script when set up.
    private func rebuildBatteryMenu() {
        batteryMenu.removeAllItems()
        let add = { (title: String, action: Selector?, on: Bool) in
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = action == nil ? nil : self
            item.isEnabled = action != nil
            item.state = on ? .on : .off
            self.batteryMenu.addItem(item)
        }
        batteryMenu.autoenablesItems = false
        add(L.t(.batteryHint), nil, false)
        batteryMenu.addItem(.separator())
        add(L.t(.batteryMac), nil, true)
        add(L.t(.batteryTelegram), #selector(setUpTelegram), Alerts.shared.telegramOn)
        let script = Alerts.shared.script.map { ": " + ($0 as NSString).lastPathComponent } ?? ""
        add(script.isEmpty ? L.t(.batteryScript) : L.t(.batteryScript).replacingOccurrences(of: "…", with: "") + script,
            #selector(toggleScript), !script.isEmpty)
        batteryMenu.addItem(.separator())
        add(L.t(.batteryTest), #selector(testAlert), false)
    }

    /// A menu bar app has no Edit menu, and without one ⌘V does not work in text fields.
    private func addEditShortcuts() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let holder = NSMenuItem()
        holder.submenu = edit
        let main = NSMenu()
        main.addItem(holder)
        NSApp.mainMenu = main
    }

    /// Re-applies every title in the current language. Called at launch and after a language change.
    private func applyLanguage() {
        agentsItem.title = L.t(.watchAgents)
        appsItem.title = L.t(.watchApps)
        terminalsItem.title = L.t(.terminals)
        alwaysItem.title = L.t(.alwaysOn)
        displayItem.title = L.t(.keepDisplay)
        lidItem.title = L.t(.lidMode)
        loginItem.title = L.t(.launchAtLogin)
        languageItem.title = L.t(.language)
        languageMenu.items.first?.title = L.t(.systemLanguage)
        batteryItem.title = L.t(.batteryMenu)
        supportItem.title = L.t(.support)
        quitItem.title = L.t(.quit)
        updateIcon()
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === agentsMenu { rebuildAgentsMenu(); return }
        if menu === appsMenu { rebuildAppsMenu(); return }
        if menu === batteryMenu { rebuildBatteryMenu(); return }
        if menu === languageMenu {
            let current = L.override ?? ""
            for item in languageMenu.items { item.state = (item.representedObject as? String) == current ? .on : .off }
            return
        }
        check()
        statusLine.title = statusText()
        terminalsItem.state = watchTerminals ? .on : .off
        alwaysItem.state = alwaysOn ? .on : .off
        displayItem.state = keepDisplay ? .on : .off
        lidItem.state = (lidMode && helperInstalled) ? .on : .off
        if #available(macOS 13, *) {
            loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
            loginItem.isHidden = false
        } else {
            loginItem.isHidden = true
        }
    }

    // MARK: — menu actions

    @objc private func toggleAgent(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        var set = disabledAgents
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        disabledAgents = set
        check()
    }

    @objc private func toggleApp(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        var list = watched
        if let i = list.firstIndex(of: id) { list.remove(at: i) } else { list.append(id) }
        watched = list
        check()
    }

    @objc private func toggleTerminals() {
        UserDefaults.standard.set(!watchTerminals, forKey: Pref.terminals)
        check()
    }

    @objc private func pickLanguage(_ sender: NSMenuItem) {
        let code = sender.representedObject as? String ?? ""
        L.override = code.isEmpty ? nil : code
        applyLanguage()
    }

    /// Closed-lid mode. Turning on: warning → administrator password → helper install.
    /// Turning off: just drop the flag and the setting.
    @objc private func toggleLid() {
        if lidMode && helperInstalled {
            UserDefaults.standard.set(false, forKey: Pref.lidMode)
            check()
            return
        }
        let alert = NSAlert()
        alert.messageText = L.t(.lidWarnTitle)
        alert.informativeText = L.t(.lidWarnText)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L.t(.enable))
        alert.addButton(withTitle: L.t(.cancel))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let ready = helperCurrent
        if !ready && !installHelper() {
            let fail = NSAlert()
            fail.messageText = L.t(.lidFailed)
            fail.alertStyle = .critical
            fail.runModal()
            return
        }
        UserDefaults.standard.set(true, forKey: Pref.lidMode)
        check()
    }

    /// Installs the launchd daemon through the system password prompt (osascript
    /// "with administrator privileges"). The install script ships in the app resources.
    private func installHelper() -> Bool {
        guard let script = Bundle.main.path(forResource: "install-helper", ofType: "sh") else { return false }
        try? FileManager.default.createDirectory(at: flagDir, withIntermediateDirectories: true)
        let quoted = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let cmd = "/bin/sh \(quoted(script)) \(quoted(flagDir.path))"
        let source = "do shell script \"\(cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error = error { NSLog("Veglia: helper install failed: \(error)"); return false }
        return result != nil && helperInstalled
    }

    @objc private func setUpTelegram() {
        let token = NSSecureTextField(frame: NSRect(x: 0, y: 32, width: 300, height: 24))
        token.placeholderString = "Token"
        let chat = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        chat.placeholderString = "Chat ID"
        chat.stringValue = Alerts.shared.chat ?? ""
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 56))
        fields.addSubview(token)
        fields.addSubview(chat)
        token.nextKeyView = chat

        let alert = NSAlert()
        alert.messageText = "Telegram"
        alert.informativeText = L.t(.telegramText)
        alert.accessoryView = fields
        alert.addButton(withTitle: L.t(.save))
        alert.addButton(withTitle: L.t(.cancel))
        if Alerts.shared.telegramOn { alert.addButton(withTitle: L.t(.disconnect)) }
        alert.window.initialFirstResponder = token
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        if answer == .alertThirdButtonReturn { Alerts.shared.disconnectTelegram(); return }
        guard answer == .alertFirstButtonReturn else { return }

        // Kept only if a test message really arrives.
        let newToken = token.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let newChat = chat.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        Telegram.send("🕯 Veglia", token: newToken, chat: newChat) { ok in
            let saved = ok && Alerts.shared.connectTelegram(token: newToken, chat: newChat)
            let result = NSAlert()
            result.messageText = L.t(saved ? .telegramOK : .telegramFailed)
            result.alertStyle = saved ? .informational : .warning
            NSApp.activate(ignoringOtherApps: true)
            result.runModal()
        }
    }

    @objc private func toggleScript() {
        if Alerts.shared.script != nil { Alerts.shared.script = nil; return }
        let panel = NSOpenPanel()
        panel.message = L.t(.scriptHint)
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { Alerts.shared.script = url.path }
    }

    @objc private func testAlert() {
        Alerts.shared.send(.low, percent: Power.read()?.percent ?? 100)
    }

    @objc private func toggleAlways() {
        UserDefaults.standard.set(!alwaysOn, forKey: Pref.alwaysOn)
        check()
    }

    @objc private func toggleDisplay() {
        UserDefaults.standard.set(!keepDisplay, forKey: Pref.keepDisplay)
        check()
    }

    @objc private func toggleLogin() {
        guard #available(macOS 13, *) else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Veglia: could not change launch at login: \(error)")
        }
    }

    @objc private func openSupport() {
        if let url = URL(string: L.supportURL) { NSWorkspace.shared.open(url) }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

#if TESTING
extension AppDelegate {
    /// VEGLIA_SHOW=menu|battery pops the menu up for a few seconds and prints its window number.
    func showForPicture() {
        guard let what = ProcessInfo.processInfo.environment["VEGLIA_SHOW"] else { return }
        let target = what == "battery" ? batteryMenu : menu
        let timer = Timer(timeInterval: 1, repeats: false) { _ in
            let me = ProcessInfo.processInfo.processIdentifier
            let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            for w in all where w[kCGWindowOwnerPID as String] as? Int32 == me {
                print("WINDOW", w[kCGWindowNumber as String] ?? "", w[kCGWindowLayer as String] ?? "", w[kCGWindowBounds as String] ?? "")
            }
            fflush(stdout)
        }
        RunLoop.main.add(timer, forMode: .common)
        let close = Timer(timeInterval: 4, repeats: false) { _ in target.cancelTracking(); NSApp.terminate(nil) }
        RunLoop.main.add(close, forMode: .common)
        let top = NSScreen.main?.visibleFrame ?? .zero
        target.popUp(positioning: nil, at: NSPoint(x: top.minX + 40, y: top.maxY - 40), in: nil)
    }
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // no Dock icon, menu bar only
app.run()
