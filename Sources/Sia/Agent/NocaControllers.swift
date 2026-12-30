import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

// MARK: - 1. Native Computer Controller (Mirrors NOCA `computer_controller :8000` on macOS AXUIElement + CGEvent)

/// Observation-bound macOS desktop controller.
/// Captures a live `AXUIElement` snapshot tagged with a `state_id`, retains live element handles for that
/// snapshot, and rejects any mutating UI action if the active app/window state shifted (Reconcile Instead of Replay).
@MainActor
final class NativeComputerController {
    static let shared = NativeComputerController()

    private var observationCounter: Int = 0
    private var latestObservation: DesktopObservation?
    private var retainedElements: [String: [String: AXUIElement]] = [:] // stateID -> (elementID -> AXUIElement)
    private let maxRetainedStates = 4

    /// Hook called before/after synthetic CGEvent clicks so Sia's HUD becomes click-through briefly.
    var onToggleHUDClickThrough: ((Bool) -> Void)?

    private init() {}

    // MARK: - Live Observation (`/accessibility/snapshot` + `/screenshot`)

    func observe(
        targetApp: NSRunningApplication? = nil,
        includeScreenshot: Bool = false
    ) async -> DesktopObservation {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let resolvedApp: NSRunningApplication? = {
            if let targetApp, !targetApp.isTerminated, targetApp.processIdentifier != myPID {
                return targetApp
            }
            if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
                return front
            }
            return NSWorkspace.shared.runningApplications.first(where: {
                $0.activationPolicy == .regular && $0.processIdentifier != myPID && !$0.isHidden
            })
        }()

        let appName = resolvedApp?.localizedName ?? "Desktop"
        let appPID = resolvedApp?.processIdentifier ?? 0
        let axTrusted = AXIsProcessTrusted()

        var windowTitle = ""
        var windowFrame = CGRect.zero
        var snapshots: [AXElementSnapshot] = []
        var handleMap: [String: AXUIElement] = [:]

        if axTrusted, appPID != 0 {
            let appElement = AXUIElementCreateApplication(appPID)
            let focusedWin = copyAXElement(appElement, attribute: kAXFocusedWindowAttribute as CFString)
                ?? copyAXElement(appElement, attribute: kAXMainWindowAttribute as CFString)
                ?? (copyAXElementArray(appElement, attribute: kAXWindowsAttribute as CFString).first)

            if let win = focusedWin {
                windowTitle = copyAXString(win, attribute: kAXTitleAttribute as CFString) ?? ""
                windowFrame = copyAXFrame(win) ?? .zero
                let collected = collectInteractiveAXElements(root: win, maxElements: 65, maxDepth: 8)
                snapshots = collected.snapshots
                handleMap = collected.handles
            }
        }

        // Extract browser URL purely via Accessibility address bar if present (NEVER triggers AppleScript Automation privacy popups!)
        var browserURL: String? = nil
        var browserTitle: String? = nil
        if NativeBrowserController.isSupportedBrowser(appName: appName) {
            browserTitle = windowTitle
            if let addrField = snapshots.first(where: { el in
                let r = el.role.lowercased()
                let t = el.title.lowercased()
                return (r.contains("textfield") || r.contains("combobox") || r.contains("searchfield")) &&
                    (t.contains("address") || t.contains("location") || t.contains("url") || el.valueSnippet.contains(".") || el.valueSnippet.hasPrefix("http"))
            }) {
                let candidate = addrField.valueSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { browserURL = candidate }
            }
        }

        // Only capture ScreenCaptureKit screenshot/OCR when explicitly requested (NEVER trigger surprise Screen Recording popups on scroll/click/type!)
        var ocrText = ""
        var ocrLines: [ScreenOCRLine] = []
        var screenshotB64: String? = nil
        if includeScreenshot {
            let vision = await ScreenVisionService.shared.captureActiveScreen(
                targetApp: resolvedApp,
                fullScreen: false
            )
            if !vision.permissionDenied {
                ocrText = vision.ocrText
                ocrLines = vision.ocrLines
                if windowTitle.isEmpty { windowTitle = vision.windowTitle }
                if windowFrame == .zero { windowFrame = vision.capturedFrame }
                screenshotB64 = vision.jpegBase64
            }
        }

        observationCounter += 1
        let fingerprint = computeStateFingerprint(
            pid: appPID,
            windowTitle: windowTitle,
            elementCount: snapshots.count,
            firstTitles: snapshots.prefix(4).map(\.title)
        )
        let stateID = "obs_\(observationCounter)_\(fingerprint)"

        // Retain live AX handles for observation-bound actions, pruning old generations
        retainedElements[stateID] = handleMap
        if retainedElements.count > maxRetainedStates {
            let sortedKeys = retainedElements.keys.sorted()
            for oldKey in sortedKeys.prefix(retainedElements.count - maxRetainedStates) {
                retainedElements.removeValue(forKey: oldKey)
            }
        }

