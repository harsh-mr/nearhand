import AppKit
import Foundation

public struct AgentToolDefinition: Equatable, Sendable {
    public var name: String
    public var description: String
    public var parameters: [String]
    public var requiresApprovalByDefault: Bool

    public init(name: String, description: String, parameters: [String], requiresApprovalByDefault: Bool = false) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.requiresApprovalByDefault = requiresApprovalByDefault
    }
}

/// Safe local tool registry exposed to the multi-step AgentOrchestrator.
/// All outputs pass through SecretLeakGuard, Touch ID secrets stay masked, and sensitive actions pause for approval.
public final class AgentToolRegistry: @unchecked Sendable {
    public let store: SQLiteStore
    public let vault: PersonalVault
    public let ranker: SuggestionRanker
    public let controlEngine: AppControlEngine
    public let visionFallback: ScreenVisionFallback
    public let meetingStore: MeetingSessionStore
    public let config: NearhandConfig

    // Optional injectable hooks for headless unit testing without TCC/UI prompts.
    public var screenReader: (() -> ScreenContextSnapshot)?
    public var formInspector: (() -> FormFillPlan?)?
    public var menuLister: (() -> [ClosedMenuCommand])?
    public var reminderWriter: ((String, String?) async throws -> Void)?
    public var controlExecutor: ((ControlPlan, Bool) -> String)?
    public var vaultSecretsProvider: (() -> [String])?

    public init(
        store: SQLiteStore,
        vault: PersonalVault,
        controlEngine: AppControlEngine = AppControlEngine(),
        visionFallback: ScreenVisionFallback = ScreenVisionFallback(),
        meetingStore: MeetingSessionStore = MeetingSessionStore(),
        config: NearhandConfig = NearhandConfig.load()
    ) {
        self.store = store
        self.vault = vault
        self.ranker = SuggestionRanker(store: store, vault: vault)
        self.controlEngine = controlEngine
        self.visionFallback = visionFallback
        self.meetingStore = meetingStore
        self.config = config
    }

    public static let definitions: [AgentToolDefinition] = [
        AgentToolDefinition(
            name: "search_memory",
            description: "Hybrid keyword + semantic search over local files, invoices, PNRs, contacts, snippets, and meeting notes. Vault secrets stay masked.",
            parameters: ["query"]
        ),
        AgentToolDefinition(
            name: "read_screen",
            description: "Reads active app, window title, focused field label, and safe nearby text (plus optional compositor-safe Vision OCR). Blocks password managers and password fields.",
            parameters: []
        ),
        AgentToolDefinition(
            name: "inspect_form",
            description: "Scans non-secure fields in the frontmost window and suggests local matches. Never clicks Submit.",
            parameters: []
        ),
        AgentToolDefinition(
            name: "list_closed_menus",
            description: "Lists enabled closed menu-bar items of the frontmost app via macOS Accessibility.",
            parameters: []
        ),
        AgentToolDefinition(
            name: "create_reminder",
            description: "Creates an Apple Reminder. Always pauses for human approval before saving.",
            parameters: ["title", "when"],
            requiresApprovalByDefault: true
        ),
        AgentToolDefinition(
            name: "run_app_action",
            description: "Runs a macOS window/app/menu command guarded by ControlSafetyGate. Destructive actions and blocked apps are denied; risky actions require approval.",
            parameters: ["command"]
        ),
        AgentToolDefinition(
            name: "scan_secrets",
            description: "Checks text for leaked API keys, cards, PAN/SSN, JWTs, or Vault secrets and returns redacted output.",
            parameters: ["text"]
        ),
        AgentToolDefinition(
            name: "generate_meeting_brief",
            description: "Turns a raw meeting transcript into summary, decisions, open questions, action items, and follow-up dates.",
            parameters: ["transcript", "title"]
        ),
        AgentToolDefinition(
            name: "done",
            description: "Finishes the task and reports a crisp plain-English summary to the user.",
            parameters: ["summary"]
        ),
    ]

    public static func promptCatalog() -> String {
        definitions.map { def in
            let params = def.parameters.isEmpty ? "none" : def.parameters.joined(separator: ", ")
            let note = def.requiresApprovalByDefault ? " [REQUIRES APPROVAL]" : ""
            return "- \(def.name)(\(params))\(note): \(def.description)"
        }.joined(separator: "\n")
    }

