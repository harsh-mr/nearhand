import EventKit
import Foundation

/// Optional read-only Apple Calendar sync. Reads upcoming and recent OS-synced events
/// (iCloud, Google, Outlook calendars already in macOS Calendar) so Smart Paste and Ask
/// know about flight bookings, meeting links, and agendas without any third-party OAuth.
public final class CalendarSource: @unchecked Sendable {
    private let eventStore = EKEventStore()
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    public init() {}

    public static var isFullAccessAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    public func requestReadAccess() async -> Bool {
        if Self.isFullAccessAuthorized { return true }
        return (try? await eventStore.requestFullAccessToEvents()) ?? false
    }

    @discardableResult
    public func sync(into store: SQLiteStore, daysBack: Int = 14, daysAhead: Int = 30) throws -> Int {
        guard Self.isFullAccessAuthorized else { return 0 }
        try store.deleteBySource(.calendar)

        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -daysBack, to: now) ?? now.addingTimeInterval(-14 * 86400)
        let end = Calendar.current.date(byAdding: .day, value: daysAhead, to: now) ?? now.addingTimeInterval(30 * 86400)
        let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = eventStore.events(matching: predicate)

        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        var imported = 0
        for event in events.prefix(150) {
            let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let notes = event.notes ?? ""
            let location = event.location ?? ""
            let combined = "\(title)\n\(location)\n\(notes)"

            let meetingLink = extractMeetingLink(from: combined) ?? event.url?.absoluteString
            let whenText = formatter.string(from: event.startDate)
            let subtitle = [whenText, location].filter { !$0.isEmpty }.joined(separator: " · ")

            let eventID = event.eventIdentifier ?? UUID().uuidString
            let item = MemoryItem(
                id: "cal-\(eventID)",
                kind: .calendarEvent,
                title: title,
                value: meetingLink ?? "\(title) (\(whenText))",
                subtitle: subtitle,
                source: .calendar,
                sourceLabel: "Calendar · \(event.calendar.title)",
                tags: ["calendar", "event", "schedule", meetingLink != nil ? "link" : ""].filter { !$0.isEmpty },
                requiresTouchID: false,
                extractedFields: [
                    "start": whenText,
                    "location": location,
                    "link": meetingLink ?? "",
                ].filter { !$0.value.isEmpty },
                updatedAt: event.startDate
            )
            try store.upsert(item, searchableBody: combined)
            imported += 1

            // Also extract flight PNRs directly from Calendar events (e.g. Gmail → Calendar auto-added flights).
            let syntheticURL = URL(fileURLWithPath: "/calendar/\(eventID).txt")
            let extracted = DocumentExtractor.extractItems(
                fromText: combined,
                fileURL: syntheticURL,
                source: .calendar,
                updatedAt: event.startDate
            )
            for pnrItem in extracted where pnrItem.kind == .travelPNR {
                var copy = pnrItem
                copy.id = "cal-pnr-\(eventID)"
                copy.filePath = nil
                copy.sourceLabel = "Calendar · \(title)"
                try store.upsert(copy, searchableBody: combined)
                imported += 1
            }
        }
        return imported
    }

    private func extractMeetingLink(from text: String) -> String? {
        guard let detector = Self.linkDetector else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, range: range) {
            guard let url = match.url?.absoluteString else { continue }
            let lower = url.lowercased()
            if lower.contains("zoom.us") || lower.contains("meet.google.com")
                || lower.contains("teams.microsoft.com") || lower.contains("cal.com")
                || lower.contains("calendly.com")
            {
                return url
            }
        }
        return nil
    }
}
