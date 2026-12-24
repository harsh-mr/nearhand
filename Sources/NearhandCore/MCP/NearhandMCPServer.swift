import AppKit
import Foundation

/// Zero-leak local Model Context Protocol (MCP) server speaking JSON-RPC 2.0 over stdio.
/// Lets Claude Code, Cursor, or local agents query Nearhand safely — every response is scrubbed
/// by SecretLeakGuard, Touch ID Vault values stay hidden, and actions default to dry-run.
public final class NearhandMCPServer: @unchecked Sendable {
    public let store: SQLiteStore
    public let vault: PersonalVault
    public let meetingStore: MeetingSessionStore
    public let controlEngine: AppControlEngine
    public let uiWalker: UITreeWalker
    public let skillStore: SkillStore
    public let config: NearhandConfig
    public let allowActions: Bool

    // Optional hooks for headless unit tests.
    public var screenReader: (() -> ScreenContextSnapshot)?
    public var uiTreeReader: (() -> ScreenUIState)?
    public var underMouseReader: (() -> UIElementNode?)?
    public var menuLister: (() -> [ClosedMenuCommand])?
    public var vaultSecretsProvider: (() -> [String])?
    public var controlExecutor: ((ControlPlan, Bool) -> String)?

    public init(
        store: SQLiteStore,
        vault: PersonalVault,
        meetingStore: MeetingSessionStore = MeetingSessionStore(),
        controlEngine: AppControlEngine = AppControlEngine(),
        uiWalker: UITreeWalker = UITreeWalker(),
        skillStore: SkillStore = SkillStore(),
        config: NearhandConfig = NearhandConfig.load(),
        allowActions: Bool = false
    ) {
        self.store = store
        self.vault = vault
        self.meetingStore = meetingStore
        self.controlEngine = controlEngine
        self.uiWalker = uiWalker
        self.skillStore = skillStore
        self.config = config
        self.allowActions = allowActions
    }

