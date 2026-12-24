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

/// Safe local tool registry exposed to the multi-step AgentOrchestrator & SkillRunner.
/// All outputs pass through SecretLeakGuard, Touch ID secrets stay masked, and sensitive actions pause for approval.
public final class AgentToolRegistry: @unchecked Sendable {
    public let store: SQLiteStore
    public let vault: PersonalVault
    public let ranker: SuggestionRanker
    public let controlEngine: AppControlEngine
    public let visionFallback: ScreenVisionFallback
    public let meetingStore: MeetingSessionStore
    public let uiWalker: UITreeWalker
    public let computerHands: ComputerUseHands
    public let fileOrganizer: FileOrganizerHand
    public let shortcutsHand: ShortcutsHand
    public let skillStore: SkillStore
    public let preferencesStore: UserPreferencesStore
    public let mcpClientConfigStore: MCPClientConfigStore
    public let config: NearhandConfig

    // Optional injectable hooks for headless unit testing without TCC/UI prompts.
    public var screenReader: (() -> ScreenContextSnapshot)?
    public var uiTreeReader: (() -> ScreenUIState)?
    public var underMouseReader: (() -> UIElementNode?)?
    public var formInspector: (() -> FormFillPlan?)?
    public var menuLister: (() -> [ClosedMenuCommand])?
    public var reminderWriter: ((String, String?) async throws -> Void)?
    public var controlExecutor: ((ControlPlan, Bool) -> String)?
    public var vaultSecretsProvider: (() -> [String])?
    public var shortcutRunner: ((String, String?) -> AgentToolOutput)?
    public var mcpToolCaller: ((String, String, [String: Any]) async throws -> String)?
    public var urlOpener: ((URL) -> Bool)?

