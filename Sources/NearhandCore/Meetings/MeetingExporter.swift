import EventKit
import Foundation

public struct ResolvedDatePhrase: Codable, Equatable, Sendable {
    public var date: Date
    public var hasTime: Bool
    public var duration: TimeInterval
    public var matchedPhrase: String

    public init(date: Date, hasTime: Bool, duration: TimeInterval, matchedPhrase: String) {
        self.date = date
        self.hasTime = hasTime
        self.duration = duration
        self.matchedPhrase = matchedPhrase
    }
}

public enum MeetingExportError: LocalizedError {
    case remindersAccessDenied
    case calendarAccessDenied
    case missingDefaultList
    case missingDefaultCalendar

    public var errorDescription: String? {
        switch self {
        case .remindersAccessDenied:
            return "Allow Nearhand in System Settings → Privacy & Security → Reminders."
        case .calendarAccessDenied:
            return "Allow Nearhand in System Settings → Privacy & Security → Calendars."
        case .missingDefaultList:
            return "No default Reminders list found. Create one in Apple Reminders first."
        case .missingDefaultCalendar:
            return "No default Calendar found. Create one in Apple Calendar first."
        }
    }
}

/// Deduplicates EventKit exports so clicking "Add to Reminders" or "Add to Calendar" twice never duplicates items.
public final class ExportLedger: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String
    private let cap = 2_000

    public init(defaults: UserDefaults = .standard, storageKey: String = "nearhand.eventkit.exported.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func contains(_ key: String) -> Bool {
        Set(defaults.stringArray(forKey: storageKey) ?? []).contains(key)
    }

    public func record(_ keys: [String]) {
        var all = defaults.stringArray(forKey: storageKey) ?? []
        var seen = Set(all)
        for key in keys where seen.insert(key).inserted {
            all.append(key)
        }
        defaults.set(Array(all.suffix(cap)), forKey: storageKey)
    }
}

/// Least-privilege EventKit exporter:
/// - Calendar uses write-only access (`requestWriteOnlyAccessToEvents`) so Nearhand can add events without reading calendars.
/// - Reminders adds open tasks to `defaultCalendarForNewReminders()`.
public enum MeetingExporter {
    private static let dateDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)

    /// Resolves natural phrases ("tomorrow at 3pm", "Thursday", "next Monday 10am") using macOS NSDataDetector.
    public static func resolveDate(
        _ phrase: String,
        referenceDate: Date = Date(),
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ResolvedDatePhrase? {
        guard !phrase.isEmpty, let detector = dateDetector else { return nil }
        let sample = String(phrase.prefix(300))
        let range = NSRange(sample.startIndex..., in: sample)
        guard let match = detector.firstMatch(in: sample, range: range),
              let date = match.date
        else { return nil }

        let matchedText = Range(match.range, in: sample).map { String(sample[$0]) } ?? sample
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let isNoonDefault = parts.hour == 12 && parts.minute == 0 && !saysNoon(matchedText)
        return ResolvedDatePhrase(
            date: date,
            hasTime: !isNoonDefault,
            duration: match.duration,
            matchedPhrase: matchedText
        )
    }

    private static func saysNoon(_ phrase: String) -> Bool {
        phrase.range(
            of: #"(?i)\b(?:noon|midday)\b|\b12\s*(?:[:.h]\s*00\b|[ap]\.?\s?m\b)"#,
            options: .regularExpression
        ) != nil
    }

    public static func dueDateComponents(
        for resolved: ResolvedDatePhrase,
        calendar: Calendar = .current
    ) -> DateComponents {
        calendar.dateComponents(
            resolved.hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day],
            from: resolved.date
        )
    }

    /// Exports open action items to Apple Reminders, skipping already-exported items.
    @MainActor
    public static func exportReminders(
        session: MeetingSession,
        items: [MeetingActionItem],
        ledger: ExportLedger = ExportLedger()
    ) async throws -> Int {
        let pending = items.filter { !$0.completed && !ledger.contains("rem:\(session.id):\($0.id)") }
        guard !pending.isEmpty else { return 0 }

        let store = EKEventStore()
        let granted = (try? await store.requestFullAccessToReminders()) ?? false
        guard granted else { throw MeetingExportError.remindersAccessDenied }
        guard let list = store.defaultCalendarForNewReminders() else {
            throw MeetingExportError.missingDefaultList
        }

        var keys: [String] = []
        do {
            for item in pending {
                let reminder = EKReminder(eventStore: store)
                reminder.title = String(item.text.prefix(240))
                var notes = ["From Nearhand meeting: \(session.title)"]
                if let owner = item.owner, !owner.isEmpty { notes.append("Owner: \(owner)") }
                reminder.notes = notes.joined(separator: "\n")
                reminder.calendar = list
                if let due = item.duePhrase, let resolved = resolveDate(due, referenceDate: session.createdAt) {
                    reminder.dueDateComponents = dueDateComponents(for: resolved)
                }
                try store.save(reminder, commit: false)
                keys.append("rem:\(session.id):\(item.id)")
            }
            try store.commit()
            ledger.record(keys)
            return keys.count
        } catch {
            store.reset()
            throw error
        }
    }

    /// Adds one quick reminder from the ⌥Space Ask bar.
    @MainActor
    public static func createQuickReminder(title: String, whenPhrase: String?) async throws {
        let store = EKEventStore()
        let granted = (try? await store.requestFullAccessToReminders()) ?? false
        guard granted else { throw MeetingExportError.remindersAccessDenied }
        guard let list = store.defaultCalendarForNewReminders() else {
            throw MeetingExportError.missingDefaultList
        }

        let reminder = EKReminder(eventStore: store)
        reminder.title = String(title.prefix(240))
        reminder.notes = "Added via Nearhand"
        reminder.calendar = list
        if let whenPhrase, let resolved = resolveDate(whenPhrase) {
            reminder.dueDateComponents = dueDateComponents(for: resolved)
        }
        try store.save(reminder, commit: true)
    }

    /// Exports scheduled follow-up events using write-only Calendar permission.
    @MainActor
    public static func exportCalendarEvents(
        session: MeetingSession,
        events: [MeetingScheduledEvent],
        ledger: ExportLedger = ExportLedger()
    ) async throws -> Int {
        let pending = events.filter { $0.resolvedStart != nil && !ledger.contains("cal:\(session.id):\($0.id)") }
        guard !pending.isEmpty else { return 0 }

        let store = EKEventStore()
        let granted = (try? await store.requestWriteOnlyAccessToEvents()) ?? false
        guard granted else { throw MeetingExportError.calendarAccessDenied }
        guard let calendar = store.defaultCalendarForNewEvents else {
            throw MeetingExportError.missingDefaultCalendar
        }

        var keys: [String] = []
        do {
            for draft in pending {
                guard let start = draft.resolvedStart else { continue }
                let event = EKEvent(eventStore: store)
                event.title = String(draft.title.prefix(240))
                event.notes = "From Nearhand meeting: \(session.title)"
                event.calendar = calendar
                event.isAllDay = draft.isAllDay
                event.startDate = start
                event.endDate = draft.resolvedEnd ?? start.addingTimeInterval(draft.isAllDay ? 86_400 : 1800)
                try store.save(event, span: .thisEvent, commit: false)
                keys.append("cal:\(session.id):\(draft.id)")
            }
            try store.commit()
            ledger.record(keys)
            return keys.count
        } catch {
            store.reset()
            throw error
        }
    }
}