    public func scrub(_ text: String) -> String {
        let custom = vaultSecretsProvider?() ?? vault.sensitiveValuesForLeakGuard()
        let findings = SecretLeakGuard.scan(text, customSecrets: custom)
        return SecretLeakGuard.redact(text, findings: findings)
    }

    public func execute(_ call: AgentToolCall, approved: Bool = false) async -> AgentToolOutput {
        switch call.tool {
        case "search_memory":
            let query = call.arguments["query"] ?? ""
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return AgentToolOutput(text: "Error: missing 'query' parameter.")
            }
            let items = (try? store.hybridSearch(query: query, limit: 6)) ?? []
            if items.isEmpty {
                return AgentToolOutput(text: "No local memory items matched '\(query)'.")
            }
            let lines = items.map { item -> String in
                let value = item.requiresTouchID ? PersonalVault.lockedPlaceholder : scrub(String(item.value.prefix(160)))
                let extra = item.filePath.map { " | file: \($0)" } ?? ""
                return "• \(scrub(item.title)) [\(item.kind.rawValue)] — \(value)\(extra)"
            }
            return AgentToolOutput(text: lines.joined(separator: "\n"))

        case "read_screen":
            let snapshot = screenReader?() ?? ScreenContextReader().capture(extraBlockedApps: config.blockedApps)
            if snapshot.isBlockedApp
                || PrivacyPolicy.isBlockedApp(snapshot.bundleID, extraBlocked: config.blockedApps)
                || snapshot.isSecureField
            {
                return AgentToolOutput(text: "[BLOCKED_PROTECTED_CONTEXT]", isDenied: true)
            }
            var parts: [String] = [
                "App: \(snapshot.appName) (\(snapshot.bundleID))",
                "Window: \(snapshot.windowTitle)",
            ]
            if let url = snapshot.urlString, !url.isEmpty {
                parts.append("URL: \(url)")
            }
            if !snapshot.focusedLabel.isEmpty || !snapshot.focusedPlaceholder.isEmpty {
                parts.append("Focused field: \(snapshot.focusedLabel) \(snapshot.focusedPlaceholder)".trimmingCharacters(in: .whitespaces))
            }
            var nearby = snapshot.surroundingTexts
            if config.enableScreenVisionFallback && nearby.count < 2 && snapshot.focusedLabel.isEmpty {
                let ocrLines = await visionFallback.captureTextFallback(extraBlocked: config.blockedApps)
                nearby.append(contentsOf: ocrLines.prefix(10))
            }
            if !nearby.isEmpty {
                parts.append("Visible text: " + nearby.prefix(10).joined(separator: " | "))
            }
            return AgentToolOutput(text: scrub(parts.joined(separator: "\n")))

        case "inspect_form":
            let plan = formInspector?() ?? LiveFormFiller().inspectFrontmostForm(ranker: ranker)
            guard let plan else {
                return AgentToolOutput(text: "No accessible form found in the frontmost window (or app is blocked).")
            }
            if plan.matches.isEmpty {
                return AgentToolOutput(text: "Found form in \(plan.appName) with 0 matched fields (\(plan.skippedSecureCount) secure fields skipped).")
            }
            let lines = plan.matches.map { m in
                let preview = m.suggestion.requiresTouchID ? PersonalVault.lockedPlaceholder : scrub(m.suggestion.displayValue)
                return "• \(m.field.label) → \(preview)"
            }
            return AgentToolOutput(
                text: "Form in \(plan.appName) (never auto-submits, \(plan.skippedSecureCount) secure skipped):\n" + lines.joined(separator: "\n")
            )

        case "list_closed_menus":
            let commands: [ClosedMenuCommand]
            if let menuLister {
                commands = menuLister()
            } else {
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
                commands = ClosedMenuScanner().listCommands(pid: pid)
            }
            let enabled = commands.filter(\.isEnabled).prefix(25)
            guard !enabled.isEmpty else {
                return AgentToolOutput(text: "No closed menu commands readable (check Accessibility permission).")
            }
            return AgentToolOutput(text: enabled.map(\.displayName).joined(separator: "\n"))

        case "create_reminder":
            let title = (call.arguments["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                return AgentToolOutput(text: "Error: missing 'title' for reminder.")
            }
            let when = call.arguments["when"]
            if !approved {
                let whenNote = (when?.isEmpty == false) ? " (due: \(when!))" : ""
                return AgentToolOutput(
                    text: "Paused before saving Apple Reminder: '\(scrub(title))'\(whenNote).",
                    requiresApproval: true,
                    approvalReason: "Creating a reminder modifies your Apple Reminders list."
                )
            }
            do {
                if let reminderWriter {
                    try await reminderWriter(title, when)
                } else {
                    try await MeetingExporter.createQuickReminder(title: title, whenPhrase: when)
                }
                controlEngine.auditLog.record(ControlAuditEntry(
                    request: "agent create_reminder",
                    actionSummary: title,
                    targetApp: "Reminders",
                    outcome: "created"
                ))
                return AgentToolOutput(text: "Created Apple Reminder: \(scrub(title))")
            } catch {
                return AgentToolOutput(text: "Could not create reminder: \(error.localizedDescription)")
            }

        case "run_app_action":
            let command = (call.arguments["command"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else {
                return AgentToolOutput(text: "Error: missing 'command' parameter.")
            }
            let screen = screenReader?() ?? ScreenContextReader().capture(extraBlockedApps: config.blockedApps)
            let menus = menuLister?() ?? []
            let plan = controlEngine.plan(
                request: command,
                targetBundleID: screen.bundleID,
                isSecureField: screen.isSecureField,
                extraBlockedApps: config.blockedApps,
                availableMenus: menus
            )
            switch plan.safety {
            case .deny(let reason):
                controlEngine.auditLog.record(ControlAuditEntry(
                    request: command,
                    actionSummary: plan.action.summary,
                    targetApp: screen.appName,
                    outcome: "agent_denied: \(reason)"
                ))
                return AgentToolOutput(text: "Blocked: \(reason)", approvalReason: reason, isDenied: true)
            case .confirm(let reason) where !approved:
                return AgentToolOutput(
                    text: "Paused before running '\(plan.action.summary)'.",
                    requiresApproval: true,
                    approvalReason: reason
                )
            default:
                let result = controlExecutor?(plan, approved) ?? controlEngine.execute(plan, userConfirmed: approved)
                return AgentToolOutput(text: result)
            }

        case "scan_secrets":
            let raw = call.arguments["text"] ?? ""
            let custom = vaultSecretsProvider?() ?? vault.sensitiveValuesForLeakGuard()
            let findings = SecretLeakGuard.scan(raw, customSecrets: custom)
            if findings.isEmpty {
                return AgentToolOutput(text: "No secrets detected.")
            }
            let redacted = SecretLeakGuard.redact(raw, findings: findings)
            let labels = findings.map { "\($0.label) (\($0.maskedPreview))" }.joined(separator: ", ")
            return AgentToolOutput(text: "Detected \(findings.count) sensitive item(s): \(labels)\nRedacted preview: \(redacted)")

        case "generate_meeting_brief":
            let transcript = call.arguments["transcript"] ?? ""
            guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return AgentToolOutput(text: "Error: missing 'transcript' parameter.")
            }
            let brief = MeetingBriefEngine.generate(from: transcript)
            let title = call.arguments["title"] ?? "Agent Meeting Brief"
            let session = MeetingSession(
                title: title,
                segments: [MeetingSegment(speaker: "Transcript", text: transcript)],
                brief: brief
            )
            try? meetingStore.save(session, indexInto: store)
            return AgentToolOutput(
                text: scrub("Summary: \(brief.summary)\nDecisions: \(brief.decisions.count) | Tasks: \(brief.actionItems.count) | Events: \(brief.scheduledEvents.count)")
            )

        case "done":
            let summary = call.arguments["summary"] ?? "Finished."
            return AgentToolOutput(text: scrub(summary))

        default:
            return AgentToolOutput(text: "Unknown tool '\(call.tool)'. Use one of the listed tools.", isDenied: true)
        }
    }
}
