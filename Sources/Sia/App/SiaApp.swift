import Cocoa
import SwiftUI
import Combine
import ServiceManagement

@main
struct SiaEntryPoint {
    static func main() {
        let app = NSApplication.shared
        let delegate = SiaAppDelegate()
        app.delegate = delegate
        let menuBarOnly = UserDefaults.standard.bool(forKey: "sia.menuBarOnlyMode")
        app.setActivationPolicy(menuBarOnly ? .accessory : .regular)
        app.run()
    }
}

@MainActor
final class SiaAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var hasLaunchedOnce = false

    private let coordinator = SiaCoordinator.shared
    private let permissions = PermissionsManager.shared
    private let settings = SiaSettings.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        terminateOlderInstances()
        setupAppMenu()
        setupMenuBar()
        coordinator.start()

        coordinator.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                self?.updateMenuBarIcon(for: phase)
            }
            .store(in: &cancellables)

        settings.$menuBarOnlyMode
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { menuBarOnly in
                NSApp.setActivationPolicy(menuBarOnly ? .accessory : .regular)
            }
            .store(in: &cancellables)

        settings.$launchAtLogin
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                self?.applyLaunchAtLogin(enabled: enabled)
            }
            .store(in: &cancellables)

        // Reflect real macOS Login Item status in settings
        if Bundle.main.bundleIdentifier != nil {
            let status = SMAppService.mainApp.status
            if status == .enabled && !settings.launchAtLogin {
                settings.launchAtLogin = true
            }
        }

        if !settings.hasCompletedOnboarding || !permissions.allCorePermissionsGranted {
            openOnboardingWindow()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                self?.coordinator.summonListening(pushToTalk: false)
            }
        }
        hasLaunchedOnce = true
    }

    /// Cleanly terminates any older running instance of Sia so relaunching never creates duplicate icons or mic conflicts.
    private func terminateOlderInstances() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        for app in running where app.processIdentifier != myPID {
            app.terminate()
        }
    }

    /// Clicking Sia in the Dock, Launchpad, or /Applications activates Sia immediately!
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard hasLaunchedOnce else { return true }
        if !permissions.allCorePermissionsGranted {
            openOnboardingWindow()
        } else if coordinator.isHUDVisible {
            coordinator.dismissHUD()
        } else {
            coordinator.summonListening(pushToTalk: false)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
    }

    private func applyLaunchAtLogin(enabled: Bool) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("[Sia] Launch at Login update failed: %@", error.localizedDescription)
        }
    }

    // MARK: - Native macOS Application Menu Bar (Sia, Settings ⌘,, Quit ⌘Q)

    private func setupAppMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "Sia")
        appMenu.addItem(withTitle: "Talk to Sia", action: #selector(menuSummonListening), keyEquivalent: " ")
        appMenu.addItem(withTitle: "Type to Sia", action: #selector(menuSummonTyping), keyEquivalent: "k")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Sia", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        // Standard Edit menu so Copy/Paste/Select All work inside Settings & Follow-up box
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuSummonListening() {
        coordinator.summonListening(pushToTalk: false)
    }

    @objc private func menuSummonTyping() {
        coordinator.summonTypingMode()
    }

    @objc private func menuOpenSettings() {
        openSettingsWindow()
    }

    // MARK: - Top Status Bar Iris Icon & Pop-Up

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = Self.makeSiaMenuBarIcon(active: false)
            button.toolTip = "Sia — Say “Sia” / “Hey Sia”, click Dock icon, or press ⌥⌥"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        statusItem = item

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.appearance = NSAppearance(named: .darkAqua)
        let hostingController = NSHostingController(
            rootView: MenuBarPopoverView(
                coordinator: coordinator,
                settings: settings,
                permissions: permissions,
                onOpenSettings: { [weak self] in self?.openSettingsWindow() },
                onOpenOnboarding: { [weak self] in self?.openOnboardingWindow() },
                onClosePopover: { [weak self] in self?.popover?.performClose(nil) }
            )
        )
        hostingController.sizingOptions = [.preferredContentSize]
        pop.contentViewController = hostingController
        popover = pop
    }

    private func updateMenuBarIcon(for phase: AssistantPhase) {
        guard let button = statusItem?.button else { return }
        button.image = Self.makeSiaMenuBarIcon(active: phase.isActive)
    }

    /// Custom-crafted minimalist monochrome vector icon (concentric Sia iris orb) — crisp on Retina displays.
    private static func makeSiaMenuBarIcon(active: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)

            let outerRadius: CGFloat = active ? 7.4 : 6.8
            let outerRing = NSBezierPath(
                ovalIn: NSRect(
                    x: center.x - outerRadius,
                    y: center.y - outerRadius,
                    width: outerRadius * 2,
                    height: outerRadius * 2
                )
            )
            outerRing.lineWidth = active ? 1.55 : 1.35
            NSColor.black.withAlphaComponent(active ? 1.0 : 0.92).setStroke()
            outerRing.stroke()

            if active {
                let midRadius: CGFloat = 4.6
                let midRing = NSBezierPath(
                    ovalIn: NSRect(
                        x: center.x - midRadius,
                        y: center.y - midRadius,
                        width: midRadius * 2,
                        height: midRadius * 2
                    )
                )
                midRing.lineWidth = 1.05
                NSColor.black.withAlphaComponent(0.65).setStroke()
                midRing.stroke()

                let coreRadius: CGFloat = 2.3
                let core = NSBezierPath(
                    ovalIn: NSRect(
                        x: center.x - coreRadius,
                        y: center.y - coreRadius,
                        width: coreRadius * 2,
                        height: coreRadius * 2
                    )
                )
                NSColor.black.setFill()
                core.fill()
            } else {
                let coreRadius: CGFloat = 2.65
                let core = NSBezierPath(
                    ovalIn: NSRect(
                        x: center.x - coreRadius,
                        y: center.y - coreRadius,
                        width: coreRadius * 2,
                        height: coreRadius * 2
                    )
                )
                NSColor.black.setFill()
                core.fill()

                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: 4.8, startAngle: 20, endAngle: 125, clockwise: false)
                arc.lineWidth = 1.0
                arc.lineCapStyle = .round
                NSColor.black.withAlphaComponent(0.55).setStroke()
                arc.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button, let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            permissions.refresh()
            Task { await coordinator.brain.refreshOllamaStatus() }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func openSettingsWindow() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 470),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sia Settings"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: SettingsView(
                coordinator: coordinator,
                settings: settings,
                permissions: permissions
            )
        )
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openOnboardingWindow() {
        if let existing = onboardingWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 460),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Sia"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: OnboardingView(
                coordinator: coordinator,
                permissions: permissions,
                onFinish: { [weak self] in
                    self?.onboardingWindow?.close()
                }
            )
        )
        onboardingWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
