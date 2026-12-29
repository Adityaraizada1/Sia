import Foundation
import UserNotifications

/// Manages native macOS timers, reminders, and persistent quick voice notes for Sia.
@MainActor
final class SiaProductivityStore: ObservableObject {
    static let shared = SiaProductivityStore()

    @Published private(set) var activeTimers: [SiaTimerItem] = []
    @Published private(set) var notes: [SiaNoteItem] = []

    var onTimerCompleted: ((SiaTimerItem) -> Void)?

    private var tickTimer: Timer?
    private let notesFileURL: URL
    private let timersFileURL: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("Sia", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.notesFileURL = dir.appendingPathComponent("notes.json")
        self.timersFileURL = dir.appendingPathComponent("timers.json")
        loadNotes()
        loadTimers()
    }

    // MARK: - Timers & Reminders

    func requestNotificationPermissionIfNeeded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    @discardableResult
    func addTimer(durationSeconds: TimeInterval, label: String) -> SiaTimerItem {
        let safeDuration = max(1, durationSeconds)
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = cleanLabel.isEmpty ? "Timer" : cleanLabel
        let item = SiaTimerItem(
            id: UUID(),
            label: finalLabel,
            durationSeconds: safeDuration,
            fireDate: Date().addingTimeInterval(safeDuration)
        )
        activeTimers.append(item)
        activeTimers.sort { $0.fireDate < $1.fireDate }
        saveTimers()
        ensureTickTimerRunning()
        requestNotificationPermissionIfNeeded()
        return item
    }

    func cancelTimer(id: UUID) {
        activeTimers.removeAll { $0.id == id }
        saveTimers()
        stopTickTimerIfEmpty()
    }

    func cancelTimers(matching query: String?) -> String {
        guard !activeTimers.isEmpty else {
            return "You don't have any active timers right now."
        }
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !q.isEmpty, q != "all", q != "my", q != "the", q != "timer" {
            let before = activeTimers.count
            activeTimers.removeAll { $0.label.lowercased().contains(q) }
            saveTimers()
            stopTickTimerIfEmpty()
            let removed = before - activeTimers.count
            if removed > 0 {
                return "Cancelled your \(q) timer."
            }
        }
        let count = activeTimers.count
        activeTimers.removeAll()
        saveTimers()
        stopTickTimerIfEmpty()
        return count == 1 ? "Cancelled your timer." : "Cancelled all \(count) timers."
    }

    func timerStatusSummary() -> String {
        guard !activeTimers.isEmpty else {
            return "You don't have any timers running right now."
        }
        if activeTimers.count == 1, let first = activeTimers.first {
            let spoke = Self.spokenDuration(first.remainingSeconds)
            if first.label.lowercased() == "timer" {
                return "You have \(spoke) left on your timer."
            }
            return "You have \(spoke) left on your \(first.label) timer."
        }
        let parts = activeTimers.prefix(3).map { item in
            let spoke = Self.spokenDuration(item.remainingSeconds)
            return "\(item.label) with \(spoke) left"
        }
        return "You have \(activeTimers.count) timers running: \(parts.joined(separator: ", "))."
    }

    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let total = max(1, Int(round(seconds)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h) \(h == 1 ? "hour" : "hours")") }
        if m > 0 { parts.append("\(m) \(m == 1 ? "minute" : "minutes")") }
        if s > 0 && h == 0 { parts.append("\(s) \(s == 1 ? "second" : "seconds")") }
        return parts.isEmpty ? "less than a second" : parts.joined(separator: " and ")
    }

    private func ensureTickTimerRunning() {
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkTimers()
            }
        }
    }

    private func stopTickTimerIfEmpty() {
        if activeTimers.isEmpty {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    private func checkTimers() {
        let now = Date()
        let expired = activeTimers.filter { $0.fireDate <= now }
        if !expired.isEmpty {
            activeTimers.removeAll { $0.fireDate <= now }
            saveTimers()
            for item in expired {
                postLocalNotification(for: item)
                onTimerCompleted?(item)
            }
        }
        // Trigger UI refresh for countdown display
        objectWillChange.send()
        stopTickTimerIfEmpty()
    }

    private func loadTimers() {
        guard let data = try? Data(contentsOf: timersFileURL),
              let decoded = try? JSONDecoder().decode([SiaTimerItem].self, from: data) else {
            activeTimers = []
            return
        }
        let now = Date()
        // Restore any timers that are still running (drop stale timers expired > 2 minutes ago)
        activeTimers = decoded.filter { $0.fireDate > now }.sorted { $0.fireDate < $1.fireDate }
        saveTimers()
        if !activeTimers.isEmpty {
            ensureTickTimerRunning()
        }
    }

    private func saveTimers() {
        if let data = try? JSONEncoder().encode(activeTimers) {
            try? data.write(to: timersFileURL, options: .atomic)
        }
    }

    private func postLocalNotification(for item: SiaTimerItem) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = item.label.lowercased() == "timer" ? "Sia Timer Finished" : "Sia Reminder: \(item.label)"
        content.body = "Your \(Self.spokenDuration(item.durationSeconds)) timer is done."
        content.sound = .default
        let req = UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Quick Voice Notes / Scratchpad

    func addNote(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Tell me what you'd like me to note down."
        }
        let item = SiaNoteItem(text: trimmed)
        notes.insert(item, at: 0)
        if notes.count > 40 {
            notes.removeLast()
        }
        saveNotes()
        AppleEcosystemService.shared.syncNoteIfEnabled(trimmed)
        return "Saved to your notes: \(trimmed)."
    }

    func deleteNote(id: UUID) {
        notes.removeAll { $0.id == id }
        saveNotes()
    }

    func clearNotes() -> String {
        guard !notes.isEmpty else {
            return "Your Sia notes are already empty."
        }
        notes.removeAll()
        saveNotes()
        return "Cleared all of your Sia notes."
    }

    func listNotesSummary(limit: Int = 5) -> String {
        guard !notes.isEmpty else {
            return "You don't have any saved notes yet. Just say 'Sia, note down' followed by anything you want to remember."
        }
        let top = notes.prefix(limit).enumerated().map { idx, n in
            "\(idx + 1). \(n.text)"
        }.joined(separator: " ")
        if notes.count == 1 {
            return "You have one note: \(notes[0].text)."
        }
        return "Here are your latest notes: \(top)"
    }

    private func loadNotes() {
        guard let data = try? Data(contentsOf: notesFileURL),
              let decoded = try? JSONDecoder().decode([SiaNoteItem].self, from: data) else {
            notes = []
            return
        }
        notes = decoded
    }

    private func saveNotes() {
        if let data = try? JSONEncoder().encode(notes) {
            try? data.write(to: notesFileURL, options: .atomic)
        }
    }
}
