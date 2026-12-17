import AppKit
import ApplicationServices
import AXBridge
import Bar
import Config
import ServiceManagement
import WMCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var controller: WindowManagerController?
    private var permissionPollTimer: Timer?
    private var onboarding: OnboardingWindow?
    private var pauseItem: NSMenuItem?
    private var centerParkedItem: NSMenuItem?
    private var scratchpadItem: NSMenuItem?
    private var loginItem: NSMenuItem?
    private var scratchpadVisible = false
    private var scratchpadConfigured = false
    private var updateTimer: Timer?
    private var availableUpdate: String?
    private var tilingPaused = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = AppDelegate.menubarIcon(paused: false)
        statusItem.button?.imagePosition = .imageLeft
        buildMenu()
        startWhenTrusted()
        if ConfigLoader.load().config.general.updateCheck {
            scheduleUpdateChecks()
        }
    }

    private func scheduleUpdateChecks() {
        let check = { [weak self] in
            UpdateChecker.check { version in
                ancreLog("ancre: update %@ available", version)
                self?.availableUpdate = version
                self?.buildMenu()
                self?.refreshIcon()
            }
        }
        check()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { _ in check() }
    }

    @objc private func openReleasePage() {
        NSWorkspace.shared.open(UpdateChecker.releasesURL)
    }

    private func refreshIcon() {
        statusItem.button?.image = AppDelegate.menubarIcon(paused: tilingPaused, updateAvailable: availableUpdate != nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stop()
    }

    /// Brand menubar mark drawn from the AncreMenuTemplate.svg geometry
    /// (22x22: two corner brackets + center diamond). Normal state is a
    /// template image so macOS tints it; paused turns the diamond brand
    /// danger red, an available update turns the top-left bracket green
    /// (either swaps to non-template; the rest follows labelColor,
    /// resolved per appearance at draw time).
    static func menubarIcon(paused: Bool, updateAvailable: Bool = false) -> NSImage {
        let template = !paused && !updateAvailable
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            let s = rect.width / 22.0
            func polygon(_ points: [(CGFloat, CGFloat)]) -> NSBezierPath {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: points[0].0 * s, y: points[0].1 * s))
                for point in points.dropFirst() {
                    path.line(to: NSPoint(x: point.0 * s, y: point.1 * s))
                }
                path.close()
                return path
            }
            let base: NSColor = template ? .black : .labelColor
            let topLeftBracket = polygon([(4, 4), (11, 4), (11, 6), (6, 6), (6, 11), (4, 11)])
            let bottomRightBracket = polygon([(18, 18), (11, 18), (11, 16), (16, 16), (16, 11), (18, 11)])
            let diamond = polygon([(11, 7), (15, 11), (11, 15), (7, 11)])
            (updateAvailable ? NSColor.systemGreen : base).setFill()
            topLeftBracket.fill()
            base.setFill()
            bottomRightBracket.fill()
            (paused ? NSColor(red: 1.0, green: 0.384, blue: 0.384, alpha: 1.0) : base).setFill()
            diamond.fill()
            return true
        }
        image.isTemplate = template
        return image
    }

    /// Rebuilt after the controller starts so titles use the config language.
    private func buildMenu() {
        let menu = NSMenu()
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).map { " \($0)" } ?? ""
        menu.addItem(NSMenuItem(title: "ancre\(version)", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())

        if let version = availableUpdate {
            let update = NSMenuItem(title: L10n.updateAvailable(version), action: #selector(openReleasePage), keyEquivalent: "")
            update.target = self
            menu.addItem(update)
            menu.addItem(.separator())
        }

        if controller != nil {
            let pause = NSMenuItem(title: L10n.pauseTiling, action: #selector(togglePause), keyEquivalent: "p")
            pause.target = self
            menu.addItem(pause)
            pauseItem = pause

            // Only meaningful while paused: tiling would re-park them anyway.
            let center = NSMenuItem(title: L10n.centerParkedWindows, action: #selector(centerParkedWindows), keyEquivalent: "")
            center.target = self
            center.isHidden = !tilingPaused
            menu.addItem(center)
            centerParkedItem = center

            let retile = NSMenuItem(title: L10n.retile, action: #selector(retile), keyEquivalent: "")
            retile.target = self
            menu.addItem(retile)

            // Frontmost app at menu-open time is the one the user was in —
            // opening a status-item menu doesn't activate ancre.
            let adopt = NSMenuItem(title: L10n.adoptWindow, action: #selector(adoptWindow), keyEquivalent: "a")
            adopt.target = self
            menu.addItem(adopt)

            let switcher = NSMenuItem(title: L10n.switcher, action: #selector(showSwitcher), keyEquivalent: "")
            switcher.target = self
            menu.addItem(switcher)

            menu.addItem(.separator())

            // Same toggle as hyper+s; the title says which app and whether
            // it's running, the tooltip explains what a scratchpad is.
            let scratchpad = NSMenuItem(title: "", action: #selector(toggleScratchpad), keyEquivalent: "s")
            scratchpad.target = self
            scratchpad.toolTip = L10n.scratchpadTooltip
            menu.addItem(scratchpad)
            scratchpadItem = scratchpad
            refreshScratchpadItem()

            menu.addItem(.separator())

            // Monitors with their stable ids — click copies the id for the
            // [workspaces] config section.
            let monitorsItem = NSMenuItem(title: L10n.monitors, action: nil, keyEquivalent: "")
            let monitorsMenu = NSMenu()
            for display in DisplayManager.current() {
                let item = NSMenuItem(title: "\(display.name) — \(display.id)", action: #selector(copyMonitorID(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = display.id
                monitorsMenu.addItem(item)
            }
            monitorsItem.submenu = monitorsMenu
            menu.addItem(monitorsItem)

            menu.addItem(.separator())

            let openConfig = NSMenuItem(title: L10n.openConfig, action: #selector(openConfig), keyEquivalent: "")
            openConfig.target = self
            menu.addItem(openConfig)

            let reload = NSMenuItem(title: L10n.reloadConfig, action: #selector(reloadConfig), keyEquivalent: "r")
            reload.target = self
            menu.addItem(reload)

            menu.addItem(.separator())
        }
        // launchd (via SMAppService) is the single source of truth for the
        // login item — no config key to drift out of sync with it.
        let login = NSMenuItem(title: L10n.startAtLogin, action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        menu.addItem(login)
        loginItem = login
        refreshLoginItem()
        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu
    }

    /// Title/state of the scratchpad item, refreshed every time the menu opens
    /// (the app can start or quit between openings).
    private func refreshScratchpadItem() {
        guard let item = scratchpadItem else { return }
        let bundleID = ConfigLoader.load().config.scratchpad?.app
        let name = bundleID.flatMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleName"] as? String } ?? id
        }
        let running = bundleID.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } ?? false
        item.title = L10n.scratchpad(app: name, running: running)
        item.state = scratchpadVisible ? .on : .off
        scratchpadConfigured = bundleID != nil
    }

    /// `.requiresApproval` = the user turned ancre off in System Settings;
    /// register() can't override that, so say so in the tooltip instead.
    private func refreshLoginItem() {
        guard let item = loginItem else { return }
        let status = SMAppService.mainApp.status
        item.state = status == .enabled ? .on : .off
        item.toolTip = status == .requiresApproval ? L10n.startAtLoginBlocked : nil
    }

    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            ancreLog("ancre: login item toggle failed: \(error.localizedDescription)")
        }
        refreshLoginItem()
    }

    @objc private func toggleScratchpad() {
        controller?.toggleScratchpadFromMenu()
    }

    @objc private func togglePause() {
        controller?.toggleTilingPause()
    }

    @objc private func centerParkedWindows() {
        controller?.centerParkedWindowsFromMenu()
    }

    @objc private func retile() {
        controller?.retile()
    }

    @objc private func adoptWindow() {
        controller?.adoptWindowFromMenu()
    }

    @objc private func showSwitcher() {
        controller?.showSwitcherFromMenu()
    }

    @objc private func copyMonitorID(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
    }

    @objc private func openConfig() {
        NSWorkspace.shared.open(ConfigLoader.userConfigURL)
    }

    @objc private func reloadConfig() {
        controller?.reloadConfig()
    }

    /// Everything granted = start silently; anything missing = show the
    /// onboarding window and start only after the user hits Start there.
    private func startWhenTrusted() {
        // The onboarding renders before the controller sets the language.
        L10n.language = ConfigLoader.load().config.general.language
        let status = PermissionsModel.check()
        // `--onboarding` forces the window even with permissions granted
        // (testing, screenshots).
        let forced = CommandLine.arguments.contains("--onboarding")
        if !forced, status.accessibility && status.input {
            startWindowManager()
            return
        }
        ancreLog("ancre: permissions missing, showing onboarding")
        onboarding = OnboardingWindow()
        onboarding?.show { [weak self] in
            self?.onboarding = nil
            self?.startWindowManager()
        }
    }

    private func startWindowManager() {
        let (config, warnings) = ConfigLoader.load()
        warnings.forEach { ancreLog("ancre: %@", $0) }
        let controller = WindowManagerController(config: config)
        controller.onTilingPausedChanged = { [weak self] paused in
            self?.pauseItem?.state = paused ? .on : .off
            self?.centerParkedItem?.isHidden = !paused
            // Paused tiling is visible at a glance: the anchor diamond
            // in the menubar mark turns red.
            self?.tilingPaused = paused
            self?.refreshIcon()
        }
        controller.onScratchpadVisibleChanged = { [weak self] visible in
            self?.scratchpadVisible = visible
            self?.refreshScratchpadItem()
        }
        controller.start()
        self.controller = controller
        buildMenu() // full menu, localized per config
        ancreLog("ancre: window manager started")
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshScratchpadItem()
        refreshLoginItem()
    }

    /// Only the scratchpad item can be inert — an unconfigured scratchpad is
    /// shown (with its tooltip explaining the feature) but not clickable.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item !== scratchpadItem || scratchpadConfigured
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
