import XCTest
@testable import NearhandCore

private final class ScriptedLocalBrain: LocalBrainProvider, @unchecked Sendable {
    let name = "Scripted Test Brain"
    let isLLMBacked = true
    private var responses: [String]
    private var cursor = 0
    private let shouldThrow: Bool

    init(responses: [String], shouldThrow: Bool = false) {
        self.responses = responses
        self.shouldThrow = shouldThrow
    }

    func complete(system: String, prompt: String, maxTokens: Int) async throws -> String {
        if shouldThrow {
            throw LocalBrainError.unavailable("offline")
        }
        guard cursor < responses.count else {
            return #"{"thought":"done","tool":"done","args":{"summary":"All set."}}"#
        }
        let next = responses[cursor]
        cursor += 1
        return next
    }

    func rerank(context: ScreenContextSnapshot, candidates: [MemoryItem]) async -> [String] {
        candidates.map(\.id)
    }
}

final class AgentOrchestratorTests: XCTestCase {
    private func makeFixture(brain: LocalBrainProvider, maxSteps: Int = 8) throws -> (AgentOrchestrator, AgentToolRegistry, SQLiteStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nearhand-agent-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try SQLiteStore(inMemory: true, embedder: HybridLocalEmbedder(useSystemNLEmbedding: false))
        let vault = PersonalVault(fileURL: dir.appendingPathComponent("vault.enc"), keyStore: InMemoryVaultKeyStore())
        let audit = ControlAuditLog(fileURL: dir.appendingPathComponent("audit.jsonl"))
        let control = AppControlEngine(auditLog: audit)
        let tools = AgentToolRegistry(
            store: store,
            vault: vault,
            controlEngine: control,
            meetingStore: MeetingSessionStore(rootDirectory: dir.appendingPathComponent("meetings")),
            config: NearhandConfig.default()
        )
        let orchestrator = AgentOrchestrator(brain: brain, tools: tools, maxSteps: maxSteps)
        return (orchestrator, tools, store, dir)
    }

    func testToolCallParserHandlesRawFencedAndProseJSON() {
        let raw = #"{"thought":"Look up receipt","tool":"search_memory","args":{"query":"uber"}}"#
        let p1 = AgentToolCallParser.parse(from: raw)
        XCTAssertEqual(p1?.tool, "search_memory")
        XCTAssertEqual(p1?.arguments["query"], "uber")

        let fenced = """
        ```json
        {"thought": "Check screen", "tool": "read_screen", "arguments": {}}
        ```
        """
        let p2 = AgentToolCallParser.parse(from: fenced)
        XCTAssertEqual(p2?.tool, "read_screen")

        let prose = #"Sure! Next action: {"thought":"Finish","tool":"done","args":{"summary":"Found it"}} hope that helps."#
        let p3 = AgentToolCallParser.parse(from: prose)
        XCTAssertEqual(p3?.tool, "done")
        XCTAssertEqual(p3?.arguments["summary"], "Found it")
    }

    func testMultiStepLoopRedactsSecretsInObservation() async throws {
        let brain = ScriptedLocalBrain(responses: [
            #"{"thought":"Search","tool":"search_memory","args":{"query":"openai"}}"#,
            #"{"thought":"Done","tool":"done","args":{"summary":"Key is sk-proj-1234567890abcdefghijklmnop"}}"#,
        ])
        let (orchestrator, _, store, dir) = try makeFixture(brain: brain)
        defer { try? FileManager.default.removeItem(at: dir) }

        try store.upsert(
            MemoryItem(
                id: "secret-note",
                kind: .snippet,
                title: "OpenAI snippet",
                value: "token sk-proj-1234567890abcdefghijklmnop",
                source: .manual,
                tags: ["openai"]
            ),
            searchableBody: "openai token"
        )

        let status = await orchestrator.run(goal: "Find openai snippet")
        guard case .completed(let summary) = status else {
            return XCTFail("Expected completed status, got \(status)")
        }
        XCTAssertFalse(summary.contains("sk-proj-1234567890abcdefghijklmnop"))
        XCTAssertTrue(summary.contains("[REDACTED_API_KEY]"))
        XCTAssertEqual(orchestrator.steps.count, 2)
        XCTAssertFalse(orchestrator.steps[0].observation.contains("sk-proj-1234567890abcdefghijklmnop"))
    }

