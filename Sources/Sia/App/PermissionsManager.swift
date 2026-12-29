import Foundation
import AVFoundation
import Speech
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit
import EventKit
import AppKit

@MainActor
final class PermissionsManager: ObservableObject {
    static let shared = PermissionsManager()

    @Published var microphoneGranted: Bool = false
    @Published var speechRecognitionGranted: Bool = false
    @Published var accessibilityGranted: Bool = false
    @Published var screenRecordingGranted: Bool = false
    @Published var calendarGranted: Bool = false
    @Published var remindersGranted: Bool = false

    private var pollTimer: Timer?
    private var isProbingScreenLive = false

    var allCorePermissionsGranted: Bool {
        microphoneGranted && speechRecognitionGranted && accessibilityGranted
    }

    private init() {
        refresh()
    }

    func refresh() {
        microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speechRecognitionGranted = SFSpeechRecognizer.authorizationStatus() == .authorized
        accessibilityGranted = AXIsProcessTrusted()

        if CGPreflightScreenCaptureAccess() {
            screenRecordingGranted = true
        } else {
            // On macOS 15+, CGPreflightScreenCaptureAccess() stays stale as false until app relaunch
            // even after permission is toggled ON in System Settings. Probe ScreenCaptureKit live!
            probeScreenRecordingLive()
        }

        let calStatus = EKEventStore.authorizationStatus(for: .event)
        calendarGranted = (calStatus == .fullAccess)

        let remStatus = EKEventStore.authorizationStatus(for: .reminder)
        remindersGranted = (remStatus == .fullAccess)
    }

    /// Live ScreenCaptureKit check that accurately detects Screen Recording permission even before relaunch.
    func probeScreenRecordingLive() {
        guard !isProbingScreenLive else { return }
        isProbingScreenLive = true
        Task { [weak self] in
            defer { Task { @MainActor in self?.isProbingScreenLive = false } }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let granted = !content.displays.isEmpty
                await MainActor.run {
                    self?.screenRecordingGranted = granted || CGPreflightScreenCaptureAccess()
                }
            } catch {
                await MainActor.run {
                    self?.screenRecordingGranted = CGPreflightScreenCaptureAccess()
                }
            }
        }
    }

    func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func requestMicrophone() async -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        microphoneGranted = granted
        return granted
    }

    func requestSpeechRecognition() async -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let granted = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
        speechRecognitionGranted = granted
        return granted
    }

    func requestAccessibilityPrompt() {
        NSApp.activate(ignoringOtherApps: true)
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
    }

    @discardableResult
    func requestScreenRecordingPrompt() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let granted = CGRequestScreenCaptureAccess()
        if granted || CGPreflightScreenCaptureAccess() {
            screenRecordingGranted = true
            return true
        }
        probeScreenRecordingLive()
        return screenRecordingGranted
    }

    func requestCalendarAccess() async -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let store = EKEventStore()
        do {
            let granted = try await store.requestFullAccessToEvents()
            calendarGranted = granted
            return granted
        } catch {
            refresh()
            return calendarGranted
        }
    }

    func requestRemindersAccess() async -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let store = EKEventStore()
        do {
            let granted = try await store.requestFullAccessToReminders()
            remindersGranted = granted
            return granted
        } catch {
            refresh()
            return remindersGranted
        }
    }

    /// Resets stale macOS TCC signature entries for `com.sia.assistant` (useful after ad-hoc rebuilds
    /// when a System Settings toggle appears ON but macOS still remembers an older binary hash).
    func resetStaleTCCEntries() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        for service in ["ScreenCapture", "Accessibility"] {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            proc.arguments = ["reset", service, bundleID]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
        }
        refresh()
    }

    /// Cleanly relaunches Sia.app so macOS WindowServer picks up newly toggled Screen Recording / Accessibility grants.
    func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 0.5 && open \"\(bundleURL.path)\""]
        try? proc.run()
        NSApp.terminate(nil)
    }

    func openSystemSettings(pane: SettingsPane) {
        let urlString: String
        switch pane {
        case .microphone:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .speech:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        case .accessibility:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .automation:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        case .screenRecording:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .calendars:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
        case .reminders:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    enum SettingsPane {
        case microphone
        case speech
        case accessibility
        case automation
        case screenRecording
        case calendars
        case reminders
    }
}