        let obs = DesktopObservation(
            stateID: stateID,
            capturedAt: Date(),
            appName: appName,
            appPID: appPID,
            windowTitle: windowTitle,
            windowFrame: ScreenRectCodable(rect: windowFrame),
            elements: snapshots,
            ocrLines: ocrLines,
            ocrSummary: ocrText,
            browserURL: browserURL,
            browserTitle: browserTitle,
            screenshotBase64: screenshotB64,
            accessibilityAvailable: axTrusted
        )
        latestObservation = obs
        return obs
    }

    /// Checks whether the caller's `state_id` still matches live desktop reality (NOCA Observation Binding).
    /// Rejects stale actions if the active app or window changed since the observation was taken.
    func verifyObservationStillCurrent(expectedStateID: String) -> Result<DesktopObservation, StaleStateError> {
        guard let latest = latestObservation else {
            return .failure(StaleStateError(reason: "STALE_STATE: No observation captured yet. Call observe_screen first."))
        }
        guard expectedStateID == latest.stateID else {
            return .failure(StaleStateError(reason: "STALE_STATE: state_id '\(expectedStateID)' is outdated (latest is '\(latest.stateID)'). Re-observe before acting."))
        }

        // Check live active window title/PID to detect surprise popups or focus changes
        if AXIsProcessTrusted(), latest.appPID != 0 {
            let myPID = ProcessInfo.processInfo.processIdentifier
            if let front = NSWorkspace.shared.frontmostApplication,
               front.processIdentifier != myPID,
               front.processIdentifier != latest.appPID {
                return .failure(StaleStateError(reason: "STALE_STATE: Frontmost app changed from \(latest.appName) to \(front.localizedName ?? "another app"). Re-observe before acting."))
            }
            let appEl = AXUIElementCreateApplication(latest.appPID)
            if let win = copyAXElement(appEl, attribute: kAXFocusedWindowAttribute as CFString) {
                let liveTitle = copyAXString(win, attribute: kAXTitleAttribute as CFString) ?? ""
                if !latest.windowTitle.isEmpty && !liveTitle.isEmpty && liveTitle != latest.windowTitle {
                    return .failure(StaleStateError(reason: "STALE_STATE: Active window changed from '\(latest.windowTitle)' to '\(liveTitle)'. Re-observe before acting."))
                }
            }
        }

        return .success(latest)
    }

    struct StaleStateError: Error {
        let reason: String
    }

    func lookupElementSnapshot(stateID: String, elementID: String) -> AXElementSnapshot? {
        guard latestObservation?.stateID == stateID else { return nil }
        return latestObservation?.elements.first(where: { $0.id == elementID })
    }

    func latestStateID() -> String? {
        latestObservation?.stateID
    }

    func latestObservationSnapshot() -> DesktopObservation? {
        latestObservation
    }

    /// Reliably brings a target app to the foreground (even when Sia's Quick Type bar just activated Sia)
    /// and waits until macOS confirms it is the frontmost app before dispatching keyboard/mouse/scroll events.
    @discardableResult
    func activateTargetApp(pid: pid_t) async -> Bool {
        guard pid != 0, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return false
        }
        if AXIsProcessTrusted() {
            let axApp = AXUIElementCreateApplication(pid)
            _ = AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        app.unhide()
        app.activate(options: [.activateAllWindows])

        // Poll briefly so keystrokes/scrolls NEVER land on Sia before the target app finishes activating
        for _ in 0..<12 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                try? await Task.sleep(nanoseconds: 45_000_000)
                return true
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    /// Finds the best matching interactive AX element in an observation for natural commands like
    /// "click Submit" or "type hello world in search box".
    func findBestElement(matching query: String, in obs: DesktopObservation, preferInput: Bool = false) -> AXElementSnapshot? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let qTokens = Set(q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))

        let inputRoles: Set<String> = ["textfield", "textarea", "searchfield", "combobox", "securetextfield"]
        let candidates = obs.elements.filter { $0.enabled }

        if preferInput {
            let inputs = candidates.filter { inputRoles.contains($0.role.lowercased()) }
            if q.isEmpty || q == "search" || q == "search box" || q == "search bar" || q == "box" || q == "input" || q == "field" {
                // Prefer focused input, then search/address field, then first text field
                if let focused = inputs.first(where: { $0.focused }) { return focused }
                if let search = inputs.first(where: {
                    let r = $0.role.lowercased()
                    let t = $0.title.lowercased()
                    return r == "searchfield" || t.contains("search") || t.contains("address") || t.contains("query")
                }) {
                    return search
                }
                return inputs.first
            }
            // Score inputs by query match first
            if let bestInput = scoreElements(inputs, query: q, queryTokens: qTokens) {
                return bestInput
            }
        }

        return scoreElements(candidates, query: q, queryTokens: qTokens)
    }

    private func scoreElements(_ elements: [AXElementSnapshot], query: String, queryTokens: Set<String>) -> AXElementSnapshot? {
        guard !query.isEmpty else { return nil }
        var best: (el: AXElementSnapshot, score: Int)? = nil
        for el in elements {
            let title = el.title.lowercased()
            let val = el.valueSnippet.lowercased()
            let combined = "\(title) \(val)"
            var score = 0
            if title == query { score += 100 }
            else if title.contains(query) { score += 70 }
            else if combined.contains(query) { score += 50 }

            let elTokens = Set(combined.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            let overlap = queryTokens.intersection(elTokens).count
            if overlap > 0 { score += overlap * 20 }

            if score > 0 {
                if el.actions.contains(kAXPressAction as String) || el.role.lowercased().contains("button") || el.role.lowercased().contains("link") {
                    score += 10
                }
                if best == nil || score > best!.score {
                    best = (el, score)
                }
            }
        }
        return best?.el
    }

    /// Reads open tab elements of Chrome/Safari/Arc/Brave purely via macOS Accessibility (`AXUIElement`) —
    /// works with ZERO AppleScript Automation privacy popups!
    private func findBrowserTabElements(browserName: String) -> [(title: String, element: AXUIElement)] {
        guard AXIsProcessTrusted() else { return [] }
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").localizedCaseInsensitiveCompare(browserName) == .orderedSame
        }) else { return [] }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        guard let win = copyAXElement(axApp, attribute: kAXFocusedWindowAttribute as CFString)
            ?? copyAXElement(axApp, attribute: kAXMainWindowAttribute as CFString)
            ?? copyAXElementArray(axApp, attribute: kAXWindowsAttribute as CFString).first else {
            return []
        }

        // BFS to locate AXTabGroup and collect its AXRadioButton / AXTab children
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var idx = 0
        var visited = 0
        var tabs: [(String, AXUIElement)] = []

        while idx < queue.count && visited < 280 {
            let (node, depth) = queue[idx]
            idx += 1
            visited += 1
            let role = copyAXString(node, attribute: kAXRoleAttribute as CFString) ?? ""

            if role == "AXTabGroup" {
                let children = copyAXElementArray(node, attribute: kAXChildrenAttribute as CFString)
                for child in children {
                    let cRole = copyAXString(child, attribute: kAXRoleAttribute as CFString) ?? ""
                    if cRole == "AXRadioButton" || cRole == "AXTab" {
                        let t = firstNonEmpty(
                            copyAXString(child, attribute: kAXTitleAttribute as CFString),
                            copyAXString(child, attribute: kAXDescriptionAttribute as CFString)
                        )
                        if !t.isEmpty && !t.lowercased().contains("new tab") {
                            tabs.append((t, child))
                        }
                    }
                }
                if !tabs.isEmpty { break }
            }

            if depth < 6 {
                for child in copyAXElementArray(node, attribute: kAXChildrenAttribute as CFString).prefix(30) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return tabs
    }

    func listBrowserTabsViaAccessibility(browserName: String) -> [String] {
        findBrowserTabElements(browserName: browserName).map(\.title)
    }

    /// Switches directly to the 1-based tab index via pure `AXPress` (ZERO CGEvent, ZERO Automation popup!).
    func switchBrowserTabViaAccessibility(browserName: String, index: Int) async -> (ok: Bool, message: String) {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").localizedCaseInsensitiveCompare(browserName) == .orderedSame
        }) else {
            return (false, "\(browserName) isn't open right now.")
        }
        await activateTargetApp(pid: app.processIdentifier)
        let tabs = findBrowserTabElements(browserName: browserName)
        let zeroIdx = index - 1
        guard zeroIdx >= 0 && zeroIdx < tabs.count else {
            return (false, "")
        }
        let target = tabs[zeroIdx]
        let err = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
        if err == .success {
            return (true, "Switched to tab \(index): \(target.title).")
        }
        return (false, "")
    }

    /// Attempts native AXScrollBar value scroll as a fallback when CGEvent PostEvent is restricted.
    private func scrollViaAccessibility(pid: pid_t, direction: String, amount: Int) -> Bool {
        guard AXIsProcessTrusted(), pid != 0 else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        guard let win = copyAXElement(axApp, attribute: kAXFocusedWindowAttribute as CFString)
            ?? copyAXElement(axApp, attribute: kAXMainWindowAttribute as CFString)
            ?? copyAXElementArray(axApp, attribute: kAXWindowsAttribute as CFString).first else {
            return false
        }

        // BFS to find vertical AXScrollBar inside the window
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var idx = 0
        var visited = 0
        let wantHorizontal = (direction == "left" || direction == "right")

        while idx < queue.count && visited < 320 {
            let (node, depth) = queue[idx]
            idx += 1
            visited += 1
            let role = copyAXString(node, attribute: kAXRoleAttribute as CFString) ?? ""

            if role == "AXScrollBar" {
                let orient = copyAXString(node, attribute: kAXOrientationAttribute as CFString) ?? ""
                let isHoriz = orient.lowercased().contains("horizontal")
                if isHoriz == wantHorizontal {
                    var valRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(node, kAXValueAttribute as CFString, &valRef) == .success,
                       let cur = valRef as? Double {
                        let step = min(0.35, max(0.08, Double(amount) * 0.02))
                        let delta = (direction == "up" || direction == "left") ? -step : step
                        let next = max(0.0, min(1.0, cur + delta))
                        if AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, next as CFNumber) == .success {
                            return true
                        }
                    }
                }
            }

            if depth < 8 {
                for child in copyAXElementArray(node, attribute: kAXChildrenAttribute as CFString).prefix(30) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return false
    }

    // MARK: - Window Discovery (`/accessibility/windows`)

    func listOpenWindows() -> String {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != myPID && !$0.isTerminated
        }
        var rows: [String] = []
        let axOK = AXIsProcessTrusted()
        for app in apps.prefix(15) {
            let name = app.localizedName ?? "App"
            let activeTag = app.isActive ? " [ACTIVE]" : ""
            if axOK {
                let axApp = AXUIElementCreateApplication(app.processIdentifier)
                let wins = copyAXElementArray(axApp, attribute: kAXWindowsAttribute as CFString)
                let titles = wins.compactMap { copyAXString($0, attribute: kAXTitleAttribute as CFString) }.filter { !$0.isEmpty }
                if !titles.isEmpty {
                    rows.append("- \(name)\(activeTag): \(titles.prefix(3).joined(separator: " | "))")
                    continue
                }
            }
            rows.append("- \(name)\(activeTag)")
        }
        return rows.isEmpty ? "No open application windows found." : rows.joined(separator: "\n")
    }

    // MARK: - Observation-Bound GUI Actions (`/actions`)

    func focusApp(named name: String) async -> (ok: Bool, message: String, app: NSRunningApplication?) {
        let msg = await MacSystemInspector.shared.openApplication(named: name)
        try? await Task.sleep(nanoseconds: 220_000_000)
        let myPID = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        let resolved = (front?.processIdentifier != myPID) ? front : nil
        return (msg.hasPrefix("Opened "), msg, resolved)
    }

    func clickElement(stateID: String, elementID: String, doubleClick: Bool = false) async -> (ok: Bool, stale: Bool, message: String) {
        switch verifyObservationStillCurrent(expectedStateID: stateID) {
        case .failure(let err):
            return (false, true, err.reason)
        case .success(let obs):
            guard let snap = obs.elements.first(where: { $0.id == elementID }) else {
                return (false, false, "Element '\(elementID)' not found in observation \(stateID).")
            }
            // Activate target app cleanly before clicking
            await activateTargetApp(pid: obs.appPID)

            // Prefer native semantic AXPress for single clicks when supported (more reliable than raw coordinates!)
            if !doubleClick,
               let axElement = retainedElements[stateID]?[elementID],
               snap.actions.contains(kAXPressAction as String) {
                let err = AXUIElementPerformAction(axElement, kAXPressAction as CFString)
                if err == .success {
                    try? await Task.sleep(nanoseconds: 160_000_000)
                    return (true, false, "Pressed [\(elementID)] \(snap.role) \"\(snap.title)\" via Accessibility.")
                }
            }

            // Fallback: coordinate click at element center with HUD click-through enabled
            let pt = snap.frame.centerPoint
            let clicked = await performMouseClick(at: pt, clicks: doubleClick ? 2 : 1)
            return clicked
                ? (true, false, "Clicked [\(elementID)] \(snap.role) \"\(snap.title)\" at (\(Int(pt.x)), \(Int(pt.y))).")
                : (false, false, "Failed to dispatch mouse click (check macOS Accessibility permission).")
        }
    }

    func clickPoint(stateID: String, x: Double, y: Double, clicks: Int = 1) async -> (ok: Bool, stale: Bool, message: String) {
        switch verifyObservationStillCurrent(expectedStateID: stateID) {
        case .failure(let err):
            return (false, true, err.reason)
        case .success(let obs):
            await activateTargetApp(pid: obs.appPID)
            let pt = CGPoint(x: x, y: y)
            let ok = await performMouseClick(at: pt, clicks: max(1, min(2, clicks)))
            return ok
                ? (true, false, "Clicked at (\(Int(x)), \(Int(y))).")
                : (false, false, "Mouse click failed (check macOS Accessibility permission).")
        }
    }

    func setElementValueOrType(stateID: String, elementID: String?, text: String, pressEnter: Bool = false) async -> (ok: Bool, stale: Bool, message: String) {
        switch verifyObservationStillCurrent(expectedStateID: stateID) {
        case .failure(let err):
            return (false, true, err.reason)
        case .success(let obs):
            let axOK = AXIsProcessTrusted()
            let postOK = CGPreflightPostEventAccess()
            NSLog("[Sia Agent] type_text axTrusted=%d postEvent=%d app=%@", axOK ? 1 : 0, postOK ? 1 : 0, obs.appName)
            guard axOK else {
                return (false, false, "Enable Accessibility for Sia in System Settings so I can type into apps.")
            }
            await activateTargetApp(pid: obs.appPID)

            // 1. Prefer pure AXUIElement focus + AXValue when targeting a semantic text/search field
            //    (works cleanly even if macOS restricts synthetic mouse clicks!).
            if let elementID, let snap = obs.elements.first(where: { $0.id == elementID }),
               let axElement = retainedElements[stateID]?[elementID] {
                _ = AXUIElementSetAttributeValue(axElement, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                try? await Task.sleep(nanoseconds: 50_000_000)
                if AXUIElementSetAttributeValue(axElement, kAXValueAttribute as CFString, text as CFTypeRef) == .success {
                    if pressEnter && postOK {
                        try? await Task.sleep(nanoseconds: 70_000_000)
                        postKeyCombo(keyCode: 36, flags: [], targetPID: obs.appPID)
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    return (true, false, "Typed \"\(String(text.prefix(60)))\" into \(snap.title.isEmpty ? obs.appName : snap.title)\(pressEnter && postOK ? " and pressed Enter" : "").")
                }
                if postOK {
                    _ = await performMouseClick(at: snap.frame.centerPoint, clicks: 1)
                    try? await Task.sleep(nanoseconds: 80_000_000)
                }
            }

            guard AXIsProcessTrusted() else {
                return (false, false, "Enable Accessibility for Sia in System Settings so I can type into apps.")
            }

            let typed = postUnicodeString(text, targetPID: obs.appPID)
            if pressEnter {
                try? await Task.sleep(nanoseconds: 70_000_000)
                postKeyCombo(keyCode: 36, flags: [], targetPID: obs.appPID)
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            return typed
                ? (true, false, "Typed \"\(String(text.prefix(60)))\"\(pressEnter ? " and pressed Enter" : "").")
                : (false, false, "Failed to inject keyboard text (check macOS Accessibility permission).")
        }
    }

    func pressHotkey(stateID: String, keys: [String]) async -> (ok: Bool, stale: Bool, message: String) {
        switch verifyObservationStillCurrent(expectedStateID: stateID) {
        case .failure(let err):
            return (false, true, err.reason)
        case .success(let obs):
            let axOK = AXIsProcessTrusted()
            let postOK = CGPreflightPostEventAccess()
            NSLog("[Sia Agent] press_hotkey axTrusted=%d postEvent=%d keys=%@", axOK ? 1 : 0, postOK ? 1 : 0, keys.joined(separator: "+"))
            guard axOK || postOK else {
                return (false, false, "Enable Accessibility for Sia in System Settings so I can send keyboard shortcuts.")
            }
            guard !keys.isEmpty else {
                return (false, false, "No keys provided for hotkey.")
            }
            await activateTargetApp(pid: obs.appPID)
            var flags: CGEventFlags = []
            var primaryKeyCode: CGKeyCode? = nil
            for raw in keys {
                let k = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                switch k {
                case "cmd", "command", "meta", "super": flags.insert(.maskCommand)
                case "ctrl", "control": flags.insert(.maskControl)
                case "opt", "option", "alt": flags.insert(.maskAlternate)
                case "shift": flags.insert(.maskShift)
                default:
                    primaryKeyCode = keyCodeForName(k)
                }
            }
            guard let code = primaryKeyCode else {
                return (false, false, "Unsupported key in hotkey: \(keys.joined(separator: "+"))")
            }
            postKeyCombo(keyCode: code, flags: flags, targetPID: obs.appPID)
            try? await Task.sleep(nanoseconds: 160_000_000)
            return (true, false, "Pressed \(keys.joined(separator: "+")) in \(obs.appName).")
        }
    }

    func scroll(stateID: String, direction: String, amount: Int = 8) async -> (ok: Bool, stale: Bool, message: String) {
        switch verifyObservationStillCurrent(expectedStateID: stateID) {
        case .failure(let err):
            return (false, true, err.reason)
        case .success(let obs):
            let axOK = AXIsProcessTrusted()
            let postOK = CGPreflightPostEventAccess()
            let dir = direction.lowercased()
            NSLog("[Sia Agent] scroll axTrusted=%d postEvent=%d app=%@ dir=%@", axOK ? 1 : 0, postOK ? 1 : 0, obs.appName, dir)

            guard axOK || postOK else {
                return (false, false, "Enable Accessibility for Sia in System Settings so I can scroll pages.")
            }

            await activateTargetApp(pid: obs.appPID)

            onToggleHUDClickThrough?(true)
            defer { onToggleHUDClickThrough?(false) }

            // Pick a safe scroll point in the middle-lower body of the active window (well below Sia's top-center HUD!)
            let scrollPoint: CGPoint
            if obs.windowFrame.width > 120 && obs.windowFrame.height > 120 {
                scrollPoint = CGPoint(
                    x: CGFloat(obs.windowFrame.x) + CGFloat(obs.windowFrame.width) * 0.5,
                    y: CGFloat(obs.windowFrame.y) + CGFloat(obs.windowFrame.height) * 0.58
                )
            } else if let screen = NSScreen.main?.frame {
                scrollPoint = CGPoint(x: screen.midX, y: screen.midY)
            } else {
                scrollPoint = CGPoint(x: 700, y: 500)
            }

            guard let source = CGEventSource(stateID: .combinedSessionState) else {
                return (false, false, "Failed to initialize session event source for scrolling.")
            }

            // IMPORTANT: Post at `.cgSessionEventTap` (NOT `.cghidEventTap`, which macOS 26 SkyLight EventQuarantine rejects!)
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: scrollPoint, mouseButton: .left) {
                move.post(tap: .cgSessionEventTap)
            }
            try? await Task.sleep(nanoseconds: 55_000_000)

            let ticks = max(5, min(28, amount + 4))
            let pxPerTick: Int32 = 58
            let dy: Int32
            let dx: Int32
            switch dir {
            case "up": (dx, dy) = (0, pxPerTick)
            case "down": (dx, dy) = (0, -pxPerTick)
            case "left": (dx, dy) = (pxPerTick, 0)
            case "right": (dx, dy) = (-pxPerTick, 0)
            default: (dx, dy) = (0, -pxPerTick)
            }

            for _ in 0..<ticks {
                if let ev = CGEvent(
                    scrollWheelEvent2Source: source,
                    units: .pixel,
                    wheelCount: 2,
                    wheel1: dy,
                    wheel2: dx,
                    wheel3: 0
                ) {
                    ev.location = scrollPoint
                    ev.post(tap: .cgSessionEventTap)
                }
                try? await Task.sleep(nanoseconds: 12_000_000)
            }

            try? await Task.sleep(nanoseconds: 80_000_000)
            return (true, false, "Scrolled \(dir) in \(obs.appName).")
        }
    }

    // MARK: - Low-Level AXUIElement Traversal & CGEvent Injection

    private func collectInteractiveAXElements(
        root: AXUIElement,
        maxElements: Int,
        maxDepth: Int
    ) -> (snapshots: [AXElementSnapshot], handles: [String: AXUIElement]) {
        let interactiveRoles: Set<String> = [
            "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXSecureTextField",
            "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXComboBox",
            "AXCheckBox", "AXRadioButton", "AXTab", "AXTabGroup", "AXToolbar",
            "AXSlider", "AXSwitch", "AXDisclosureTriangle", "AXRow", "AXCell", "AXStaticText"
        ]

        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var qIndex = 0
        var snapshots: [AXElementSnapshot] = []
        var handles: [String: AXUIElement] = [:]
        var visitedNodes = 0
        let maxVisitedNodes = 420

        while qIndex < queue.count && snapshots.count < maxElements && visitedNodes < maxVisitedNodes {
            let (node, depth) = queue[qIndex]
            qIndex += 1
            visitedNodes += 1

            let role = copyAXString(node, attribute: kAXRoleAttribute as CFString) ?? ""
            let title = firstNonEmpty(
                copyAXString(node, attribute: kAXTitleAttribute as CFString),
                copyAXString(node, attribute: kAXDescriptionAttribute as CFString),
                copyAXString(node, attribute: kAXHelpAttribute as CFString)
            )
            let rawVal = copyAXString(node, attribute: kAXValueAttribute as CFString) ?? ""
            let valSnippet = String(rawVal.replacingOccurrences(of: "\n", with: " ").prefix(80))
            let actions = copyAXActionNames(node)
            let frame = copyAXFrame(node) ?? .zero
            let enabled = copyAXBool(node, attribute: kAXEnabledAttribute as CFString) ?? true
            let focused = copyAXBool(node, attribute: kAXFocusedAttribute as CFString) ?? false

            let hasVisibleFrame = frame.width >= 6 && frame.height >= 6
            let isActionable = actions.contains(kAXPressAction as String) || role.contains("TextField") || role.contains("TextArea") || role == "AXSearchField" || role == "AXLink" || role == "AXButton" || role == "AXCheckBox" || role == "AXRadioButton" || role == "AXPopUpButton" || role == "AXTab"
            let hasUsefulLabel = !title.isEmpty || !valSnippet.isEmpty

            if depth > 0 && hasVisibleFrame && (isActionable || (interactiveRoles.contains(role) && hasUsefulLabel)) {
                // Skip unlabeled static text / generic noise unless focused
                if role != "AXStaticText" || (!title.isEmpty || valSnippet.count >= 3) {
                    let elemID = "e\(snapshots.count + 1)"
                    let snap = AXElementSnapshot(
                        id: elemID,
                        role: role.replacingOccurrences(of: "AX", with: ""),
                        title: String(title.prefix(80)),
                        valueSnippet: valSnippet,
                        frame: ScreenRectCodable(rect: frame),
                        enabled: enabled,
                        focused: focused,
                        actions: actions
                    )
                    snapshots.append(snap)
                    handles[elemID] = node
                }
            }

            if depth < maxDepth {
                let children = copyAXElementArray(node, attribute: kAXChildrenAttribute as CFString)
                for child in children.prefix(40) {
                    queue.append((child, depth + 1))
                }
            }
        }

        return (snapshots, handles)
    }

    private func performMouseClick(at point: CGPoint, clicks: Int) async -> Bool {
        guard AXIsProcessTrusted() || CGPreflightPostEventAccess() else { return false }
        onToggleHUDClickThrough?(true)
        defer { onToggleHUDClickThrough?(false) }

        guard let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            move.post(tap: .cgSessionEventTap)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)

        for clickNum in 1...clicks {
            guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
                return false
            }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(clickNum))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(clickNum))
            down.post(tap: .cgSessionEventTap)
            try? await Task.sleep(nanoseconds: 25_000_000)
            up.post(tap: .cgSessionEventTap)
            if clickNum < clicks {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        try? await Task.sleep(nanoseconds: 140_000_000)
        return true
    }

    private func postUnicodeString(_ text: String, targetPID: pid_t = 0) -> Bool {
        guard AXIsProcessTrusted() || CGPreflightPostEventAccess(),
              let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        let utf16 = Array(text.utf16)
        // Post in small chunks so CGEvent keyboard buffers never drop characters
        let chunkSize = 16
        var idx = 0
        while idx < utf16.count {
            let end = min(utf16.count, idx + chunkSize)
            var slice = Array(utf16[idx..<end])
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                if targetPID != 0 {
                    down.postToPid(targetPID)
                    up.postToPid(targetPID)
                } else {
                    down.post(tap: .cgSessionEventTap)
                    up.post(tap: .cgSessionEventTap)
                }
            }
            idx = end
        }
        return true
    }

    private func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags, targetPID: pid_t = 0) {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        if targetPID != 0 && flags.isEmpty {
            down.postToPid(targetPID)
            up.postToPid(targetPID)
        } else {
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
        }
    }

    private func keyCodeForName(_ key: String) -> CGKeyCode? {
        let map: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
            "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
            "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36,
            "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
            "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "backspace": 51,
            "escape": 53, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126,
            "pageup": 116, "pagedown": 121, "home": 115, "end": 119
        ]
        return map[key]
    }

    // MARK: - AXUIElement Attribute Helpers

    private func copyAXElement(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success, let val else { return nil }
        guard CFGetTypeID(val) == AXUIElementGetTypeID() else { return nil }
        return (val as! AXUIElement)
    }

    private func copyAXElementArray(_ element: AXUIElement, attribute: CFString) -> [AXUIElement] {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success,
              let arr = val as? [AXUIElement] else { return [] }
        return arr
    }

    private func copyAXString(_ element: AXUIElement, attribute: CFString) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success else { return nil }
        return val as? String
    }

    private func copyAXBool(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &val) == .success else { return nil }
        return val as? Bool
    }

    private func copyAXActionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else {
            return []
        }
        return list
    }

    private func copyAXFrame(_ element: AXUIElement) -> CGRect? {
        var posVal: CFTypeRef?
        var sizeVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeVal) == .success,
              let posRef = posVal, let sizeRef = sizeVal,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &pt)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    private func firstNonEmpty(_ values: String?...) -> String {
        for v in values {
            if let t = v?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                return t
            }
        }
        return ""
    }

    private func computeStateFingerprint(pid: pid_t, windowTitle: String, elementCount: Int, firstTitles: [String]) -> String {
        let seed = "\(pid)|\(windowTitle)|\(elementCount)|\(firstTitles.joined(separator: ","))"
        var hash: UInt64 = 14695981039346656037
        for b in seed.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        return String(format: "%08llx", hash & 0xFFFFFFFF)
    }
}

