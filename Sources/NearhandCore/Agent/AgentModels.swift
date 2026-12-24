import Foundation

public struct AgentToolCall: Codable, Equatable, Sendable {
    public var thought: String
    public var tool: String
    public var arguments: [String: String]

    public init(thought: String = "", tool: String, arguments: [String: String] = [:]) {
        self.thought = thought
        self.tool = tool
        self.arguments = arguments
    }
}

public struct AgentToolOutput: Equatable, Sendable {
    public var text: String
    public var requiresApproval: Bool
    public var approvalReason: String?
    public var isDenied: Bool

    public init(
        text: String,
        requiresApproval: Bool = false,
        approvalReason: String? = nil,
        isDenied: Bool = false
    ) {
        self.text = text
        self.requiresApproval = requiresApproval
        self.approvalReason = approvalReason
        self.isDenied = isDenied
    }
}

public enum AgentStepStatus: String, Codable, Equatable, Sendable {
    case planned
    case awaitingApproval
    case executed
    case denied
    case skipped
    case completed
}

public struct AgentStepRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var stepNumber: Int
    public var thought: String
    public var tool: String
    public var arguments: [String: String]
    public var status: AgentStepStatus
    public var observation: String
    public var reason: String?
    public var timestamp: Date

    public init(
        id: String = UUID().uuidString,
        stepNumber: Int,
        thought: String,
        tool: String,
        arguments: [String: String] = [:],
        status: AgentStepStatus,
        observation: String = "",
        reason: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.stepNumber = stepNumber
        self.thought = thought
        self.tool = tool
        self.arguments = arguments
        self.status = status
        self.observation = observation
        self.reason = reason
        self.timestamp = timestamp
    }
}

public enum AgentRunStatus: Equatable, Sendable {
    case idle
    case running
    case awaitingApproval(step: AgentStepRecord)
    case completed(summary: String)
    case cancelled
    case failed(String)

    public var label: String {
        switch self {
        case .idle: return "Idle"
        case .running: return "Running…"
        case .awaitingApproval(let step): return "Awaiting approval: \(step.tool)"
        case .completed: return "Completed"
        case .cancelled: return "Stopped"
        case .failed(let msg): return "Failed: \(msg)"
        }
    }
}
