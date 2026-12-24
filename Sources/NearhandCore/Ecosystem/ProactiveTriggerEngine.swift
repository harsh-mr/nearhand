import Foundation

public enum TriggerKind: Codable, Equatable, Sendable {
    case downloadsFileAdded(keyword: String)
    case appActivated(bundleID: String)
}

public struct AutomationRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: TriggerKind
    public var suggestedTitle: String
    public var suggestedGoal: String
    public var isEnabled: Bool

    public init(
        id: String,
        name: String,
        kind: TriggerKind,
        suggestedTitle: String,
        suggestedGoal: String,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.suggestedTitle = suggestedTitle
        self.suggestedGoal = suggestedGoal
        self.isEnabled = isEnabled
    }
}

public struct ProactiveSuggestion: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var ruleID: String
    public var title: String
    public var detail: String
    public var goal: String
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        ruleID: String,
        title: String,
        detail: String,
        goal: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.ruleID = ruleID
        self.title = title
        self.detail = detail
        self.goal = goal
        self.createdAt = createdAt
    }
}

/// Evaluates local file and app events to propose proactive one-click help (never auto-executes risky actions).
public final class ProactiveTriggerEngine: @unchecked Sendable {
    public var rules: [AutomationRule]
    private let cooldownSeconds: TimeInterval
    private let lock = NSLock()
    private var lastFiredAt: [String: Date] = [:]

    public static let defaultRules: [AutomationRule] = [
        AutomationRule(
            id: "rule-flight-pdf",
            name: "Flight Ticket Landed",
            kind: .downloadsFileAdded(keyword: "flight"),
            suggestedTitle: "Travel Check-In Ready",
            suggestedGoal: "travel check-in",
            isEnabled: true
        ),
        AutomationRule(
            id: "rule-ticket-pdf",
            name: "Ticket / PNR Landed",
            kind: .downloadsFileAdded(keyword: "ticket"),
            suggestedTitle: "Travel Check-In Ready",
            suggestedGoal: "travel check-in",
            isEnabled: true
        ),
        AutomationRule(
            id: "rule-invoice-pdf",
            name: "Invoice / Receipt Landed",
            kind: .downloadsFileAdded(keyword: "invoice"),
            suggestedTitle: "Expense Pack Ready",
            suggestedGoal: "expense pack",
            isEnabled: true
        ),
        AutomationRule(
            id: "rule-receipt-pdf",
            name: "Receipt Landed",
            kind: .downloadsFileAdded(keyword: "receipt"),
            suggestedTitle: "Expense Pack Ready",
            suggestedGoal: "expense pack",
            isEnabled: true
        ),
        AutomationRule(
            id: "rule-zoom",
            name: "Zoom Call Detected",
            kind: .appActivated(bundleID: "us.zoom.xos"),
            suggestedTitle: "Start Bot-Free Meeting Notes?",
            suggestedGoal: "start_meeting_notes",
            isEnabled: true
        ),
        AutomationRule(
            id: "rule-teams",
            name: "Microsoft Teams Detected",
            kind: .appActivated(bundleID: "com.microsoft.teams2"),
            suggestedTitle: "Start Bot-Free Meeting Notes?",
            suggestedGoal: "start_meeting_notes",
            isEnabled: true
        ),
        AutomationRule(
            id: "rule-slack",
            name: "Slack Huddle / Chat Detected",
            kind: .appActivated(bundleID: "com.tinyspeck.slackmacgap"),
            suggestedTitle: "Privacy Checkup or Notes",
            suggestedGoal: "privacy checkup",
            isEnabled: true
        ),
    ]

    public init(rules: [AutomationRule] = ProactiveTriggerEngine.defaultRules, cooldownSeconds: TimeInterval = 300) {
        self.rules = rules
        self.cooldownSeconds = cooldownSeconds
    }

    public func evaluateFileAdded(url: URL, now: Date = Date()) -> [ProactiveSuggestion] {
        let lowerName = url.lastPathComponent.lowercased()
        var out: [ProactiveSuggestion] = []
        for rule in rules where rule.isEnabled {
            if case .downloadsFileAdded(let keyword) = rule.kind, lowerName.contains(keyword.lowercased()) {
                let dedupeKey = "\(rule.id):\(lowerName)"
                if shouldFire(key: dedupeKey, now: now) {
                    out.append(ProactiveSuggestion(
                        ruleID: rule.id,
                        title: rule.suggestedTitle,
                        detail: "Detected \(url.lastPathComponent) in watched folders.",
                        goal: rule.suggestedGoal,
                        createdAt: now
                    ))
                }
            }
        }
        return out
    }

    public func evaluateAppActivated(bundleID: String, appName: String, now: Date = Date()) -> [ProactiveSuggestion] {
        let lower = bundleID.lowercased()
        guard !lower.isEmpty, !PrivacyPolicy.isBlockedApp(lower) else { return [] }
        var out: [ProactiveSuggestion] = []
        for rule in rules where rule.isEnabled {
            if case .appActivated(let target) = rule.kind, lower == target.lowercased() {
                if shouldFire(key: rule.id, now: now) {
                    out.append(ProactiveSuggestion(
                        ruleID: rule.id,
                        title: rule.suggestedTitle,
                        detail: "\(appName) became active.",
                        goal: rule.suggestedGoal,
                        createdAt: now
                    ))
                }
            }
        }
        return out
    }

    private func shouldFire(key: String, now: Date) -> Bool {
        lock.withLock {
            if let last = lastFiredAt[key], now.timeIntervalSince(last) < cooldownSeconds {
                return false
            }
            lastFiredAt[key] = now
            return true
        }
    }
}
