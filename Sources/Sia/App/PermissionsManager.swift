import Foundation
import AVFoundation
import Speech
import ApplicationServices
import CoreGraphics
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
        screenRecordingGranted = CGPreflightScreenCaptureAccess()

        let calStatus = EKEventStore.authorizationStatus(for: .event)
        calendarGranted = (calStatus == .fullAccess)

        let remStatus = EKEventStore.authorizationStatus(for: .reminder)
        remindersGranted = (remStatus == .fullAccess)
    }

    func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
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
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        microphoneGranted = granted
        return granted
    }

    func requestSpeechRecognition() async -> Bool {
        let granted = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
        speechRecognitionGranted = granted
        return granted
    }

    func requestAccessibilityPrompt() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
    }

    @discardableResult
    func requestScreenRecordingPrompt() -> Bool {
        let granted = CGRequestScreenCaptureAccess()
        screenRecordingGranted = granted || CGPreflightScreenCaptureAccess()
        return screenRecordingGranted
    }

    func requestCalendarAccess() async -> Bool {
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
