import Foundation
import Cocoa
import CoreGraphics

/// Monitors the macOS Option (⌥) key globally with zero shortcut conflicts.
/// Supports Smart Mode (Double-tap ⌥ to toggle + Hold ⌥ for Push-to-Talk), Single-Tap, and Hold-Only.
final class OptionKeyMonitor {
    var modeProvider: () -> OptionKeyTriggerMode = { .smart }
    var isHUDVisibleProvider: () -> Bool = { false }
    var globalQuickTypeEnabledProvider: () -> Bool = { true }

    var onToggleListening: (() -> Void)?
    var onPushToTalkStart: (() -> Void)?
    var onPushToTalkEnd: (() -> Void)?
    var onQuickTypeSummon: (() -> Void)?
    var onEscapePressed: (() -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var localMonitor: Any?

    // Option key state
    private var isOptionDown = false
    private var otherKeyPressedDuringOption = false
    private var optionDownTime: TimeInterval = 0
    private var lastCleanTapReleaseTime: TimeInterval = 0
    private var isPushToTalkActive = false
    private var holdWorkItem: DispatchWorkItem?

    private let doubleTapWindow: TimeInterval = 0.36
    private let smartHoldDelay: TimeInterval = 0.38
    private let holdOnlyDelay: TimeInterval = 0.24
    private let maxTapDuration: TimeInterval = 0.35

    private let leftOptionKeyCode: Int64 = 58
    private let rightOptionKeyCode: Int64 = 61
    private let spaceKeyCode: Int64 = 49
    private let escapeKeyCode: Int64 = 53

    var isRunningGlobalTap: Bool {
        eventTap != nil
    }

    func start() {
        stop()

        // Try active CGEvent tap first so ⌥+Space and HUD-dismiss Esc can be swallowed cleanly
        // (prevents injecting non-breaking spaces or stray Esc into the user's focused app).
        // Falls back to .listenOnly if active tap creation is restricted.
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let createdTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<OptionKeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handleCGEvent(type: type, event: event)
            },
            userInfo: refcon
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<OptionKeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handleCGEvent(type: type, event: event)
            },
            userInfo: refcon
        )

        if let tap = createdTap {
            eventTap = tap
            runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            if let source = runLoopSource {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CGEvent.tapEnable(tap: tap, enable: true)
        } else {
            // Fallback: local monitor so Option & Escape still work when app windows are focused
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
                self?.handleFallbackNSEvent(event)
                return event
            }
        }
    }

    func stop() {
        holdWorkItem?.cancel()
        holdWorkItem = nil
        isOptionDown = false
        isPushToTalkActive = false

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
        }
        eventTap = nil
        runLoopSource = nil

        if let local = localMonitor {
            NSEvent.removeMonitor(local)
            localMonitor = nil
        }
    }

    deinit {
        stop()
    }

    // MARK: - Event Handling

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        // Never intercept Sia's own synthetic keyboard events posted by the Computer-Use Agent
        if event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier) {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            if keyCode == escapeKeyCode && isHUDVisibleProvider() {
                DispatchQueue.main.async { [weak self] in
                    self?.onEscapePressed?()
                }
                return nil
            }
            // Global ⌥ + Space triggers Spotlight-style Quick Type bar from anywhere on macOS!
            if keyCode == spaceKeyCode && isOptionDown && globalQuickTypeEnabledProvider() {
                let flags = event.flags
                let otherMods = flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskShift)
                if !otherMods {
                    otherKeyPressedDuringOption = true
                    holdWorkItem?.cancel()
                    holdWorkItem = nil
                    isPushToTalkActive = false
                    DispatchQueue.main.async { [weak self] in
                        self?.onQuickTypeSummon?()
                    }
                    return nil
                }
            }
            if isOptionDown {
                cancelCurrentOptionGesture()
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            let flags = event.flags
            let isOptionKeyCode = (keyCode == leftOptionKeyCode || keyCode == rightOptionKeyCode)
            let optionCurrentlyPressed = flags.contains(.maskAlternate)
            let otherModifiersPressed = flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskShift)

            if otherModifiersPressed && isOptionDown {
                cancelCurrentOptionGesture()
                return Unmanaged.passUnretained(event)
            }

            if isOptionKeyCode {
                processOptionTransition(pressed: optionCurrentlyPressed, otherModifiers: otherModifiersPressed)
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleFallbackNSEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if Int64(event.keyCode) == escapeKeyCode && isHUDVisibleProvider() {
                onEscapePressed?()
            }
            if Int64(event.keyCode) == spaceKeyCode && isOptionDown && globalQuickTypeEnabledProvider() {
                let otherMods = !event.modifierFlags.intersection([.command, .control, .shift]).isEmpty
                if !otherMods {
                    otherKeyPressedDuringOption = true
                    holdWorkItem?.cancel()
                    holdWorkItem = nil
                    isPushToTalkActive = false
                    onQuickTypeSummon?()
                    return
                }
            }
            if isOptionDown {
                cancelCurrentOptionGesture()
            }
            return
        }

        if event.type == .flagsChanged {
            let keyCode = Int64(event.keyCode)
            guard keyCode == leftOptionKeyCode || keyCode == rightOptionKeyCode else { return }
            let optionPressed = event.modifierFlags.contains(.option)
            let otherMods = !event.modifierFlags.intersection([.command, .control, .shift]).isEmpty
            if otherMods && isOptionDown {
                cancelCurrentOptionGesture()
                return
            }
            processOptionTransition(pressed: optionPressed, otherModifiers: otherMods)
        }
    }

    private func cancelCurrentOptionGesture() {
        otherKeyPressedDuringOption = true
        holdWorkItem?.cancel()
        holdWorkItem = nil
        if isPushToTalkActive {
            isPushToTalkActive = false
            DispatchQueue.main.async { [weak self] in
                self?.onPushToTalkEnd?()
            }
        }
    }

    private func processOptionTransition(pressed: Bool, otherModifiers: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let mode = modeProvider()

        if pressed && !isOptionDown {
            guard !otherModifiers else { return }
            isOptionDown = true
            otherKeyPressedDuringOption = false
            isPushToTalkActive = false
            optionDownTime = now

            // Schedule hold-to-talk trigger for Smart and Hold-Only modes
            if mode == .smart || mode == .holdOnly {
                let delay = (mode == .holdOnly) ? holdOnlyDelay : smartHoldDelay
                let item = DispatchWorkItem { [weak self] in
                    guard let self, self.isOptionDown, !self.otherKeyPressedDuringOption else { return }
                    self.isPushToTalkActive = true
                    self.lastCleanTapReleaseTime = 0
                    self.onPushToTalkStart?()
                }
                holdWorkItem?.cancel()
                holdWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            }
        } else if !pressed && isOptionDown {
            isOptionDown = false
            holdWorkItem?.cancel()
            holdWorkItem = nil

            let duration = now - optionDownTime

            if isPushToTalkActive {
                isPushToTalkActive = false
                DispatchQueue.main.async { [weak self] in
                    self?.onPushToTalkEnd?()
                }
                return
            }

            // Ignore if user pressed another key (e.g. Option+Backspace, Option+E) or held too long without PTT
            guard !otherKeyPressedDuringOption, duration < maxTapDuration else {
                return
            }

            switch mode {
            case .singleTap:
                DispatchQueue.main.async { [weak self] in
                    self?.onToggleListening?()
                }
            case .smart:
                if now - lastCleanTapReleaseTime <= doubleTapWindow {
                    lastCleanTapReleaseTime = 0
                    DispatchQueue.main.async { [weak self] in
                        self?.onToggleListening?()
                    }
                } else {
                    lastCleanTapReleaseTime = now
                }
            case .holdOnly:
                break
            }
        }
    }
}