    public init(
        store: SQLiteStore,
        vault: PersonalVault,
        controlEngine: AppControlEngine = AppControlEngine(),
        visionFallback: ScreenVisionFallback = ScreenVisionFallback(),
        meetingStore: MeetingSessionStore = MeetingSessionStore(),
        uiWalker: UITreeWalker = UITreeWalker(),
        computerHands: ComputerUseHands = ComputerUseHands(),
        fileOrganizer: FileOrganizerHand = FileOrganizerHand(),
        shortcutsHand: ShortcutsHand = ShortcutsHand(),
        skillStore: SkillStore = SkillStore(),
        preferencesStore: UserPreferencesStore = UserPreferencesStore(),
        mcpClientConfigStore: MCPClientConfigStore = MCPClientConfigStore(),
        config: NearhandConfig = NearhandConfig.load()
    ) {
        self.store = store
        self.vault = vault
        self.ranker = SuggestionRanker(store: store, vault: vault)
        self.controlEngine = controlEngine
        self.visionFallback = visionFallback
        self.meetingStore = meetingStore
        self.uiWalker = uiWalker
        self.computerHands = computerHands
        self.fileOrganizer = fileOrganizer
        self.shortcutsHand = shortcutsHand
        self.skillStore = skillStore
        self.preferencesStore = preferencesStore
        self.mcpClientConfigStore = mcpClientConfigStore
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
            name: "inspect_ui_tree",
            description: "Reads all visible clickable buttons, tabs, links, fields, and coordinates in the frontmost window (wakes Chrome/Electron pages automatically). Blocks password managers.",
            parameters: []
        ),
        AgentToolDefinition(
            name: "click_ui",
            description: "Clicks a UI element by element_id, label, coordinates (x, y), or under_mouse=true via AXPress-first + CGEvent fallback, then verifies if the screen changed. Confirms sensitive buttons (Send/Pay/Delete/Submit).",
            parameters: ["element_id", "label", "x", "y", "under_mouse", "double_click"]
        ),
        AgentToolDefinition(
            name: "type_ui",
            description: "Types text into an element or focused field via Accessibility-first + Unicode fallback. Pauses if text contains secrets or presses Return.",
            parameters: ["text", "element_id", "press_return"]
        ),
        AgentToolDefinition(
            name: "press_keys",
            description: "Presses a keyboard shortcut like 'cmd+l', 'cmd+shift+p', or 'return'. Confirms destructive shortcuts like ⌘Q/⌘W.",
            parameters: ["keys"]
        ),
        AgentToolDefinition(
            name: "describe_under_mouse",
            description: "Identifies the exact button, icon, or control currently under the mouse cursor without taking a screenshot.",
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
            name: "open_url",
            description: "Opens an http/https link in the default browser after approval.",
            parameters: ["url"],
            requiresApprovalByDefault: true
        ),
        AgentToolDefinition(
            name: "organize_downloads",
            description: "Previews sorting loose Downloads files into Receipts, Travel, Screenshots, Documents, Archives. Pass apply=true (requires approval) to move files safely with undo.",
            parameters: ["folder", "apply"]
        ),
        AgentToolDefinition(
            name: "run_shortcut",
            description: "Runs an Apple Shortcut by name. Always pauses for human approval.",
            parameters: ["name", "input"],
            requiresApprovalByDefault: true
        ),
        AgentToolDefinition(
            name: "run_skill",
            description: "Runs one of Nearhand's built-in or custom everyday workflow skills.",
            parameters: ["name"]
        ),
        AgentToolDefinition(
            name: "call_mcp_tool",
            description: "Calls a configured external local MCP server tool. Requires approval and redacts secrets from output.",
            parameters: ["server", "tool", "arguments_json"],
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

    public func currentSecrets() -> [String] {
        vaultSecretsProvider?() ?? vault.sensitiveValuesForLeakGuard()
    }

    public func scrub(_ text: String) -> String {
        let findings = SecretLeakGuard.scan(text, customSecrets: currentSecrets())
        return SecretLeakGuard.redact(text, findings: findings)
    }

    private func captureUIState() -> ScreenUIState {
        uiTreeReader?() ?? uiWalker.captureFrontmost(extraBlockedApps: config.blockedApps)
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

        case "inspect_ui_tree":
            let state = captureUIState()
            if state.isBlockedApp || PrivacyPolicy.isBlockedApp(state.bundleID, extraBlocked: config.blockedApps) || state.isSecureFocused {
                return AgentToolOutput(text: "[BLOCKED_PROTECTED_CONTEXT]", isDenied: true)
            }
            return AgentToolOutput(text: scrub(state.compactDescription(maxElements: 50)))

        case "describe_under_mouse":
            let node = underMouseReader?() ?? uiWalker.elementUnderMouse(extraBlockedApps: config.blockedApps)
            guard let node else {
                return AgentToolOutput(text: "No readable control under your cursor (check Accessibility permission or app may be blocked).")
            }
            if node.isSecure {
                return AgentToolOutput(text: "[BLOCKED_PROTECTED_CONTEXT]", isDenied: true)
            }
            let helpNote = node.help.isEmpty ? "" : " — \(node.help)"
            let valNote = node.value.isEmpty ? "" : " (value: \(node.value))"
            return AgentToolOutput(text: scrub("\(node.shortRole) \"\(node.label)\"\(valNote)\(helpNote) @(\(Int(node.center.x)),\(Int(node.center.y)))"))

        case "click_ui":
            let state = captureUIState()
            let doubleClick = (call.arguments["double_click"] ?? "").lowercased() == "true"
            let rightClick = (call.arguments["right_click"] ?? "").lowercased() == "true"
            let prefs = preferencesStore.load()
            let approvedApps = Set(prefs.approvedAppBundleIDs)

            // Cursor hit-test mode ("click this")
            if (call.arguments["under_mouse"] ?? "").lowercased() == "true" {
                let decision = ComputerUseSafety.evaluate(
                    action: .clickUnderMouse,
                    targetBundleID: state.bundleID,
                    isSecureField: state.isSecureFocused,
                    policy: prefs.actingPolicy,
                    approvedBundleIDs: approvedApps,
                    extraBlockedApps: config.blockedApps,
                    vaultSecrets: currentSecrets()
                )
                if case .deny(let reason) = decision { return AgentToolOutput(text: "Blocked: \(reason)", approvalReason: reason, isDenied: true) }
                if case .confirm(let reason) = decision, !approved {
                    return AgentToolOutput(text: "Paused before clicking under your cursor.", requiresApproval: true, approvalReason: reason)
                }
                guard let node = underMouseReader?() ?? uiWalker.elementUnderMouse(extraBlockedApps: config.blockedApps) else {
                    return AgentToolOutput(text: "Could not find a control under your cursor.")
                }
                let result = computerHands.click(node: node, doubleClick: doubleClick, rightClick: rightClick)
                return AgentToolOutput(text: scrub(result))
            }

            // Element ID or label match
            let targetID = (call.arguments["element_id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let labelQuery = (call.arguments["label"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let matchedNode: UIElementNode? = !targetID.isEmpty
                ? state.elements.first(where: { $0.id == targetID })
                : (!labelQuery.isEmpty ? UITreeMatcher.findBest(query: labelQuery, in: state.elements) : nil)

            if let node = matchedNode {
                let decision = ComputerUseSafety.evaluate(
                    action: .clickElement(elementID: node.id, label: node.label, doubleClick: doubleClick, rightClick: rightClick),
                    targetBundleID: state.bundleID,
                    isSecureField: state.isSecureFocused || node.isSecure,
                    policy: prefs.actingPolicy,
                    approvedBundleIDs: approvedApps,
                    extraBlockedApps: config.blockedApps,
                    vaultSecrets: currentSecrets()
                )
                if case .deny(let reason) = decision { return AgentToolOutput(text: "Blocked: \(reason)", approvalReason: reason, isDenied: true) }
                if case .confirm(let reason) = decision, !approved {
                    return AgentToolOutput(text: "Paused before clicking '\(scrub(node.label))'.", requiresApproval: true, approvalReason: reason)
                }
                let result = computerHands.click(node: node, doubleClick: doubleClick, rightClick: rightClick)
                let after = captureUIState()
                let changed = computerHands.verifyChange(before: state, after: after)
                return AgentToolOutput(text: scrub("\(result) (screen changed: \(changed ? "yes" : "no"))"))
            }

            // Explicit coordinate fallback
            if let xStr = call.arguments["x"], let yStr = call.arguments["y"], let x = Double(xStr), let y = Double(yStr) {
                let decision = ComputerUseSafety.evaluate(
                    action: .clickPoint(x: x, y: y, label: labelQuery, doubleClick: doubleClick, rightClick: rightClick),
                    targetBundleID: state.bundleID,
                    isSecureField: state.isSecureFocused,
                    policy: prefs.actingPolicy,
                    approvedBundleIDs: approvedApps,
                    extraBlockedApps: config.blockedApps,
                    vaultSecrets: currentSecrets()
                )
                if case .deny(let reason) = decision { return AgentToolOutput(text: "Blocked: \(reason)", approvalReason: reason, isDenied: true) }
                if case .confirm(let reason) = decision, !approved {
                    return AgentToolOutput(text: "Paused before clicking (\(Int(x)), \(Int(y))).", requiresApproval: true, approvalReason: reason)
                }
                let result = computerHands.click(point: CGPoint(x: x, y: y), label: labelQuery, doubleClick: doubleClick, rightClick: rightClick)
                let after = captureUIState()
                let changed = computerHands.verifyChange(before: state, after: after)
                return AgentToolOutput(text: scrub("\(result) (screen changed: \(changed ? "yes" : "no"))"))
            }

            return AgentToolOutput(text: "Could not find UI element matching '\(labelQuery.isEmpty ? targetID : labelQuery)'. Run inspect_ui_tree first.")

        case "type_ui":
            let text = call.arguments["text"] ?? ""
            guard !text.isEmpty else { return AgentToolOutput(text: "Error: missing 'text' parameter.") }
            let targetID = (call.arguments["element_id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let pressReturn = (call.arguments["press_return"] ?? "").lowercased() == "true"
            let state = captureUIState()
            let node = targetID.isEmpty ? nil : state.elements.first(where: { $0.id == targetID })
            let prefs = preferencesStore.load()

            let decision = ComputerUseSafety.evaluate(
                action: .typeText(text: text, targetElementID: node?.id, pressReturn: pressReturn),
                targetBundleID: state.bundleID,
                isSecureField: state.isSecureFocused || (node?.isSecure ?? false),
                policy: prefs.actingPolicy,
                approvedBundleIDs: Set(prefs.approvedAppBundleIDs),
                extraBlockedApps: config.blockedApps,
                vaultSecrets: currentSecrets()
            )
            if case .deny(let reason) = decision { return AgentToolOutput(text: "Blocked: \(reason)", approvalReason: reason, isDenied: true) }
            if case .confirm(let reason) = decision, !approved {
                return AgentToolOutput(text: "Paused before typing '\(scrub(String(text.prefix(80))))'.", requiresApproval: true, approvalReason: reason)
            }
            let result = computerHands.type(text: text, into: node, pressReturn: pressReturn)
            return AgentToolOutput(text: scrub(result))

        case "press_keys":
            let rawKeys = (call.arguments["keys"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let combo = KeyCombo.parse(rawKeys) else {
                return AgentToolOutput(text: "Unknown key combo '\(rawKeys)'. Try e.g. 'cmd+l', 'return', 'escape'.")
            }
            let state = captureUIState()
            let prefs = preferencesStore.load()
            let decision = ComputerUseSafety.evaluate(
                action: .pressKeyCombo(combo),
                targetBundleID: state.bundleID,
                isSecureField: state.isSecureFocused,
                policy: prefs.actingPolicy,
                approvedBundleIDs: Set(prefs.approvedAppBundleIDs),
                extraBlockedApps: config.blockedApps,
                vaultSecrets: currentSecrets()
            )
            if case .deny(let reason) = decision { return AgentToolOutput(text: "Blocked: \(reason)", approvalReason: reason, isDenied: true) }
            if case .confirm(let reason) = decision, !approved {
                return AgentToolOutput(text: "Paused before pressing \(combo.displayName).", requiresApproval: true, approvalReason: reason)
            }
            return AgentToolOutput(text: computerHands.pressKeyCombo(combo))

        case "open_url":
            let rawURL = (call.arguments["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let state = captureUIState()
            let prefs = preferencesStore.load()
            let decision = ComputerUseSafety.evaluate(
                action: .openURL(rawURL),
                targetBundleID: state.bundleID,
                policy: prefs.actingPolicy == .showOnly ? .showOnly : .allowRoutine,
                approvedBundleIDs: Set(prefs.approvedAppBundleIDs),
                extraBlockedApps: config.blockedApps
            )
            if case .deny(let reason) = decision { return AgentToolOutput(text: "Blocked: \(reason)", approvalReason: reason, isDenied: true) }
            guard let url = URL(string: rawURL) else { return AgentToolOutput(text: "Invalid URL.", isDenied: true) }
            if !approved {
                return AgentToolOutput(
                    text: "Paused before opening \(url.absoluteString).",
                    requiresApproval: true,
                    approvalReason: "Confirm opening external link in your browser."
                )
            }
            let ok = urlOpener?(url) ?? NSWorkspace.shared.open(url)
            return AgentToolOutput(text: ok ? "Opened \(url.absoluteString)." : "Could not open URL.")

        case "organize_downloads":
            let rawFolder = (call.arguments["folder"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let folderPath = rawFolder.isEmpty
                ? (config.watchedFolders.first ?? NSHomeDirectory() + "/Downloads")
                : (rawFolder as NSString).expandingTildeInPath
            let folderURL = URL(fileURLWithPath: folderPath, isDirectory: true)
            let apply = (call.arguments["apply"] ?? "false").lowercased() == "true"

            let proposals = fileOrganizer.previewOrganize(folder: folderURL)
            guard !proposals.isEmpty else {
                return AgentToolOutput(text: "No loose files to organize in \(folderURL.lastPathComponent).")
            }
            let previewLines = proposals.prefix(15).map { prop in
                let name = URL(fileURLWithPath: prop.sourcePath).lastPathComponent
                return "• \(name) → \(prop.category)/"
            }.joined(separator: "\n")

            if !apply {
                return AgentToolOutput(text: "Preview (\(proposals.count) file(s)) in \(folderURL.lastPathComponent):\n\(previewLines)")
            }
            if !approved {
                return AgentToolOutput(
                    text: "Paused before moving \(proposals.count) file(s) in \(folderURL.lastPathComponent):\n\(previewLines)",
                    requiresApproval: true,
                    approvalReason: "Moving files modifies your folder (reversible with Undo)."
                )
            }
            do {
                let moved = try fileOrganizer.applyProposals(proposals, approved: true, auditLog: controlEngine.auditLog)
                return AgentToolOutput(text: "Organized \(moved.count) file(s) safely (use Undo to restore).")
            } catch {
                return AgentToolOutput(text: "Blocked: \(error.localizedDescription)", isDenied: true)
            }

        case "run_shortcut":
            let name = (call.arguments["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let input = call.arguments["input"]
            if !approved {
                return AgentToolOutput(
                    text: "Paused before running Apple Shortcut '\(name)'.",
                    requiresApproval: true,
                    approvalReason: "Apple Shortcuts can trigger system automations."
                )
            }
            if let shortcutRunner {
                return shortcutRunner(name, input)
            }
            return shortcutsHand.runShortcut(name: name, input: input, approved: true, secretValues: currentSecrets(), auditLog: controlEngine.auditLog)

        case "run_skill":
            let name = (call.arguments["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let skill = skillStore.match(query: name) else {
                return AgentToolOutput(text: "No skill matched '\(name)'. Available: \(skillStore.allSkills().map(\.name).joined(separator: ", "))")
            }
            let (records, paused) = await SkillRunner.run(skill, tools: self, approved: approved)
            if let paused {
                return AgentToolOutput(text: paused.observation, requiresApproval: true, approvalReason: paused.reason)
            }
            let summary = records.map { "\($0.tool): \($0.observation)" }.joined(separator: "\n")
            return AgentToolOutput(text: scrub("Skill '\(skill.name)' finished:\n\(summary)"))

        case "call_mcp_tool":
            let server = (call.arguments["server"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let tool = (call.arguments["tool"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let argsJSON = call.arguments["arguments_json"] ?? "{}"
            guard !server.isEmpty, !tool.isEmpty else {
                return AgentToolOutput(text: "Error: 'server' and 'tool' are required.")
            }
            if !approved {
                return AgentToolOutput(
                    text: "Paused before calling external MCP tool '\(server)::\(tool)'.",
                    requiresApproval: true,
                    approvalReason: "Calling an external MCP tool sends arguments to that local server."
                )
            }
            let argsObj = (try? JSONSerialization.jsonObject(with: Data(argsJSON.utf8)) as? [String: Any]) ?? [:]
            do {
                if let mcpToolCaller {
                    let result = try await mcpToolCaller(server, tool, argsObj)
                    return AgentToolOutput(text: scrub(result))
                }
                guard let configEntry = mcpClientConfigStore.load().first(where: { $0.isEnabled && $0.name.lowercased() == server.lowercased() }) else {
                    return AgentToolOutput(text: "MCP server '\(server)' is not configured or enabled.")
                }
                let transport = try StdioMCPClientTransport(config: configEntry)
                let client = MCPClientBridge(serverName: configEntry.name, transport: transport)
                let result = try await client.callTool(name: tool, arguments: argsObj, secretValues: currentSecrets())
                return AgentToolOutput(text: scrub(result))
            } catch {
                return AgentToolOutput(text: "MCP call failed: \(error.localizedDescription)")
            }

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
            let findings = SecretLeakGuard.scan(raw, customSecrets: currentSecrets())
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