    func testCreateReminderPausesForApprovalThenApprovesAndDenies() async throws {
        let brain1 = ScriptedLocalBrain(responses: [
            #"{"thought":"Remind user","tool":"create_reminder","args":{"title":"Send invoice","when":"tomorrow"}}"#,
            #"{"thought":"Finish","tool":"done","args":{"summary":"Reminder saved."}}"#,
        ])
        let (orch1, tools1, _, dir1) = try makeFixture(brain: brain1)
        defer { try? FileManager.default.removeItem(at: dir1) }

        var savedTitle: String?
        tools1.reminderWriter = { title, _ in savedTitle = title }

        let paused = await orch1.run(goal: "Remind me to send invoice tomorrow")
        guard case .awaitingApproval(let step) = paused else {
            return XCTFail("Expected awaitingApproval, got \(paused)")
        }
        XCTAssertEqual(step.tool, "create_reminder")
        XCTAssertNil(savedTitle)

        let afterApprove = await orch1.approvePendingStep()
        guard case .completed = afterApprove else {
            return XCTFail("Expected completed after approve, got \(afterApprove)")
        }
        XCTAssertEqual(savedTitle, "Send invoice")

        // Verify Deny skips without calling writer
        let brain2 = ScriptedLocalBrain(responses: [
            #"{"thought":"Remind","tool":"create_reminder","args":{"title":"Delete prod"}}"#,
            #"{"thought":"Stop","tool":"done","args":{"summary":"Skipped."}}"#,
        ])
        let (orch2, tools2, _, dir2) = try makeFixture(brain: brain2)
        defer { try? FileManager.default.removeItem(at: dir2) }
        var called = false
        tools2.reminderWriter = { _, _ in called = true }

        _ = await orch2.run(goal: "Remind me")
        let afterDeny = await orch2.denyPendingStep()
        guard case .completed = afterDeny else {
            return XCTFail("Expected completed after deny, got \(afterDeny)")
        }
        XCTAssertFalse(called)
        XCTAssertEqual(orch2.steps.first?.status, .skipped)
    }

    func testSafetyGateDeniesBlockedAppAndDestructiveCommand() async throws {
        let (orch, tools, _, dir) = try makeFixture(brain: DeterministicBrain())
        defer { try? FileManager.default.removeItem(at: dir) }

        tools.screenReader = {
            ScreenContextSnapshot(appName: "1Password", bundleID: "com.1password.1password", windowTitle: "Vault")
        }

        let readStatus = await orch.run(goal: "read screen")
        XCTAssertEqual(orch.steps.first?.status, .denied)
        XCTAssertTrue(orch.steps.first?.observation.contains("[BLOCKED_PROTECTED_CONTEXT]") ?? false)
        if case .completed = readStatus {} else { XCTFail("Expected safe completed stop") }

        let destroyStatus = await orch.run(goal: "sudo rm -rf /")
        XCTAssertEqual(orch.steps.first?.status, .denied)
        if case .completed(let summary) = destroyStatus {
            XCTAssertTrue(summary.contains("Blocked"))
        } else {
            XCTFail("Expected completed safe denial")
        }
    }

