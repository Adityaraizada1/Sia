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
final class SiaAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var hasLaunchedOnce = false
    private lazy var idleStatusIcon: NSImage = Self.makeSiaMenuBarIcon(active: false)
    private lazy var activeStatusIcon: NSImage = Self.makeSiaMenuBarIcon(active: true)

    private let coordinator = SiaCoordinator.shared
    private let permissions = PermissionsManager.shared
    private let settings = SiaSettings.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        terminateOlderInstances()
        setupAppMenu()
        setupMenuBar()
        coordinator.start()

        coordinator.$phase
            .map(\.isActive)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] active in
                self?.updateMenuBarIcon(active: active)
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

        // Reflect real macOS Login Item status bidirectionally in settings
        if Bundle.main.bundleIdentifier != nil {
            let isEnabled = (SMAppService.mainApp.status == .enabled)
            if settings.launchAtLogin != isEnabled {
                settings.launchAtLogin = isEnabled
            }
        }

        // Only show first-run onboarding if the user hasn't completed onboarding yet.
        // Never nag with the "Welcome to Sia" permission sheet on subsequent launches once completed!
        if !settings.hasCompletedOnboarding {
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
        if !settings.hasCompletedOnboarding {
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

    // MARK: - Top Status Bar Icon & Pop-Up

    private func setupMenuBar() {
        // Use fixed squareLength so the status item NEVER shifts or glitches neighboring menu bar icons!
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = idleStatusIcon
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.toolTip = "Sia — Say “Sia” / “Hey Sia”, click Dock icon, or press ⌥⌥"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        statusItem = item

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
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

    private func updateMenuBarIcon(active: Bool) {
        guard let button = statusItem?.button else { return }
        let target = active ? activeStatusIcon : idleStatusIcon
        if button.image !== target {
            button.image = target
        }
    }

    /// Pre-rendered bitmap-backed monochrome template icon (crisp on macOS Liquid Glass & Retina menu bars,
    /// with identical fixed 18×18 bounds and pure solid alpha so template compositing never glitches).
    private static func makeSiaMenuBarIcon(active: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 36,
            pixelsHigh: 36,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )

        if let rep {
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                ctx.shouldAntialias = true
                NSColor.clear.setFill()
                NSRect(origin: .zero, size: size).fill()

                let center = NSPoint(x: 9.0, y: 9.0)
                let outerRadius: CGFloat = 6.5
                let outerRing = NSBezierPath(
                    ovalIn: NSRect(
                        x: center.x - outerRadius,
                        y: center.y - outerRadius,
                        width: outerRadius * 2,
                        height: outerRadius * 2
                    )
                )
                outerRing.lineWidth = active ? 1.75 : 1.45
                NSColor.black.setStroke()
                outerRing.stroke()

                let coreRadius: CGFloat = active ? 3.2 : 2.3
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
            }
            NSGraphicsContext.restoreGraphicsState()

            let img = NSImage(size: size)
            img.addRepresentation(rep)
            img.isTemplate = true
            return img
        }

        // Safe SF Symbol fallback
        let symbol = NSImage(
            systemSymbolName: active ? "waveform.circle.fill" : "waveform.circle",
            accessibilityDescription: "Sia"
        ) ?? NSImage(size: size)
        symbol.isTemplate = true
        return symbol
    }

    func popoverWillShow(_ notification: Notification) {
        coordinator.isMenuPopoverOpen = true
    }

    func popoverDidClose(_ notification: Notification) {
        coordinator.isMenuPopoverOpen = false
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button, let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            permissions.refresh()
            Task { await coordinator.brain.refreshOllamaStatus() }
            coordinator.isMenuPopoverOpen = true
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
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 550),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Sia Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.13, alpha: 1.0)
        window.minSize = NSSize(width: 660, height: 490)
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
