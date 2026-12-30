import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

struct SelectedTextContext {
    let text: String
    let sourceAppName: String
    let sourceApp: NSRunningApplication?
    let captureMethod: String
}

/// Reads currently highlighted text from any macOS app (via Accessibility API with a safe
/// pasteboard-preserving Cmd+C fallback for Electron/Chrome/VS Code) and supports inserting
/// or replacing the selection directly back into the active app!
@MainActor
final class SelectedTextService {
    static let shared = SelectedTextService()

    private init() {}

    /// Captures highlighted text from the user's currently focused external app.
    func captureSelectedText(from targetApp: NSRunningApplication?) async -> SelectedTextContext? {
        let app = targetApp ?? frontmostExternalApp()
        let appName = app?.localizedName ?? "Active App"

        // 1. Fast zero-side-effect Accessibility API lookup
        if AXIsProcessTrusted(), let axText = readSelectedTextViaAccessibility(targetApp: app), !axText.isEmpty {
            return SelectedTextContext(
                text: axText,
                sourceAppName: appName,
                sourceApp: app,
                captureMethod: "Accessibility"
            )
        }

        // 2. Pasteboard-preserving Cmd+C fallback for browsers / Electron apps (Chrome, Arc, VS Code, Notion, Slack)
        if AXIsProcessTrusted(), let copiedText = await copySelectionPreservingPasteboard(targetApp: app), !copiedText.isEmpty {
            return SelectedTextContext(
                text: copiedText,
                sourceAppName: appName,
                sourceApp: app,
                captureMethod: "Selection"
            )
        }

        return nil
    }

    /// Pastes replacement text directly into the target app, restoring the user's previous clipboard afterwards.
    @discardableResult
    func replaceSelection(with newText: String, in targetApp: NSRunningApplication?) async -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let pb = NSPasteboard.general
        let savedSnapshot = snapshotPasteboard(pb)

        pb.clearContents()
        pb.setString(newText, forType: .string)

        if let targetApp, !targetApp.isTerminated {
            targetApp.unhide()
            targetApp.activate(options: [.activateAllWindows])
            try? await Task.sleep(nanoseconds: 140_000_000)
        }

        // Send Cmd+V
        postCommandKey(keyCode: 9) // 'v'

        // Restore original clipboard after target app reads the pasteboard
        try? await Task.sleep(nanoseconds: 380_000_000)
        restorePasteboard(pb, from: savedSnapshot)
        return true
    }

    func frontmostExternalApp() -> NSRunningApplication? {
        let myPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            return front
        }
        return nil
    }

    // MARK: - Accessibility Selected Text

    private func readSelectedTextViaAccessibility(targetApp: NSRunningApplication?) -> String? {
        var focusedElementRef: CFTypeRef?

        if let pid = targetApp?.processIdentifier {
            let appElement = AXUIElementCreateApplication(pid)
            let err = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElementRef)
            if err != .success {
                focusedElementRef = nil
            }
        }

        if focusedElementRef == nil {
            let systemWide = AXUIElementCreateSystemWide()
            let err = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedElementRef)
            guard err == .success else { return nil }
        }

        guard let focusedElement = focusedElementRef else { return nil }
        var selectedRef: CFTypeRef?
        let selErr = AXUIElementCopyAttributeValue(focusedElement as! AXUIElement, kAXSelectedTextAttribute as CFString, &selectedRef)
        guard selErr == .success, let text = selectedRef as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Safe Pasteboard-Preserving Cmd+C

    private struct PasteboardItemSnapshot {
        let typesAndData: [(NSPasteboard.PasteboardType, Data)]
    }

    private func snapshotPasteboard(_ pb: NSPasteboard) -> [PasteboardItemSnapshot] {
        guard let items = pb.pasteboardItems else { return [] }
        return items.map { item in
            let pairs: [(NSPasteboard.PasteboardType, Data)] = item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return PasteboardItemSnapshot(typesAndData: pairs)
        }
    }

    private func restorePasteboard(_ pb: NSPasteboard, from snapshots: [PasteboardItemSnapshot]) {
        pb.clearContents()
        guard !snapshots.isEmpty else { return }
        let restoredItems: [NSPasteboardItem] = snapshots.compactMap { snap in
            guard !snap.typesAndData.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in snap.typesAndData {
                item.setData(data, forType: type)
            }
            return item
        }
        if !restoredItems.isEmpty {
            pb.writeObjects(restoredItems)
        }
    }

    private func copySelectionPreservingPasteboard(targetApp: NSRunningApplication?) async -> String? {
        let pb = NSPasteboard.general
        let saved = snapshotPasteboard(pb)
        let beforeCount = pb.changeCount

        if let targetApp, !targetApp.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApp.processIdentifier {
            targetApp.activate(options: [])
            try? await Task.sleep(nanoseconds: 60_000_000)
        }

        postCommandKey(keyCode: 8) // 'c'

        var copied: String? = nil
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 25_000_000)
            if pb.changeCount != beforeCount {
                copied = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        restorePasteboard(pb, from: saved)
        if let copied, !copied.isEmpty {
            return copied
        }
        return nil
    }

    private func postCommandKey(keyCode: CGKeyCode) {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgSessionEventTap)
        keyUp.post(tap: .cgSessionEventTap)
    }
}
