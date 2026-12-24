import XCTest
@testable import NearhandCore

final class MCPServerTests: XCTestCase {
    private func makeServer(allowActions: Bool = false) throws -> (NearhandMCPServer, SQLiteStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nearhand-mcp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try SQLiteStore(inMemory: true, embedder: HybridLocalEmbedder(useSystemNLEmbedding: false))
        let vault = PersonalVault(fileURL: dir.appendingPathComponent("vault.enc"), keyStore: InMemoryVaultKeyStore())
        let server = NearhandMCPServer(
            store: store,
            vault: vault,
            meetingStore: MeetingSessionStore(rootDirectory: dir.appendingPathComponent("meetings")),
            controlEngine: AppControlEngine(auditLog: ControlAuditLog(fileURL: dir.appendingPathComponent("audit.jsonl"))),
            config: NearhandConfig.default(),
            allowActions: allowActions
        )
        return (server, store, dir)
    }

    private func decodeJSON(_ line: String?) throws -> [String: Any] {
        let text = try XCTUnwrap(line)
        let obj = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try XCTUnwrap(obj as? [String: Any])
    }

    private func toolText(_ json: [String: Any]) throws -> (String, Bool) {
        let result = try XCTUnwrap(json["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        let isError = (result["isError"] as? Bool) ?? false
        return (text, isError)
    }

    func testInitializePingNotificationAndToolsList() async throws {
        let (server, _, dir) = try makeServer()
        defer { try? FileManager.default.removeItem(at: dir) }

        let initResp = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
        let initResult = try XCTUnwrap(initResp["result"] as? [String: Any])
        XCTAssertEqual(initResult["protocolVersion"] as? String, "2024-11-05")

        let notifResp = await server.handleLine(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(notifResp)

        let pingResp = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#))
        XCTAssertNotNil(pingResp["result"])

        let listResp = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#))
        let listResult = try XCTUnwrap(listResp["result"] as? [String: Any])
        let tools = try XCTUnwrap(listResult["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 9)
    }

    func testSearchMemoryMasksTouchIDAndRedactsSecretsAndVaultValues() async throws {
        let (server, store, dir) = try makeServer()
        defer { try? FileManager.default.removeItem(at: dir) }

        server.vaultSecretsProvider = { ["MY-PRIVATE-VAULT-VALUE"] }

        try store.upsert(
            MemoryItem(
                id: "cab-item",
                kind: .invoice,
                title: "Uber Trip Receipt",
                value: "Receipt MY-PRIVATE-VAULT-VALUE key sk-proj-1234567890abcdefghijklmnop",
                source: .downloads,
                tags: ["uber", "receipt"]
            ),
            searchableBody: "uber trip receipt"
        )
        try store.upsert(
            MemoryItem(
                id: "vault-home",
                kind: .personalFact,
                title: "Home Address",
                value: "SHOULD_NEVER_APPEAR",
                source: .vault,
                tags: ["address"],
                requiresTouchID: true
            ),
            searchableBody: "home address"
        )

        let cabResp = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"nearhand_search_memory","arguments":{"query":"cab bill"}}}"#))
        let (cabText, cabErr) = try toolText(cabResp)
        XCTAssertFalse(cabErr)
        XCTAssertTrue(cabText.contains("Uber Trip Receipt"))
        XCTAssertFalse(cabText.contains("MY-PRIVATE-VAULT-VALUE"))
        XCTAssertFalse(cabText.contains("sk-proj-1234567890abcdefghijklmnop"))
        XCTAssertTrue(cabText.contains("[REDACTED_VAULT_SECRET]"))
        XCTAssertTrue(cabText.contains("[REDACTED_API_KEY]"))

        let addrResp = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"nearhand_search_memory","arguments":{"query":"home address"}}}"#))
        let (addrText, _) = try toolText(addrResp)
        XCTAssertTrue(addrText.contains(PersonalVault.lockedPlaceholder))
        XCTAssertFalse(addrText.contains("SHOULD_NEVER_APPEAR"))
    }

    func testReadScreenBlocksPasswordManagersAndSecureFields() async throws {
        let (server, _, dir) = try makeServer()
        defer { try? FileManager.default.removeItem(at: dir) }

        server.screenReader = {
            ScreenContextSnapshot(appName: "1Password", bundleID: "com.1password.1password", windowTitle: "All Vaults")
        }
        let blocked = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"nearhand_read_screen","arguments":{}}}"#))
        let (blockedText, blockedErr) = try toolText(blocked)
        XCTAssertTrue(blockedErr)
        XCTAssertEqual(blockedText, "[BLOCKED_PROTECTED_CONTEXT]")