    public func runStdioLoop() async {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if let response = await handleLine(trimmed) {
                if let data = (response + "\n").data(using: .utf8) {
                    FileHandle.standardOutput.write(data)
                }
            }
        }
    }

    public func handleLine(_ line: String) async -> String? {
        guard let data = line.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = request["method"] as? String
        else {
            return encodeError(id: NSNull(), code: -32700, message: "Invalid JSON-RPC request.")
        }

        let id = request["id"]
        let params = (request["params"] as? [String: Any]) ?? [:]

        switch method {
        case "notifications/initialized":
            return nil

        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": "2024-11-05",
                "capabilities": ["tools": [:] as [String: Any]],
                "serverInfo": [
                    "name": "nearhand-mcp",
                    "version": "0.4.0",
                ],
            ]
            return encodeResult(id: id ?? NSNull(), result: result)

        case "ping":
            return encodeResult(id: id ?? NSNull(), result: [:] as [String: Any])

        case "tools/list":
            return encodeResult(id: id ?? NSNull(), result: ["tools": toolSchemas()])

        case "tools/call":
            guard let name = params["name"] as? String else {
                return encodeError(id: id ?? NSNull(), code: -32602, message: "Missing tool name.")
            }
            let args = (params["arguments"] as? [String: Any]) ?? [:]
            let (text, isError) = callTool(name: name, arguments: args)
            let payload: [String: Any] = [
                "content": [["type": "text", "text": scrub(text)]],
                "isError": isError,
            ]
            return encodeResult(id: id ?? NSNull(), result: payload)

        default:
            guard let id else { return nil }
            return encodeError(id: id, code: -32601, message: "Method '\(method)' not found.")
        }
    }

    private func toolSchemas() -> [[String: Any]] {
        [
            [
                "name": "nearhand_search_memory",
                "description": "Hybrid keyword + semantic search across Nearhand's local Mac index (Touch ID Vault values stay hidden and secrets are redacted).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Search query"],
                        "limit": ["type": "integer", "description": "Max items (1-20)"],
                    ],
                    "required": ["query"],
                ],
            ],
            [
                "name": "nearhand_read_screen",
                "description": "Reads minimal active app and window context via Accessibility. Hard-blocks password managers and password fields.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:] as [String: Any],
                ],
            ],
            [
                "name": "nearhand_inspect_ui_tree",
                "description": "Reads all visible clickable UI elements and coordinates in the frontmost window (wakes Chromium/Electron pages). Blocks password managers.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:] as [String: Any],
                ],
            ],
            [
                "name": "nearhand_describe_under_mouse",
                "description": "Identifies the exact button, icon, or control under the mouse cursor without taking a screenshot.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:] as [String: Any],
                ],
            ],
            [
                "name": "nearhand_list_skills",
                "description": "Lists Nearhand's built-in and custom local workflow skills.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:] as [String: Any],
                ],
            ],
            [
                "name": "nearhand_list_meetings",
                "description": "Lists recent local offline meeting briefs (secrets redacted).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "description": "Max meetings (1-20)"],
                    ],
                ],
            ],
            [
                "name": "nearhand_scan_secrets",
                "description": "Scans text for leaked API keys, cards, PAN/SSN, JWTs, or Vault secrets and returns redacted output.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "text": ["type": "string", "description": "Text to inspect"],
                    ],
                    "required": ["text"],
                ],
            ],
            [
                "name": "nearhand_list_menus",
                "description": "Lists enabled closed menu-bar items for the frontmost macOS app.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:] as [String: Any],
                ],
            ],
            [
                "name": "nearhand_app_action",
                "description": "Evaluates a macOS app/window command through ControlSafetyGate. Dry-run by default unless started with --allow-actions; denies destructive and unconfirmed sensitive commands.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "command": ["type": "string", "description": "Command such as 'tile left' or 'open Safari'"],
                    ],
                    "required": ["command"],
                ],
            ],
        ]
    }

    private func callTool(name: String, arguments: [String: Any]) -> (String, Bool) {
        switch name {
        case "nearhand_search_memory":
            let query = (arguments["query"] as? String) ?? ""
            let limit = min(20, max(1, (arguments["limit"] as? Int) ?? 8))
            let items = (try? store.hybridSearch(query: query, limit: limit)) ?? []
            if items.isEmpty {
                return ("No matching local memory items.", false)
            }
            let lines = items.map { item -> String in
                let safeVal = item.requiresTouchID ? PersonalVault.lockedPlaceholder : String(item.value.prefix(200))
                let path = item.filePath.map { " (\($0))" } ?? ""
                return "- \(item.title) [\(item.kind.rawValue)]: \(safeVal)\(path)"
            }
            return (lines.joined(separator: "\n"), false)

        case "nearhand_read_screen":
            let snapshot = screenReader?() ?? ScreenContextReader().capture(extraBlockedApps: config.blockedApps)
            if snapshot.isBlockedApp
                || PrivacyPolicy.isBlockedApp(snapshot.bundleID, extraBlocked: config.blockedApps)
                || snapshot.isSecureField
            {
                return ("[BLOCKED_PROTECTED_CONTEXT]", true)
            }
            var lines = [
                "App: \(snapshot.appName) (\(snapshot.bundleID))",
                "Window: \(snapshot.windowTitle)",
            ]
            if let url = snapshot.urlString, !url.isEmpty {
                lines.append("URL: \(url)")
            }
            if !snapshot.focusedLabel.isEmpty {
                lines.append("Focused: \(snapshot.focusedLabel)")
            }
            if !snapshot.surroundingTexts.isEmpty {
                lines.append("Nearby: " + snapshot.surroundingTexts.prefix(8).joined(separator: " | "))
            }
            return (lines.joined(separator: "\n"), false)

        case "nearhand_inspect_ui_tree":
            let state = uiTreeReader?() ?? uiWalker.captureFrontmost(extraBlockedApps: config.blockedApps)
            if state.isBlockedApp
                || PrivacyPolicy.isBlockedApp(state.bundleID, extraBlocked: config.blockedApps)
                || state.isSecureFocused
            {
                return ("[BLOCKED_PROTECTED_CONTEXT]", true)
            }
            return (state.compactDescription(maxElements: 50), false)

        case "nearhand_describe_under_mouse":
            let node = underMouseReader?() ?? uiWalker.elementUnderMouse(extraBlockedApps: config.blockedApps)
            guard let node else {
                return ("No readable control under cursor (or app is blocked).", true)
            }
            if node.isSecure {
                return ("[BLOCKED_PROTECTED_CONTEXT]", true)
            }
            let helpNote = node.help.isEmpty ? "" : " — \(node.help)"
            return ("\(node.shortRole) \"\(node.label)\"\(helpNote) @(\(Int(node.center.x)),\(Int(node.center.y)))", false)

        case "nearhand_list_skills":
            let lines = skillStore.allSkills().map { s in
                "- \(s.name) [\(s.category)]: \(s.summary) (trigger: \"\(s.triggerPhrase)\")"
            }
            return (lines.joined(separator: "\n"), false)

        case "nearhand_list_meetings":
            let limit = min(20, max(1, (arguments["limit"] as? Int) ?? 5))
            let sessions = Array(meetingStore.loadAll().prefix(limit))
            if sessions.isEmpty {
                return ("No saved meeting notes yet.", false)
            }
            let lines = sessions.map { s in
                let summary = s.brief?.summary ?? String(s.fullTranscript.prefix(160))
                return "- \(s.title): \(summary)"
            }
            return (lines.joined(separator: "\n"), false)

        case "nearhand_scan_secrets":
            let raw = (arguments["text"] as? String) ?? ""
            let custom = vaultSecretsProvider?() ?? vault.sensitiveValuesForLeakGuard()
            let findings = SecretLeakGuard.scan(raw, customSecrets: custom)
            if findings.isEmpty {
                return ("Clean: no secrets detected.", false)
            }
            let labels = findings.map { "\($0.label) (\($0.maskedPreview))" }.joined(separator: ", ")
            let redacted = SecretLeakGuard.redact(raw, findings: findings)
            return ("Blocked \(findings.count) secret(s): \(labels)\nRedacted: \(redacted)", false)

        case "nearhand_list_menus":
            let cmds: [ClosedMenuCommand]
            if let menuLister {
                cmds = menuLister()
            } else {
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
                cmds = ClosedMenuScanner().listCommands(pid: pid)
            }
            let names = cmds.filter(\.isEnabled).prefix(30).map(\.displayName)
            return (names.isEmpty ? "No menu items available." : names.joined(separator: "\n"), false)

        case "nearhand_app_action":
            let command = (arguments["command"] as? String) ?? ""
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
                return ("DENIED: \(reason)", true)
            case .confirm(let reason):
                return ("REFUSED (requires human confirmation inside Nearhand app): \(reason)", true)
            case .allow:
                if !allowActions {
                    return ("DRY-RUN (pass --allow-actions to execute): \(plan.action.summary)", false)
                }
                let outcome = controlExecutor?(plan, false) ?? controlEngine.execute(plan, userConfirmed: false)
                return (outcome, false)
            }

        default:
            return ("Unknown tool '\(name)'.", true)
        }
    }

    public func scrub(_ text: String) -> String {
        let custom = vaultSecretsProvider?() ?? vault.sensitiveValuesForLeakGuard()
        let findings = SecretLeakGuard.scan(text, customSecrets: custom)
        return SecretLeakGuard.redact(text, findings: findings)
    }

    private func encodeResult(id: Any, result: [String: Any]) -> String {
        let obj: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
        return encodeJSON(obj)
    }

    private func encodeError(id: Any, code: Int, message: String) -> String {
        let obj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": code, "message": message],
        ]
        return encodeJSON(obj)
    }

    private func encodeJSON(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8)
        else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Encoding error"}}"#
        }
        return str
    }
}