// MARK: - 2. Native Browser Controller (Mirrors NOCA `browser_controller :8001` with Auto Active-Browser Detection)

final class NativeBrowserController: @unchecked Sendable {
    static let shared = NativeBrowserController()

    private let browserLock = NSLock()
    private var lastActiveBrowserName: String?

    private init() {}

    struct ActiveTabInfo: Equatable {
        let browser: String
        let title: String
        let url: String
    }

    static let supportedBrowserNames: [String] = [
        "Safari", "Google Chrome", "Arc", "Brave Browser", "Microsoft Edge",
        "Firefox", "Opera", "Vivaldi", "Orion", "Zen", "Dia", "Comet", "Chromium"
    ]

    static func isSupportedBrowser(appName: String) -> Bool {
        let l = appName.lowercased()
        let signals = ["safari", "chrome", "chromium", "arc", "brave", "edge", "firefox", "opera", "vivaldi", "orion", "zen", "dia", "comet"]
        return signals.contains(where: { l.contains($0) })
    }

    /// Continuously records whichever browser the user most recently used so Sia automatically targets it.
    func recordActiveBrowserIfApplicable(_ app: NSRunningApplication) {
        guard let name = app.localizedName, Self.isSupportedBrowser(appName: name) else { return }
        browserLock.lock()
        lastActiveBrowserName = name
        browserLock.unlock()
    }

