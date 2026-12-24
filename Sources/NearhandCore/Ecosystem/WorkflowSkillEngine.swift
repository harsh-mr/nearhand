import Foundation

public struct SkillStep: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var tool: String
    public var arguments: [String: String]
    public var note: String

    public init(id: String = UUID().uuidString, tool: String, arguments: [String: String] = [:], note: String = "") {
        self.id = id
        self.tool = tool
        self.arguments = arguments
        self.note = note
    }
}

public struct NearhandSkill: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var category: String
    public var triggerPhrase: String
    public var steps: [SkillStep]
    public var isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        summary: String,
        category: String = "Everyday",
        triggerPhrase: String,
        steps: [SkillStep],
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.category = category
        self.triggerPhrase = triggerPhrase
        self.steps = steps
        self.isBuiltIn = isBuiltIn
    }
}

/// Manages 6 built-in everyday skills plus custom user JSON workflows in `~/.config/nearhand/skills/`.
public final class SkillStore: @unchecked Sendable {
    private let skillsDirectory: URL

    public static var defaultDirectory: URL {
        NearhandConfig.configDirectory.appendingPathComponent("skills", isDirectory: true)
    }

    public init(directory: URL = SkillStore.defaultDirectory) {
        self.skillsDirectory = directory
    }

    public static let builtInSkills: [NearhandSkill] = [
        NearhandSkill(
            id: "builtin-expense-pack",
            name: "Expense Pack",
            summary: "Find recent cab, hotel, and SaaS receipts ready for reimbursement.",
            category: "Money",
            triggerPhrase: "expense pack",
            steps: [
                SkillStep(id: "s1", tool: "search_memory", arguments: ["query": "invoice receipt bill"], note: "Gather receipts & invoices"),
                SkillStep(id: "s2", tool: "organize_downloads", arguments: ["apply": "false"], note: "Preview filing loose receipts into folders"),
            ],
            isBuiltIn: true
        ),
        NearhandSkill(
            id: "builtin-travel-checkin",
            name: "Travel Check-In",
            summary: "Pull flight PNRs, boarding passes, and hotel bookings from local memory.",
            category: "Travel",
            triggerPhrase: "travel check-in",
            steps: [
                SkillStep(id: "s1", tool: "search_memory", arguments: ["query": "flight pnr booking ticket"], note: "Find flight PNR & ticket"),
                SkillStep(id: "s2", tool: "read_screen", arguments: [:], note: "Check if a check-in page is open"),
            ],
            isBuiltIn: true
        ),
        NearhandSkill(
            id: "builtin-morning-focus",
            name: "Morning Focus",
            summary: "Review today's meetings, open notes, and active window layout.",
            category: "Daily",
            triggerPhrase: "morning focus",
            steps: [
                SkillStep(id: "s1", tool: "search_memory", arguments: ["query": "meeting action tasks decisions"], note: "Pull recent meeting follow-ups"),
                SkillStep(id: "s2", tool: "inspect_ui_tree", arguments: [:], note: "See what's currently open"),
            ],
            isBuiltIn: true
        ),
        NearhandSkill(
            id: "builtin-privacy-checkup",
            name: "Privacy Checkup",
            summary: "Check the active window for leaked secrets or risky context.",
            category: "Safety",
            triggerPhrase: "privacy checkup",
            steps: [
                SkillStep(id: "s1", tool: "read_screen", arguments: [:], note: "Read non-sensitive active context"),
                SkillStep(id: "s2", tool: "inspect_form", arguments: [:], note: "Check form fields (never submits)"),
            ],
            isBuiltIn: true
        ),
        NearhandSkill(
            id: "builtin-organize-downloads",
            name: "Organize Downloads Preview",
            summary: "Safely preview sorting loose Downloads into Receipts, Travel, Screenshots, Documents, and Archives.",
            category: "Files",
            triggerPhrase: "organize downloads",
            steps: [
                SkillStep(id: "s1", tool: "organize_downloads", arguments: ["apply": "false"], note: "Preview proposed moves safely"),
            ],
            isBuiltIn: true
        ),
        NearhandSkill(
            id: "builtin-pointing-explain",
            name: "What Am I Pointing At?",
            summary: "Inspect the exact button, icon, or control under your mouse cursor.",
            category: "Computer Use",
            triggerPhrase: "what am i pointing at",
            steps: [
                SkillStep(id: "s1", tool: "describe_under_mouse", arguments: [:], note: "Hit-test the control under your cursor"),
            ],
            isBuiltIn: true
        ),
    ]

    public func allSkills() -> [NearhandSkill] {
        Self.builtInSkills + loadCustomSkills()
    }

    public func loadCustomSkills() -> [NearhandSkill] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: skillsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> NearhandSkill? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(NearhandSkill.self, from: data)
            }
            .sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    public func save(_ skill: NearhandSkill) throws {
        try NearhandFileIO.ensureDirectory(skillsDirectory)
        var copy = skill
        copy.isBuiltIn = false
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(copy)
        let safeName = copy.id.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "-", options: .regularExpression)
        try NearhandFileIO.writeAtomically(data, to: skillsDirectory.appendingPathComponent("\(safeName).json"), mode: 0o600)
    }

    public func delete(id: String) throws {
        let safeName = id.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "-", options: .regularExpression)
        let file = skillsDirectory.appendingPathComponent("\(safeName).json")
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    public func match(query: String) -> NearhandSkill? {
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        return allSkills().first { skill in
            lower == skill.name.lowercased()
                || lower == skill.triggerPhrase.lowercased()
                || lower.contains(skill.triggerPhrase.lowercased())
        }
    }
}

/// Runs a multi-step NearhandSkill sequentially through `AgentToolRegistry`, respecting all approvals.
public enum SkillRunner {
    public static func run(
        _ skill: NearhandSkill,
        tools: AgentToolRegistry,
        approved: Bool = false
    ) async -> (records: [AgentStepRecord], pausedStep: AgentStepRecord?) {
        var records: [AgentStepRecord] = []
        for (idx, step) in skill.steps.enumerated() {
            let call = AgentToolCall(thought: step.note.isEmpty ? skill.name : step.note, tool: step.tool, arguments: step.arguments)
            let out = await tools.execute(call, approved: approved)
            if out.requiresApproval {
                let rec = AgentStepRecord(
                    stepNumber: idx + 1,
                    thought: call.thought,
                    tool: step.tool,
                    arguments: step.arguments,
                    status: .awaitingApproval,
                    observation: out.text,
                    reason: out.approvalReason
                )
                records.append(rec)
                return (records, rec)
            }
            records.append(AgentStepRecord(
                stepNumber: idx + 1,
                thought: call.thought,
                tool: step.tool,
                arguments: step.arguments,
                status: out.isDenied ? .denied : .executed,
                observation: out.text,
                reason: out.approvalReason
            ))
            if out.isDenied { break }
        }
        return (records, nil)
    }
}