        server.screenReader = {
            ScreenContextSnapshot(appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Login", isSecureField: true)
        }
        let secure = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"nearhand_read_screen","arguments":{}}}"#))
        let (secureText, secureErr) = try toolText(secure)
        XCTAssertTrue(secureErr)
        XCTAssertEqual(secureText, "[BLOCKED_PROTECTED_CONTEXT]")
    }

    func testAppActionDryRunConfirmRefusalDestructiveDenyAndAllowActions() async throws {
        let (dryServer, _, dir1) = try makeServer(allowActions: false)
        defer { try? FileManager.default.removeItem(at: dir1) }
        dryServer.screenReader = {
            ScreenContextSnapshot(appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Docs")
        }

        let dryResp = try decodeJSON(await dryServer.handleLine(#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"nearhand_app_action","arguments":{"command":"tile left"}}}"#))
        let (dryText, dryErr) = try toolText(dryResp)
        XCTAssertFalse(dryErr)
        XCTAssertTrue(dryText.contains("DRY-RUN"))

        let denyResp = try decodeJSON(await dryServer.handleLine(#"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"nearhand_app_action","arguments":{"command":"sudo rm -rf /"}}}"#))
        let (denyText, denyErr) = try toolText(denyResp)
        XCTAssertTrue(denyErr)
        XCTAssertTrue(denyText.contains("DENIED"))

        let confirmResp = try decodeJSON(await dryServer.handleLine(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"nearhand_app_action","arguments":{"command":"close tab"}}}"#))
        let (confirmText, confirmErr) = try toolText(confirmResp)
        XCTAssertTrue(confirmErr)
        XCTAssertTrue(confirmText.contains("REFUSED"))

        let (liveServer, _, dir2) = try makeServer(allowActions: true)
        defer { try? FileManager.default.removeItem(at: dir2) }
        liveServer.screenReader = {
            ScreenContextSnapshot(appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Docs")
        }
        var executed = false
        liveServer.controlExecutor = { plan, _ in
            executed = true
            return "Executed \(plan.action.summary)"
        }
        let liveResp = try decodeJSON(await liveServer.handleLine(#"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"nearhand_app_action","arguments":{"command":"tile left"}}}"#))
        let (liveText, liveErr) = try toolText(liveResp)
        XCTAssertFalse(liveErr)
        XCTAssertTrue(executed)
        XCTAssertTrue(liveText.contains("Executed"))
    }

    func testUITreePointingAndSkillsTools() async throws {
        let (server, _, dir) = try makeServer()
        defer { try? FileManager.default.removeItem(at: dir) }

        server.uiTreeReader = {
            ScreenUIState(
                appName: "Safari",
                bundleID: "com.apple.Safari",
                windowTitle: "Check-In",
                elements: [UIElementNode(id: "e1", role: "AXButton", label: "Continue", frame: CGRect(x: 100, y: 100, width: 80, height: 30))]
            )
        }
        let uiResp = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"nearhand_inspect_ui_tree","arguments":{}}}"#))
        let (uiText, uiErr) = try toolText(uiResp)
        XCTAssertFalse(uiErr)
        XCTAssertTrue(uiText.contains("Continue"))

        server.uiTreeReader = {
            ScreenUIState(appName: "1Password", bundleID: "com.1password.1password", windowTitle: "Vault")
        }
        let blockedUI = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"nearhand_inspect_ui_tree","arguments":{}}}"#))
        let (blockedText, blockedErr) = try toolText(blockedUI)
        XCTAssertTrue(blockedErr)
        XCTAssertEqual(blockedText, "[BLOCKED_PROTECTED_CONTEXT]")

        server.underMouseReader = {
            UIElementNode(id: "cursor", role: "AXButton", label: "Export PDF", help: "Saves document as PDF", frame: CGRect(x: 40, y: 60, width: 100, height: 28))
        }
        let ptrResp = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"nearhand_describe_under_mouse","arguments":{}}}"#))
        let (ptrText, ptrErr) = try toolText(ptrResp)
        XCTAssertFalse(ptrErr)
        XCTAssertTrue(ptrText.contains("Export PDF"))

        let skillsResp = try decodeJSON(await server.handleLine(#"{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"nearhand_list_skills","arguments":{}}}"#))
        let (skillsText, skillsErr) = try toolText(skillsResp)
        XCTAssertFalse(skillsErr)
        XCTAssertTrue(skillsText.contains("Expense Pack"))
    }
}