    private func normalizeExplicitBrowser(_ raw: String) -> String {
        let l = raw.lowercased()
        if l.contains("safari") { return "Safari" }
        if l.contains("brave") { return "Brave Browser" }
        if l.contains("arc") { return "Arc" }
        if l.contains("edge") { return "Microsoft Edge" }
        if l.contains("firefox") { return "Firefox" }
        if l.contains("opera") { return "Opera" }
        if l.contains("vivaldi") { return "Vivaldi" }
        if l.contains("orion") { return "Orion" }
        if l.contains("zen") { return "Zen" }
        if l.contains("dia") { return "Dia" }
        if l.contains("comet") { return "Comet" }
        if l.contains("chrome") { return "Google Chrome" }
        return raw
    }

    /// Automatically determines which browser the user is currently using:
    /// 1. Explicit browser named in the command (e.g. "in Safari")
    /// 2. Currently active external app (`targetApp`) if it's a browser
    /// 3. Most recently activated running browser (`lastActiveBrowserName`)
    /// 4. Any currently open, visible running browser
    /// 5. macOS system default web browser
    func resolveTargetBrowser(explicitName: String? = nil, targetApp: NSRunningApplication? = nil) -> String {
        if let explicitName, !explicitName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return normalizeExplicitBrowser(explicitName)
        }

