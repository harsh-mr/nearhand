import XCTest
@testable import NearhandCore

private final class InMemoryMCPTransport: MCPClientTransport, @unchecked Sendable {
    private let server: NearhandMCPServer

    init(server: NearhandMCPServer) {
        self.server = server
    }

    func send(_ line: String) async throws -> String? {
        await server.handleLine(line)
    }

    func close() {}
}

final class EcosystemTests: XCTestCase {
    func testSkillStoreBuiltInsAndCustomRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nearhand-skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SkillStore(directory: dir)
        XCTAssertEqual(store.allSkills().count, 6)
        XCTAssertEqual(store.match(query: "expense pack")?.id, "builtin-expense-pack")

        let custom = NearhandSkill(
            id: "my-standup",
            name: "Standup Helper",
            summary: "Find recent notes",
            category: "Work",
            triggerPhrase: "standup helper",
            steps: [SkillStep(tool: "search_memory", arguments: ["query": "standup"])]
        )
        try store.save(custom)
        XCTAssertEqual(store.allSkills().count, 7)
        XCTAssertEqual(store.match(query: "standup helper")?.name, "Standup Helper")

        try store.delete(id: "my-standup")
        XCTAssertEqual(store.allSkills().count, 6)
    }

    func testFileOrganizerPreviewApprovalCollisionUndoAndProtection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nearhand-org-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let receipt = dir.appendingPathComponent("Uber_Receipt.pdf")
        let ticket = dir.appendingPathComponent("IndiGo_Ticket.pdf")
        let shot = dir.appendingPathComponent("Screenshot 2026-12-24.png")
        try Data("r".utf8).write(to: receipt)
        try Data("t".utf8).write(to: ticket)
        try Data("s".utf8).write(to: shot)

        let organizer = FileOrganizerHand()
        let audit = ControlAuditLog(fileURL: dir.appendingPathComponent("audit.jsonl"))
        let proposals = organizer.previewOrganize(folder: dir)
        XCTAssertEqual(proposals.count, 3)
        XCTAssertTrue(proposals.contains { $0.category == "Receipts" && URL(fileURLWithPath: $0.sourcePath).resolvingSymlinksInPath().path == receipt.resolvingSymlinksInPath().path })
        XCTAssertTrue(proposals.contains { $0.category == "Travel" && URL(fileURLWithPath: $0.sourcePath).resolvingSymlinksInPath().path == ticket.resolvingSymlinksInPath().path })
        XCTAssertTrue(proposals.contains { $0.category == "Screenshots" && URL(fileURLWithPath: $0.sourcePath).resolvingSymlinksInPath().path == shot.resolvingSymlinksInPath().path })

        // Refuses when unapproved
        XCTAssertThrowsError(try organizer.applyProposals(proposals, approved: false, auditLog: audit))
        XCTAssertTrue(FileManager.default.fileExists(atPath: receipt.path))

        // Create collision target so organizer appends -2 instead of overwriting
        let receiptsDir = dir.appendingPathComponent("Receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: receiptsDir.appendingPathComponent("Uber_Receipt.pdf"))

        let moved = try organizer.applyProposals(proposals, approved: true, auditLog: audit)
        XCTAssertEqual(moved.count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: receiptsDir.appendingPathComponent("Uber_Receipt-2.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Travel/IndiGo_Ticket.pdf").path))

        // Undo restores original locations
        let restored = organizer.undoLastBatch(auditLog: audit)
        XCTAssertEqual(restored, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: receipt.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ticket.path))

        // Protected paths blocked
        XCTAssertTrue(FileOrganizerHand.isProtectedPath("/Users/test/.ssh/id_rsa"))
        XCTAssertTrue(FileOrganizerHand.isProtectedPath("/System/Library/CoreServices"))
        XCTAssertTrue(FileOrganizerHand.isProtectedPath("/Users/test/project/.env"))
        XCTAssertFalse(FileOrganizerHand.isProtectedPath(receipt.path))
    }

    func testProactiveTriggerEngineDetectsAndDeduplicates() {
        let engine = ProactiveTriggerEngine(cooldownSeconds: 300)
        let now = Date()

        let flightHits = engine.evaluateFileAdded(url: URL(fileURLWithPath: "/tmp/IndiGo_Flight_K9P4LM.pdf"), now: now)
        XCTAssertEqual(flightHits.first?.goal, "travel check-in")

        // Duplicate within cooldown suppressed
        XCTAssertTrue(engine.evaluateFileAdded(url: URL(fileURLWithPath: "/tmp/IndiGo_Flight_K9P4LM.pdf"), now: now.addingTimeInterval(30)).isEmpty)
        // Allowed after cooldown
        XCTAssertFalse(engine.evaluateFileAdded(url: URL(fileURLWithPath: "/tmp/IndiGo_Flight_K9P4LM.pdf"), now: now.addingTimeInterval(305)).isEmpty)

        let zoomHits = engine.evaluateAppActivated(bundleID: "us.zoom.xos", appName: "zoom.us", now: now)
        XCTAssertEqual(zoomHits.first?.goal, "start_meeting_notes")
        XCTAssertTrue(engine.evaluateAppActivated(bundleID: "com.1password.1password", appName: "1Password", now: now).isEmpty)
    }

    func testMCPClientBridgeListsToolsAndRedactsSecrets() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nearhand-mcp-client-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteStore(inMemory: true, embedder: HybridLocalEmbedder(useSystemNLEmbedding: false))
        let vault = PersonalVault(fileURL: dir.appendingPathComponent("vault.enc"), keyStore: InMemoryVaultKeyStore())
        try store.upsert(
            MemoryItem(
                id: "note-1",
                kind: .invoice,
                title: "Uber Receipt",
                value: "Paid with key sk-proj-1234567890abcdefghijklmnop",
                source: .downloads,
                tags: ["uber", "receipt"]
            ),
            searchableBody: "uber receipt"
        )
        let server = NearhandMCPServer(store: store, vault: vault)
        let client = MCPClientBridge(serverName: "nearhand-local", transport: InMemoryMCPTransport(server: server))

        let tools = try await client.listTools()
        XCTAssertEqual(tools.count, 9)
        XCTAssertTrue(tools.contains { $0.name == "nearhand_inspect_ui_tree" })

        let out = try await client.callTool(name: "nearhand_search_memory", arguments: ["query": "cab bill"])
        XCTAssertTrue(out.contains("Uber Receipt"))
        XCTAssertFalse(out.contains("sk-proj-1234567890abcdefghijklmnop"))
        XCTAssertTrue(out.contains("[REDACTED_API_KEY]"))
    }

    func testUserPreferencesStorePersistenceAndPromptSummary() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nearhand-prefs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = UserPreferencesStore(fileURL: dir.appendingPathComponent("preferences.json"))
        try store.setActingPolicy(.allowRoutine)
        try store.approveApp(bundleID: "com.apple.Safari")

        let reloaded = UserPreferencesStore(fileURL: dir.appendingPathComponent("preferences.json")).load()
        XCTAssertEqual(reloaded.actingPolicy, .allowRoutine)
        XCTAssertEqual(reloaded.approvedAppBundleIDs, ["com.apple.Safari"])
        XCTAssertTrue(store.promptSummary().contains("allowRoutine"))
    }
}
