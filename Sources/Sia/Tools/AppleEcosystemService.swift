import Foundation
import EventKit

enum CalendarQueryRange {
    case today
    case tomorrow
    case thisWeek
    case nextEvent
}

/// Native Apple Ecosystem bridge for Sia:
/// - EventKit Calendar (read schedule, next meeting, create events with natural dates)
/// - EventKit Apple Reminders (list, add with optional due date, mark complete)
/// - Optional Apple Notes & Obsidian/Markdown vault sync for quick voice notes
@MainActor
final class AppleEcosystemService {
    static let shared = AppleEcosystemService()

    private var eventStore = EKEventStore()
    private let permissions = PermissionsManager.shared

    private init() {}

    /// Rebuilds/resets the long-lived EKEventStore after newly granted EventKit permissions
    /// so calendars & reminders become immediately visible without restarting Sia.
    func resetEventStore() {
        eventStore.reset()
        eventStore = EKEventStore()
    }

    // MARK: - Apple Calendar

    func ensureCalendarAccess() async -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .fullAccess {
            permissions.calendarGranted = true
            return true
        }
        return await permissions.requestCalendarAccess()
    }

    func fetchCalendarSummary(range: CalendarQueryRange) async -> String {
        guard await ensureCalendarAccess() else {
            return "Please allow Calendar access for Sia in Settings so I can check your schedule."
        }

        let cal = Calendar.current
        let now = Date()
        let start: Date
        let end: Date
        let rangeLabel: String

        switch range {
        case .today:
            start = cal.startOfDay(for: now)
            end = cal.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(86400)
            rangeLabel = "today"
        case .tomorrow:
            let todayStart = cal.startOfDay(for: now)
            start = cal.date(byAdding: .day, value: 1, to: todayStart) ?? now.addingTimeInterval(86400)
            end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
            rangeLabel = "tomorrow"
        case .thisWeek:
            start = cal.startOfDay(for: now)
            end = cal.date(byAdding: .day, value: 7, to: start) ?? now.addingTimeInterval(7 * 86400)
            rangeLabel = "the next 7 days"
        case .nextEvent:
            start = now
            end = cal.date(byAdding: .day, value: 14, to: now) ?? now.addingTimeInterval(14 * 86400)
            rangeLabel = "upcoming"
        }

        let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = eventStore.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }

        if range == .nextEvent {
            guard let next = events.first(where: { $0.endDate > now }) else {
                return "You don't have any upcoming events on your calendar over the next two weeks."
            }
            let title = next.title ?? "Untitled event"
            return "Your next event is \(title), \(formatSpokenEventTime(next))."
        }

        guard !events.isEmpty else {
            return "Your calendar is completely clear for \(rangeLabel)."
        }

        let top = events.prefix(5).map { ev -> String in
            let title = ev.title ?? "Untitled event"
            return "\(title) \(formatSpokenEventTime(ev, includeDay: range == .thisWeek))"
        }

        let countWord = events.count == 1 ? "1 event" : "\(events.count) events"
        let suffix = events.count > 5 ? " Plus \(events.count - 5) more." : ""
        return "You have \(countWord) for \(rangeLabel): \(top.joined(separator: "; ")).\(suffix)"
    }

    func createCalendarEvent(title: String, startDate: Date, durationMinutes: Int = 60, notes: String? = nil) async -> String {
        guard await ensureCalendarAccess() else {
            return "Please allow Calendar access in Settings so I can schedule events for you."
        }

        guard let defaultCal = eventStore.defaultCalendarForNewEvents else {
            return "I couldn't find a default writable calendar on your Mac."
        }

        let event = EKEvent(eventStore: eventStore)
        event.calendar = defaultCal
        event.title = title
        event.startDate = startDate
        event.endDate = startDate.addingTimeInterval(TimeInterval(max(15, durationMinutes) * 60))
        if let notes, !notes.isEmpty { event.notes = notes }

        do {
            try eventStore.save(event, span: .thisEvent)
            let df = DateFormatter()
            df.dateStyle = .medium
            df.timeStyle = .short
            return "Added \(title) to your calendar for \(df.string(from: startDate))."
        } catch {
            return "I couldn't save that calendar event: \(error.localizedDescription)"
        }
    }

    // MARK: - Apple Reminders

    func ensureRemindersAccess() async -> Bool {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        if status == .fullAccess {
            permissions.remindersGranted = true
            return true
        }
        return await permissions.requestRemindersAccess()
    }

    func fetchRemindersSummary(dueTodayOnly: Bool = false) async -> String {
        guard await ensureRemindersAccess() else {
            return "Please allow Reminders access for Sia in Settings so I can check your Apple Reminders."
        }

        let predicate = eventStore.predicateForIncompleteReminders(
            withDueDateStarting: nil,
            ending: dueTodayOnly ? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())) : nil,
            calendars: nil
        )

        let reminders: [EKReminder] = await withCheckedContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { items in
                continuation.resume(returning: items ?? [])
            }
        }

        guard !reminders.isEmpty else {
            return dueTodayOnly
                ? "You have no Apple Reminders due today."
                : "You don't have any open Apple Reminders right now."
        }

        let sorted = reminders.sorted { lhs, rhs in
            let d1 = lhs.dueDateComponents?.date ?? .distantFuture
            let d2 = rhs.dueDateComponents?.date ?? .distantFuture
            return d1 < d2
        }

        let list = sorted.prefix(5).map { r -> String in
            let title = r.title ?? "Untitled reminder"
            if let due = r.dueDateComponents?.date {
                let df = DateFormatter()
                df.dateStyle = Calendar.current.isDateInToday(due) ? .none : .short
                df.timeStyle = .short
                return "\(title) (due \(df.string(from: due)))"
            }
            return title
        }

        let countWord = sorted.count == 1 ? "1 reminder" : "\(sorted.count) reminders"
        return "You have \(countWord): \(list.joined(separator: "; "))."
    }

    func createReminder(title: String, dueDate: Date?) async -> String {
        guard await ensureRemindersAccess() else {
            return "Please allow Reminders access in Settings so I can add items to Apple Reminders."
        }

        guard let defaultList = eventStore.defaultCalendarForNewReminders() else {
            return "I couldn't find a default Reminders list on your Mac."
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = defaultList
        reminder.title = title

        if let dueDate {
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: dueDate)
            reminder.dueDateComponents = comps
            reminder.addAlarm(EKAlarm(absoluteDate: dueDate))
        }

        do {
            try eventStore.save(reminder, commit: true)
            if let dueDate {
                let df = DateFormatter()
                df.dateStyle = .medium
                df.timeStyle = .short
                return "Added \(title) to your Apple Reminders for \(df.string(from: dueDate))."
            }
            return "Added \(title) to your Apple Reminders."
        } catch {
            return "I couldn't save that reminder: \(error.localizedDescription)"
        }
    }

    func completeReminder(matching query: String) async -> String {
        guard await ensureRemindersAccess() else {
            return "Please allow Reminders access in Settings first."
        }

        let predicate = eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let reminders: [EKReminder] = await withCheckedContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { items in
                continuation.resume(returning: items ?? [])
            }
        }

        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let match = reminders.first(where: { ($0.title ?? "").lowercased().contains(q) }) else {
            return "I couldn't find an open reminder matching \(query)."
        }

        match.isCompleted = true
        do {
            try eventStore.save(match, commit: true)
            return "Marked \(match.title ?? query) as complete in Apple Reminders."
        } catch {
            return "I couldn't update that reminder: \(error.localizedDescription)"
        }
    }

    // MARK: - Apple Notes & Markdown / Obsidian Export

    func syncNoteIfEnabled(_ text: String) {
        let settings = SiaSettings.shared
        if settings.syncNotesToAppleNotes {
            Task.detached(priority: .utility) {
                _ = Self.appendToAppleNotes(text: text)
            }
        }
        let mdFolder = settings.markdownNotesFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mdFolder.isEmpty {
            _ = Self.appendToMarkdownFolder(text: text, folderPath: mdFolder)
        }
    }

    @discardableResult
    nonisolated static func appendToAppleNotes(text: String) -> Bool {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .short
        let entry = "[\(df.string(from: Date()))] \(text)"
        let htmlEscaped = entry
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "<br/>")
        let escaped = htmlEscaped
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let script = """
        tell application "Notes"
            set targetName to "Sia Notes"
            if not (exists note targetName) then
                try
                    make new note at default folder of default account with properties {name:targetName, body:"<h1>Sia Notes</h1><p>\(escaped)</p>"}
                on error
                    make new note at folder 1 with properties {name:targetName, body:"<h1>Sia Notes</h1><p>\(escaped)</p>"}
                end try
            else
                set targetNote to note targetName
                set body of targetNote to (body of targetNote) & "<p>\(escaped)</p>"
            end if
        end tell
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    @discardableResult
    nonisolated static func appendToMarkdownFolder(text: String, folderPath: String) -> Bool {
        let expanded = (folderPath as NSString).expandingTildeInPath
        let dirURL = URL(fileURLWithPath: expanded, isDirectory: true)
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: dirURL.path) {
                try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            }
            let fileURL = dirURL.appendingPathComponent("Sia Notes.md")
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm"
            let line = "- [\(df.string(from: Date()))] \(text)\n"
            if fm.fileExists(atPath: fileURL.path), let existing = try? String(contentsOf: fileURL, encoding: .utf8) {
                try (existing + line).write(to: fileURL, atomically: true, encoding: .utf8)
            } else {
                try ("# Sia Notes\n\n" + line).write(to: fileURL, atomically: true, encoding: .utf8)
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - Formatting

    private func formatSpokenEventTime(_ event: EKEvent, includeDay: Bool = true) -> String {
        if event.isAllDay {
            if Calendar.current.isDateInToday(event.startDate) { return "all day today" }
            if Calendar.current.isDateInTomorrow(event.startDate) { return "all day tomorrow" }
            let df = DateFormatter()
            df.dateFormat = "EEEE, MMM d"
            return "all day on \(df.string(from: event.startDate))"
        }
        let timeFmt = DateFormatter()
        timeFmt.timeStyle = .short
        let timeStr = timeFmt.string(from: event.startDate)

        if !includeDay {
            return "at \(timeStr)"
        }
        if Calendar.current.isDateInToday(event.startDate) {
            return "today at \(timeStr)"
        }
        if Calendar.current.isDateInTomorrow(event.startDate) {
            return "tomorrow at \(timeStr)"
        }
        let dayFmt = DateFormatter()
        dayFmt.dateFormat = "EEEE"
        return "on \(dayFmt.string(from: event.startDate)) at \(timeStr)"
    }
}