        // 2. Frontmost / target app when Sia was summoned
        if let targetApp, !targetApp.isTerminated,
           let name = targetApp.localizedName,
           Self.isSupportedBrowser(appName: name) {
            return name
        }

        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
        }

        // 3. Most recently used browser that is still running
        browserLock.lock()
        let recent = lastActiveBrowserName
        browserLock.unlock()
        if let recent, runningApps.contains(where: { ($0.localizedName ?? "").localizedCaseInsensitiveCompare(recent) == .orderedSame }) {
            return recent
        }

        // 4. Any visible running browser (prefer non-hidden apps)
        let runningBrowsers = runningApps.filter { Self.isSupportedBrowser(appName: $0.localizedName ?? "") }
        if let visible = runningBrowsers.first(where: { !$0.isHidden }), let name = visible.localizedName {
            return name
        }
        if let anyRunning = runningBrowsers.first, let name = anyRunning.localizedName {
            return name
        }

        // 5. macOS system default browser (never hardcode Chrome if user defaults to Safari/Arc/Brave!)
        if let httpsURL = URL(string: "https://example.com"),
           let appURL = NSWorkspace.shared.urlForApplication(toOpen: httpsURL) {
            let defaultName = appURL.deletingPathExtension().lastPathComponent
            if !defaultName.isEmpty {
                return defaultName
            }
        }
        return "Safari"
    }

    private func resolveRunningBrowserApp(named browser: String) async -> NSRunningApplication? {
        if let existing = NSWorkspace.shared.runningApplications.first(where: {
            !$0.isTerminated && ($0.localizedName ?? "").localizedCaseInsensitiveCompare(browser) == .orderedSame
        }) {
            return existing
        }
        _ = await MacSystemInspector.shared.openApplication(named: browser)
        try? await Task.sleep(nanoseconds: 250_000_000)
        return NSWorkspace.shared.runningApplications.first(where: {
            !$0.isTerminated && ($0.localizedName ?? "").localizedCaseInsensitiveCompare(browser) == .orderedSame
        })
    }

    private func dispatchBrowserShortcut(
        keys: [String],
        browserName: String? = nil,
        targetApp: NSRunningApplication? = nil,
        successMessage: (String) -> String
    ) async -> (ok: Bool, output: String) {
        let browser = resolveTargetBrowser(explicitName: browserName, targetApp: targetApp)
        guard let app = await resolveRunningBrowserApp(named: browser) else {
            return (false, "I couldn't open \(browser) right now.")
        }
        let computer = await MainActor.run { NativeComputerController.shared }
        let snap = await computer.observe(targetApp: app, includeScreenshot: false)
        let res = await computer.pressHotkey(stateID: snap.stateID, keys: keys)
        return res.ok ? (true, successMessage(browser)) : (false, res.message)
    }

    func openNewTab(browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> (ok: Bool, output: String) {
        await dispatchBrowserShortcut(keys: ["cmd", "t"], browserName: browserName, targetApp: targetApp) { browser in
            "Opened a new tab in \(browser)."
        }
    }

    func reopenClosedTab(browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> (ok: Bool, output: String) {
        await dispatchBrowserShortcut(keys: ["cmd", "shift", "t"], browserName: browserName, targetApp: targetApp) { browser in
            "Reopened closed tab in \(browser)."
        }
    }

    func cycleTab(next: Bool, browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> (ok: Bool, output: String) {
        let keys = next ? ["ctrl", "tab"] : ["ctrl", "shift", "tab"]
        return await dispatchBrowserShortcut(keys: keys, browserName: browserName, targetApp: targetApp) { browser in
            next ? "Switched to next tab in \(browser)." : "Switched to previous tab in \(browser)."
        }
    }

    func refreshPage(browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> (ok: Bool, output: String) {
        await dispatchBrowserShortcut(keys: ["cmd", "r"], browserName: browserName, targetApp: targetApp) { browser in
            "Refreshed page in \(browser)."
        }
    }

    func navigateHistory(back: Bool, browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> (ok: Bool, output: String) {
        let keys = back ? ["cmd", "["] : ["cmd", "]"]
        return await dispatchBrowserShortcut(keys: keys, browserName: browserName, targetApp: targetApp) { browser in
            back ? "Went back in \(browser)." : "Went forward in \(browser)."
        }
    }

    func openPrivateWindow(browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> (ok: Bool, output: String) {
        let browser = resolveTargetBrowser(explicitName: browserName, targetApp: targetApp)
        let keys = browser.lowercased().contains("firefox") ? ["cmd", "shift", "p"] : ["cmd", "shift", "n"]
        return await dispatchBrowserShortcut(keys: keys, browserName: browser, targetApp: targetApp) { b in
            "Opened a private window in \(b)."
        }
    }

    func getActiveTabState(browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> ActiveTabInfo? {
        let browser = resolveTargetBrowser(explicitName: browserName, targetApp: targetApp)
        let script: String
        if browser == "Safari" {
            script = """
            tell application "Safari"
                if (count of windows) = 0 then return ""
                set t to current tab of front window
                return (name of t) & "|||" & (URL of t)
            end tell
            """
        } else {
            script = """
            tell application "\(browser)"
                if (count of windows) = 0 then return ""
                set t to active tab of front window
                return (title of t) & "|||" & (URL of t)
            end tell
            """
        }
        let res = await MacSystemInspector.shared.runProcessAsync("/usr/bin/osascript", arguments: ["-e", script])
        guard res.exitCode == 0 else { return nil }
        let out = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !out.isEmpty else { return nil }
        let parts = out.components(separatedBy: "|||")
        return ActiveTabInfo(
            browser: browser,
            title: parts.first ?? "",
            url: parts.count > 1 ? parts[1] : ""
        )
    }

    func listTabs(browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> (ok: Bool, output: String) {
        let browser = resolveTargetBrowser(explicitName: browserName, targetApp: targetApp)

        // 1. Try pure Accessibility tab inspection FIRST (zero AppleScript Automation privacy popups!)
        let axTabs = await MainActor.run {
            NativeComputerController.shared.listBrowserTabsViaAccessibility(browserName: browser)
        }
        if !axTabs.isEmpty {
            let numbered = axTabs.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            return (true, "\(browser) tabs (\(axTabs.count)):\n\(numbered)")
        }

        // 2. Fallback to AppleScript tab inspection (returns full URLs when Automation permission is granted)
        let script: String
        if browser == "Safari" {
            script = """
            tell application "Safari"
                if (count of windows) = 0 then return "No open Safari windows."
                set outLines to {}
                set idx to 1
                repeat with t in tabs of front window
                    set end of outLines to (idx as string) & ". " & (name of t) & " — " & (URL of t)
                    set idx to idx + 1
                end repeat
                set AppleScript's text item delimiters to linefeed
                return outLines as string
            end tell
            """
        } else {
            script = """
            tell application "\(browser)"
                if (count of windows) = 0 then return "No open \(browser) windows."
                set outLines to {}
                set idx to 1
                repeat with t in tabs of front window
                    set end of outLines to (idx as string) & ". " & (title of t) & " — " & (URL of t)
                    set idx to idx + 1
                end repeat
                set AppleScript's text item delimiters to linefeed
                return outLines as string
            end tell
            """
        }
        let res = await MacSystemInspector.shared.runProcessAsync("/usr/bin/osascript", arguments: ["-e", script])
        if res.exitCode != 0 {
            return (false, "Couldn't inspect \(browser) tabs — make sure \(browser) is open and Accessibility or Automation is enabled in System Settings.")
        }
        let out = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return (true, out.isEmpty ? "No open tabs in \(browser)." : "\(browser) tabs:\n\(out)")
    }

    func switchTab(index: Int, browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> (ok: Bool, output: String) {
        let browser = resolveTargetBrowser(explicitName: browserName, targetApp: targetApp)
        let safeIdx = max(1, index)

        // 1. Try pure Accessibility AXPress on the tab element FIRST (zero CGEvent, zero Automation popup!)
        let axSwitch = await MainActor.run { NativeComputerController.shared }
        let axRes = await axSwitch.switchBrowserTabViaAccessibility(browserName: browser, index: safeIdx)
        if axRes.ok {
            return (true, axRes.message)
        }

        // 2. Fallback: Cmd+1..8 via cgSessionEventTap (works in Chrome, Safari, Arc, Brave, Edge!)
        if safeIdx <= 8, (AXIsProcessTrusted() || CGPreflightPostEventAccess()),
           let app = await resolveRunningBrowserApp(named: browser) {
            let snap = await axSwitch.observe(targetApp: app, includeScreenshot: false)
            let keyRes = await axSwitch.pressHotkey(stateID: snap.stateID, keys: ["cmd", "\(safeIdx)"])
            if keyRes.ok {
                return (true, "Switched to tab \(safeIdx) in \(browser).")
            }
        }

        // 3. Fallback to AppleScript (supports tab index > 8 when Automation is enabled)
        let script: String
        if browser == "Safari" {
            script = """
            tell application "Safari"
                activate
                if (count of windows) > 0 and (count of tabs of front window) >= \(safeIdx) then
                    set current tab of front window to tab \(safeIdx) of front window
                    return "Switched to tab \(safeIdx): " & (name of current tab of front window)
                end if
                return "Tab \(safeIdx) not found."
            end tell
            """
        } else {
            script = """
            tell application "\(browser)"
                activate
                if (count of windows) > 0 and (count of tabs of front window) >= \(safeIdx) then
                    set active tab index of front window to \(safeIdx)
                    return "Switched to tab \(safeIdx): " & (title of active tab of front window)
                end if
                return "Tab \(safeIdx) not found."
            end tell
            """
        }
        let res = await MacSystemInspector.shared.runProcessAsync("/usr/bin/osascript", arguments: ["-e", script])
        return res.exitCode == 0
            ? (true, res.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
            : (false, "Couldn't switch to tab \(safeIdx) in \(browser).")
    }

    func closeTab(index: Int?, browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> (ok: Bool, output: String) {
        let browser = resolveTargetBrowser(explicitName: browserName, targetApp: targetApp)

        // 1. For closing the current tab (no specific index), Cmd+W via Accessibility needs ZERO Automation popups!
        if index == nil, (AXIsProcessTrusted() || CGPreflightPostEventAccess()),
           let app = await resolveRunningBrowserApp(named: browser) {
            let computer = await MainActor.run { NativeComputerController.shared }
            let snap = await computer.observe(targetApp: app, includeScreenshot: false)
            let keyRes = await computer.pressHotkey(stateID: snap.stateID, keys: ["cmd", "w"])
            if keyRes.ok {
                return (true, "Closed the active tab in \(browser).")
            }
        }

        // 2. Fallback to AppleScript
        let script: String
        if browser == "Safari" {
            if let index {
                script = "tell application \"Safari\" to close tab \(max(1, index)) of front window"
            } else {
                script = "tell application \"Safari\" to close current tab of front window"
            }
        } else {
            if let index {
                script = "tell application \"\(browser)\" to close tab \(max(1, index)) of front window"
            } else {
                script = "tell application \"\(browser)\" to close active tab of front window"
            }
        }
        let res = await MacSystemInspector.shared.runProcessAsync("/usr/bin/osascript", arguments: ["-e", script])
        return res.exitCode == 0
            ? (true, "Closed tab in \(browser).")
            : (false, "Couldn't close tab in \(browser).")
    }

    func navigate(url rawURL: String, browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> String {
        let browser = resolveTargetBrowser(explicitName: browserName, targetApp: targetApp)
        return await MacSystemInspector.shared.openInBrowser(browserName: browser, url: rawURL)
    }

    func readActivePageText(browserName: String? = nil, targetApp: NSRunningApplication? = nil) async -> String {
        let browser = resolveTargetBrowser(explicitName: browserName, targetApp: targetApp)
        let js = "document.body ? document.body.innerText.slice(0, 3500) : ''"
        let script: String
        if browser == "Safari" {
            script = """
            tell application "Safari"
                if (count of windows) = 0 then return ""
                return do JavaScript "\(js)" in current tab of front window
            end tell
            """
        } else {
            script = """
            tell application "\(browser)"
                if (count of windows) = 0 then return ""
                return execute active tab of front window javascript "\(js)"
            end tell
            """
        }
        let res = await MacSystemInspector.shared.runProcessAsync("/usr/bin/osascript", arguments: ["-e", script])
        let out = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if res.exitCode == 0 && !out.isEmpty {
            return out
        }
        // Seamless fallback: if JS Apple Events are disabled, return tab metadata + ScreenVision OCR
        let tab = await getActiveTabState(browserName: browser)
        let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == browser })
        let vision = await ScreenVisionService.shared.captureActiveScreen(targetApp: app, fullScreen: false)
        var parts: [String] = []
        if let tab { parts.append("Tab: \(tab.title) (\(tab.url))") }
        if !vision.ocrText.isEmpty { parts.append("Visible text:\n\(String(vision.ocrText.prefix(2500)))") }
        return parts.isEmpty ? "Couldn't read active page content." : parts.joined(separator: "\n")
    }
}

// MARK: - 3. Native Terminal & File Controller (Mirrors NOCA `terminal_controller :8002`)

/// Scoped filesystem + shell execution controller with cancellation support and output limits.
final class NativeTerminalController: @unchecked Sendable {
    static let shared = NativeTerminalController()

    private let lock = NSLock()
    private var activeProcess: Process?

    private init() {}

    func terminateActiveProcess() {
        lock.lock()
        let proc = activeProcess
        activeProcess = nil
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    func resolvePath(_ raw: String) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if trimmed.isEmpty || trimmed == "~" {
            return home
        }
        // Auto-correct hallucinated model home directories like "/Users/sia/Downloads" or "/Users/user/Desktop"
        let hallucinatedPrefixes = ["/Users/sia", "/Users/user", "/Users/username", "/Users/yourname", "/home/user"]
        for bad in hallucinatedPrefixes {
            if trimmed.lowercased() == bad.lowercased() {
                return home
            }
            if trimmed.lowercased().hasPrefix(bad.lowercased() + "/") {
                let suffix = String(trimmed.dropFirst(bad.count + 1))
                return home.appendingPathComponent(suffix).standardizedFileURL
            }
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return home
            .appendingPathComponent(expanded)
            .standardizedFileURL
    }

    func listDirectory(path rawPath: String, maxEntries: Int = 50) -> (ok: Bool, output: String) {
        let url = resolvePath(rawPath)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return (false, "Directory not found: \(url.path)")
        }
        do {
            let items = try fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
            let sorted = items.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            let lines = sorted.prefix(maxEntries).map { item -> String in
                let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                let dirMark = (vals?.isDirectory == true) ? "/" : ""
                let sizeStr = (vals?.isDirectory == true) ? "dir" : "\(vals?.fileSize ?? 0)B"
                return "- \(item.lastPathComponent)\(dirMark) (\(sizeStr))"
            }
            let suffix = sorted.count > maxEntries ? "\n... and \(sorted.count - maxEntries) more items." : ""
            return (true, "Contents of \(url.path) (\(sorted.count) items):\n" + lines.joined(separator: "\n") + suffix)
        } catch {
            return (false, "Failed to list \(url.path): \(error.localizedDescription)")
        }
    }

    func readFile(path rawPath: String, maxChars: Int = 4000) -> (ok: Bool, output: String) {
        let url = resolvePath(rawPath)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return (false, "File not found: \(url.path)")
        }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let clipped = String(text.prefix(max(200, min(12000, maxChars))))
            let suffix = text.count > clipped.count ? "\n...[truncated \(text.count - clipped.count) chars]" : ""
            return (true, "File \(url.path) (\(text.count) chars):\n\(clipped)\(suffix)")
        } catch {
            return (false, "Couldn't read text file \(url.path): \(error.localizedDescription)")
        }
    }

    func writeFile(path rawPath: String, content: String, append: Bool = false) -> (ok: Bool, output: String) {
        let url = resolvePath(rawPath)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if append && fm.fileExists(atPath: url.path) {
                let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                try (existing + content).write(to: url, atomically: true, encoding: .utf8)
                return (true, "Appended \(content.count) chars to \(url.path).")
            } else {
                try content.write(to: url, atomically: true, encoding: .utf8)
                return (true, "Wrote \(content.count) chars to \(url.path).")
            }
        } catch {
            return (false, "Failed to write \(url.path): \(error.localizedDescription)")
        }
    }

    func searchInFiles(query: String, directory rawPath: String, maxMatches: Int = 25) async -> (ok: Bool, output: String) {
        let dir = resolvePath(rawPath)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            return (false, "Directory not found: \(dir.path)")
        }
        let res = await MacSystemInspector.shared.runProcessAsync(
            "/usr/bin/grep",
            arguments: ["-rnI", "-m", "3", "--exclude-dir=.git", "--exclude-dir=node_modules", "--exclude-dir=.build", query, dir.path]
        )
        let lines = res.stdout.split(separator: "\n").prefix(maxMatches).map(String.init)
        if lines.isEmpty {
            return (true, "No matches for '\(query)' inside \(dir.path).")
        }
        return (true, "Matches for '\(query)' in \(dir.path):\n" + lines.joined(separator: "\n"))
    }

    func runShellCommand(
        _ command: String,
        cwd rawCwd: String? = nil,
        timeoutSeconds: Double = 25.0
    ) async -> (exitCode: Int32, stdout: String, stderr: String, timedOut: Bool) {
        let workingDir = resolvePath(rawCwd ?? "~")
        return await Task.detached(priority: .userInitiated) {
            self.runShellCommandSync(command, workingDir: workingDir, timeoutSeconds: timeoutSeconds)
        }.value
    }

    private func runShellCommandSync(
        _ command: String,
        workingDir: URL,
        timeoutSeconds: Double
    ) -> (exitCode: Int32, stdout: String, stderr: String, timedOut: Bool) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-lc", command]
        if FileManager.default.fileExists(atPath: workingDir.path) {
            proc.currentDirectoryURL = workingDir
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let timedOutBox = LockedBool()

        do {
            try proc.run()
        } catch {
            return (-1, "", "Failed to start shell: \(error.localizedDescription)", false)
        }

        lock.lock()
        activeProcess = proc
        lock.unlock()

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + timeoutSeconds)
        timer.setEventHandler {
            if proc.isRunning {
                timedOutBox.set(true)
                proc.terminate()
            }
        }
        timer.resume()

        // Read stdout and stderr concurrently to avoid pipe deadlocks
        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        proc.waitUntilExit()
        timer.cancel()
        group.wait()

        lock.lock()
        if activeProcess === proc {
            activeProcess = nil
        }
        lock.unlock()

        let stdout = String(String(data: outData, encoding: .utf8)?.prefix(4000) ?? "")
        let stderr = String(String(data: errData, encoding: .utf8)?.prefix(2000) ?? "")
        return (proc.terminationStatus, stdout, stderr, timedOutBox.get())
    }

    private final class LockedBool: @unchecked Sendable {
        private let l = NSLock()
        private var v = false
        func set(_ newVal: Bool) { l.lock(); v = newVal; l.unlock() }
        func get() -> Bool { l.lock(); defer { l.unlock() }; return v }
    }
}