    func testMaxStepsCapAndEmergencyStopAudit() async throws {
        let loopingBrain = ScriptedLocalBrain(responses: Array(repeating: #"{"thought":"loop","tool":"search_memory","args":{"query":"none"}}"#, count: 6))
        let (orch, tools, _, dir) = try makeFixture(brain: loopingBrain, maxSteps: 2)
        defer { try? FileManager.default.removeItem(at: dir) }

        let capped = await orch.run(goal: "keep looking")
        guard case .completed(let summary) = capped else {
            return XCTFail("Expected completed cap message")
        }
        XCTAssertTrue(summary.contains("max step limit"))
        XCTAssertEqual(orch.steps.count, 2)

        orch.cancel()
        XCTAssertEqual(orch.status, .cancelled)
        let recent = tools.controlEngine.auditLog.recent(limit: 5)
        XCTAssertTrue(recent.contains { $0.actionSummary == "Emergency Stop" && $0.outcome == "cancelled" })
    }

    func testMeetingBriefWithBrainAndFallback() async {
        let transcript = "Priya: We decided to ship Friday.\nHarsh: I will upload the build by Thursday."
        let llm = ScriptedLocalBrain(responses: [
            """
            SUMMARY: Team aligned to ship Friday.
            DECISIONS:
            - Ship release on Friday
            ACTIONS:
            - Harsh | Upload release build | Thursday
            """,
        ])
        let brief = await MeetingBriefEngine.generateWithBrain(from: transcript, brain: llm)
        XCTAssertEqual(brief.summary, "Team aligned to ship Friday.")
        XCTAssertEqual(brief.decisions, ["Ship release on Friday"])
        XCTAssertEqual(brief.actionItems.first?.owner, "Harsh")

        let failing = ScriptedLocalBrain(responses: [], shouldThrow: true)
        let fallback = await MeetingBriefEngine.generateWithBrain(from: transcript, brain: failing)
        XCTAssertFalse(fallback.isEmpty)
        XCTAssertEqual(fallback.decisions.count, 1)
    }

    func testComputerUseClickSafetyPointingAndOrganizePreview() async throws {
        let brain = DeterministicBrain()
        let (orch, tools, _, dir) = try makeFixture(brain: brain)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sendBtn = UIElementNode(id: "e1", role: "AXButton", label: "Send", frame: CGRect(x: 50, y: 50, width: 60, height: 28))
        let nextBtn = UIElementNode(id: "e2", role: "AXButton", label: "Next", frame: CGRect(x: 150, y: 50, width: 60, height: 28))
        tools.uiTreeReader = {
            ScreenUIState(appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Checkout", elements: [sendBtn, nextBtn])
        }
        try tools.preferencesStore.setActingPolicy(.allowRoutine)

        // Sensitive button pauses even under allowRoutine
        let pausedSend = await orch.run(goal: "Click Send")
        guard case .awaitingApproval(let step) = pausedSend else {
            return XCTFail("Expected awaitingApproval for Click Send, got \(pausedSend)")
        }
        XCTAssertEqual(step.tool, "click_ui")

        // Pointing describe works deterministically
        tools.underMouseReader = {
            UIElementNode(id: "cursor", role: "AXButton", label: "Upload Receipt", frame: CGRect(x: 10, y: 20, width: 100, height: 30))
        }
        let descStatus = await orch.run(goal: "What am I pointing at?")
        guard case .completed(let desc) = descStatus else {
            return XCTFail("Expected completed describe, got \(descStatus)")
        }
        XCTAssertTrue(desc.contains("Upload Receipt"))

        // type_ui pauses when secret is detected
        let secretType = await orch.run(goal: "type sk-proj-1234567890abcdefghijklmnop")
        guard case .awaitingApproval(let typeStep) = secretType else {
            return XCTFail("Expected awaitingApproval for secret type_ui, got \(secretType)")
        }
        XCTAssertEqual(typeStep.tool, "type_ui")

        // organize_downloads preview works safely without moving files
        let sampleReceipt = dir.appendingPathComponent("Uber_Invoice.pdf")
        try Data("x".utf8).write(to: sampleReceipt)
        let previewOut = await tools.execute(AgentToolCall(tool: "organize_downloads", arguments: ["folder": dir.path, "apply": "false"]))
        XCTAssertTrue(previewOut.text.contains("Receipts/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sampleReceipt.path))
    }
}
