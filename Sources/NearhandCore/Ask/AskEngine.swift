import Foundation

public enum AskResultKind: Equatable, Sendable {
    case memoryItem(MemoryItem)
    case action(AskAction)
}

public enum AskAction: Equatable, Sendable {
    case fillActiveForm
    case startMeetingNotes
    case stopMeetingNotes
    case createReminder(title: String, whenPhrase: String?)
    case runAppControl(command: String)
    case scanClipboardForLeaks
    case reindexFolders

    public var title: String {
        switch self {
        case .fillActiveForm: return "Fill active form"
        case .startMeetingNotes: return "Start offline meeting notes"
        case .stopMeetingNotes: return "Stop meeting & write brief"
        case .createReminder(let title, let when):
            return when.map { "Remind: \(title) (\($0))" } ?? "Remind: \(title)"
        case .runAppControl(let cmd): return "Control Mac: \(cmd)"
        case .scanClipboardForLeaks: return "Scan clipboard for secrets"
        case .reindexFolders: return "Re-index watched folders"
        }
    }

    public var subtitle: String {
        switch self {
        case .fillActiveForm: return "Inspects visible fields and shows an approval preview (never clicks Submit)"
        case .startMeetingNotes: return "Records locally on-device with no bots"
        case .stopMeetingNotes: return "Generates summary, decisions, tasks, and Calendar/Reminders drafts"
        case .createReminder: return "Adds a task to your default Apple Reminders list"
        case .runAppControl: return "Checked by Nearhand Safety Gate before running"
        case .scanClipboardForLeaks: return "Checks copied text for API keys, cards, PAN/SSN, or Vault secrets"
        case .reindexFolders: return "Scans Downloads and watched folders for new PDFs and receipts"
        }
    }
}

public struct AskResult: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var badge: String
    public var requiresTouchID: Bool
    public var kind: AskResultKind

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String,
        badge: String,
        requiresTouchID: Bool = false,
        kind: AskResultKind
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.requiresTouchID = requiresTouchID
        self.kind = kind
    }
}

/// Powers the ⌥Space "Ask Your Mac" bar: routes commands AND searches all local memory in <50 ms.
public final class AskEngine {
    private let store: SQLiteStore
    private let vault: PersonalVault

    public init(store: SQLiteStore, vault: PersonalVault) {
        self.store = store
        self.vault = vault
    }

    public func search(query: String, limit: Int = 8) -> [AskResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return defaultQuickActions()
        }

        var results: [AskResult] = []
        if let action = parseAction(trimmed) {
            results.append(
                AskResult(
                    id: "action-\(trimmed.lowercased())",
                    title: action.title,
                    subtitle: action.subtitle,
                    badge: "Action",
                    kind: .action(action)
                )
            )
        }

        let memoryHits = (try? store.hybridSearch(query: trimmed, limit: limit)) ?? []
        for item in memoryHits {
            let preview = item.requiresTouchID ? PersonalVault.lockedPlaceholder : item.value
            results.append(
                AskResult(
                    id: item.id,
                    title: item.title,
                    subtitle: "\(preview) · \(item.sourceLabel)",
                    badge: item.kind.rawValue,
                    requiresTouchID: item.requiresTouchID,
                    kind: .memoryItem(item)
                )
            )
        }

        return Array(results.prefix(limit))
    }

    public static func parseReminder(from raw: String) -> (title: String, whenPhrase: String?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let prefixes = ["remind me to ", "remind me ", "add reminder ", "reminder "]
        guard let prefix = prefixes.first(where: { lower.hasPrefix($0) }) else {
            return nil
        }
        let body = String(trimmed.dropFirst(prefix.count))
        let (title, when) = splitReminderTaskAndWhen(body)
        guard !title.isEmpty else { return nil }
        return (title, when)
    }

    public func parseAction(_ raw: String) -> AskAction? {
        let lower = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        if let parsed = Self.parseReminder(from: raw) {
            return .createReminder(title: parsed.title, whenPhrase: parsed.whenPhrase)
        }

        if ["fill form", "fill this form", "autofill form", "fill page"].contains(where: { lower.contains($0) }) {
            return .fillActiveForm
        }
        if ["start meeting", "record meeting", "take meeting notes", "start notes"].contains(where: { lower.contains($0) }) {
            return .startMeetingNotes
        }
        if ["stop meeting", "end meeting", "finish meeting", "write brief"].contains(where: { lower.contains($0) }) {
            return .stopMeetingNotes
        }
        if ["scan clipboard", "check clipboard", "check leaks"].contains(where: { lower.contains($0) }) {
            return .scanClipboardForLeaks
        }
        if ["reindex", "re-index", "scan downloads"].contains(where: { lower.contains($0) }) {
            return .reindexFolders
        }

        // Route deterministic app control verbs
        let controlPrefixes = [
            "tile ", "snap ", "maximize", "center window", "open ", "switch to ",
            "scroll ", "export as ", "menu ", "undo", "new tab", "close tab",
        ]
        if controlPrefixes.contains(where: { lower.hasPrefix($0) || lower == $0.trimmingCharacters(in: .whitespaces) }) {
            return .runAppControl(command: raw)
        }

        return nil
    }

    private static func splitReminderTaskAndWhen(_ text: String) -> (String, String?) {
        let markers = [" tomorrow", " today", " tonight", " next ", " on ", " at ", " by "]
        let lower = text.lowercased()
        for marker in markers {
            if let range = lower.range(of: marker) {
                let offset = lower.distance(from: lower.startIndex, to: range.lowerBound)
                let splitIdx = text.index(text.startIndex, offsetBy: offset)
                let task = String(text[..<splitIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                let when = String(text[splitIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !task.isEmpty {
                    return (task, when.isEmpty ? nil : when)
                }
            }
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), nil)
    }

    private func defaultQuickActions() -> [AskResult] {
        [
            AskResult(id: "qa-form", title: AskAction.fillActiveForm.title, subtitle: AskAction.fillActiveForm.subtitle, badge: "Form", kind: .action(.fillActiveForm)),
            AskResult(id: "qa-meeting", title: AskAction.startMeetingNotes.title, subtitle: AskAction.startMeetingNotes.subtitle, badge: "Meeting", kind: .action(.startMeetingNotes)),
            AskResult(id: "qa-tile", title: "Tile active window left", subtitle: "Quick window management via Accessibility", badge: "Control", kind: .action(.runAppControl(command: "tile left"))),
            AskResult(id: "qa-guard", title: AskAction.scanClipboardForLeaks.title, subtitle: AskAction.scanClipboardForLeaks.subtitle, badge: "Privacy", kind: .action(.scanClipboardForLeaks)),
        ]
    }
}
