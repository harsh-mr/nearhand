import Foundation

public enum AgentToolCallParser {
    /// Parses a JSON tool call from raw LLM output, handling markdown code fences and surrounding prose.
    public static func parse(from raw: String) -> AgentToolCall? {
        guard let jsonString = extractJSONObject(from: raw),
              let data = jsonString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tool = (object["tool"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tool.isEmpty
        else {
            return nil
        }
        let thought = (object["thought"] as? String) ?? ""
        let rawArgs = (object["args"] as? [String: Any]) ?? (object["arguments"] as? [String: Any]) ?? [:]
        var stringArgs: [String: String] = [:]
        for (key, value) in rawArgs {
            if let s = value as? String {
                stringArgs[key] = s
            } else if let n = value as? NSNumber {
                stringArgs[key] = n.stringValue
            }
        }
        return AgentToolCall(thought: thought, tool: tool, arguments: stringArgs)
    }

    private static func extractJSONObject(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
            return trimmed
        }
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end
        else {
            return nil
        }
        return String(trimmed[start...end])
    }
}

/// Instant rule-based fallback planner used whenever no local LLM (Apple FoundationModels / Ollama / MLX) is active.
public enum DeterministicAgentPlanner {
    public static func nextCall(goal: String, steps: [AgentStepRecord]) -> AgentToolCall {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        // Step 2: finish immediately with the first observation.
        if let last = steps.last {
            if last.status == .denied {
                return AgentToolCall(
                    thought: "Safety Gate blocked the requested step.",
                    tool: "done",
                    arguments: ["summary": "Stopped safely: \(last.observation)"]
                )
            }
            if last.status == .skipped {
                return AgentToolCall(
                    thought: "User declined approval.",
                    tool: "done",
                    arguments: ["summary": "Cancelled step '\(last.tool)' at your request."]
                )
            }
            return AgentToolCall(
                thought: "Returning local tool result.",
                tool: "done",
                arguments: ["summary": last.observation]
            )
        }

        // Step 1: route cleanly to the best local tool.
        if let pointing = PointingIntentParser.parse(trimmed) {
            if pointing == .click {
                return AgentToolCall(thought: "Clicking the control under your cursor.", tool: "click_ui", arguments: ["under_mouse": "true"])
            }
            return AgentToolCall(thought: "Inspecting the control under your cursor.", tool: "describe_under_mouse")
        }

        if lower.hasPrefix("remind me to ") || lower.hasPrefix("remind me ") || lower.hasPrefix("add reminder ") {
            let parsed = AskEngine.parseReminder(from: trimmed)
            var args = ["title": parsed?.title ?? trimmed]
            if let when = parsed?.whenPhrase, !when.isEmpty { args["when"] = when }
            return AgentToolCall(thought: "Creating an Apple Reminder (requires your approval).", tool: "create_reminder", arguments: args)
        }

        if lower.contains("inspect ui") || lower.contains("ui tree") || lower.contains("what buttons") || lower.contains("list buttons") {
            return AgentToolCall(thought: "Scanning clickable UI elements in the active window.", tool: "inspect_ui_tree")
        }

        if lower.contains("read screen") || lower.contains("what's on my screen") || lower.contains("whats on my screen") {
            return AgentToolCall(thought: "Reading active window context safely.", tool: "read_screen")
        }

        if lower.contains("organize downloads") || lower.contains("sort downloads") || lower.contains("clean up downloads") {
            return AgentToolCall(thought: "Previewing safe Downloads folder organization.", tool: "organize_downloads", arguments: ["apply": "false"])
        }

        if lower.hasPrefix("run shortcut ") {
            let name = String(trimmed.dropFirst("run shortcut ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return AgentToolCall(thought: "Preparing to run Apple Shortcut (requires approval).", tool: "run_shortcut", arguments: ["name": name])
        }

        if lower.hasPrefix("open http://") || lower.hasPrefix("open https://") {
            let url = String(trimmed.dropFirst("open ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return AgentToolCall(thought: "Opening web link (requires approval).", tool: "open_url", arguments: ["url": url])
        }

        if lower.hasPrefix("click ") || lower.hasPrefix("press button ") {
            let prefix = lower.hasPrefix("click ") ? "click " : "press button "
            let target = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
            return AgentToolCall(thought: "Matching '\(target)' in the active window UI tree.", tool: "click_ui", arguments: ["label": target])
        }

        if lower.hasPrefix("type ") {
            let text = String(trimmed.dropFirst("type ".count))
            return AgentToolCall(thought: "Typing text safely into the active field.", tool: "type_ui", arguments: ["text": text])
        }

        if lower.hasPrefix("press ") {
            let rawKeys = String(trimmed.dropFirst("press ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if KeyCombo.parse(rawKeys) != nil {
                return AgentToolCall(thought: "Pressing keyboard shortcut \(rawKeys).", tool: "press_keys", arguments: ["keys": rawKeys])
            }
        }

        if lower.contains("inspect form") || lower.contains("fill form") || lower.contains("check form") {
            return AgentToolCall(thought: "Inspecting visible form fields without submitting.", tool: "inspect_form")
        }

        if lower.contains("menu") && (lower.contains("list") || lower.contains("show") || lower.contains("what")) {
            return AgentToolCall(thought: "Listing closed menu bar commands.", tool: "list_closed_menus")
        }

        if lower.hasPrefix("scan ") || lower.contains("check secret") || lower.contains("leak") {
            return AgentToolCall(thought: "Scanning text for secrets locally.", tool: "scan_secrets", arguments: ["text": trimmed])
        }

        if ["expense pack", "travel check-in", "morning focus", "privacy checkup"].contains(where: { lower.contains($0) }) {
            return AgentToolCall(thought: "Running matching everyday workflow skill.", tool: "run_skill", arguments: ["name": trimmed])
        }

        let parsedControl = AppControlRouter.parse(trimmed)
        if case .unknown = parsedControl {
            if lower.contains("rm -rf") || lower.contains("sudo ") || lower.contains("empty trash") || lower.contains("format drive") {
                return AgentToolCall(thought: "Checking requested command against Safety Gate.", tool: "run_app_action", arguments: ["command": trimmed])
            }
        } else {
            return AgentToolCall(thought: "Running app control command through Safety Gate.", tool: "run_app_action", arguments: ["command": trimmed])
        }

        if lower.hasPrefix("brief:") || lower.hasPrefix("summarize meeting:") {
            let text = trimmed.split(separator: ":", maxSplits: 1).dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
            return AgentToolCall(thought: "Generating local meeting brief.", tool: "generate_meeting_brief", arguments: ["transcript": text])
        }

        let cleanedQuery = trimmed
            .replacingOccurrences(of: #"^(?i)(find|search|get|show|look up)\s+(me\s+)?(my\s+)?"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentToolCall(
            thought: "Searching local hybrid memory index.",
            tool: "search_memory",
            arguments: ["query": cleanedQuery.isEmpty ? trimmed : cleanedQuery]
        )
    }
}

/// Multi-step Observe -> Plan -> Safety Gate -> Act -> Verify agent loop.
/// Stops cleanly on user approval checkpoints, Safety Gate denials, maxSteps, or emergency stop.
public final class AgentOrchestrator: @unchecked Sendable {
    public let brain: LocalBrainProvider
    public let tools: AgentToolRegistry
    public let maxSteps: Int
    private let lock = NSLock()

    public private(set) var currentGoal: String = ""
    public private(set) var steps: [AgentStepRecord] = []
    public private(set) var status: AgentRunStatus = .idle
    private var pendingCall: AgentToolCall?
    private var isCancelled = false

    public var onUpdate: ((AgentRunStatus, [AgentStepRecord]) -> Void)?

    public init(brain: LocalBrainProvider, tools: AgentToolRegistry, maxSteps: Int = 12) {
        self.brain = brain
        self.tools = tools
        self.maxSteps = max(1, maxSteps)
    }

    public func run(goal: String) async -> AgentRunStatus {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return setStatus(.failed("Enter a goal first."))
        }
        lock.withLock {
            currentGoal = trimmed
            steps = []
            pendingCall = nil
            isCancelled = false
            status = .running
        }
        notify()
        return await continueLoop()
    }

    public func approvePendingStep() async -> AgentRunStatus {
        guard let call = lock.withLock({ () -> AgentToolCall? in
            guard let pending = pendingCall else { return nil }
            pendingCall = nil
            return pending
        }) else {
            return status
        }

        let output = await tools.execute(call, approved: true)
        lock.withLock {
            if let idx = steps.indices.last, steps[idx].status == .awaitingApproval {
                steps[idx].status = output.isDenied ? .denied : .executed
                steps[idx].observation = output.text
                steps[idx].reason = output.approvalReason
            }
            status = .running
        }
        notify()
        return await continueLoop()
    }

    public func denyPendingStep() async -> AgentRunStatus {
        lock.withLock {
            pendingCall = nil
            if let idx = steps.indices.last, steps[idx].status == .awaitingApproval {
                steps[idx].status = .skipped
                steps[idx].observation = "Denied by user."
            }
            status = .running
        }
        notify()
        return await continueLoop()
    }

    public func cancel() {
        let goal = lock.withLock { () -> String in
            isCancelled = true
            pendingCall = nil
            status = .cancelled
            return currentGoal
        }
        tools.controlEngine.auditLog.record(ControlAuditEntry(
            request: goal.isEmpty ? "agent" : goal,
            actionSummary: "Emergency Stop",
            targetApp: "Nearhand Agent",
            outcome: "cancelled"
        ))
        notify()
    }

    private func continueLoop() async -> AgentRunStatus {
        while true {
            let (cancelled, stepCount, goal, history) = lock.withLock {
                (isCancelled, steps.count, currentGoal, steps)
            }
            if cancelled {
                return setStatus(.cancelled)
            }
            if stepCount >= maxSteps {
                return setStatus(.completed(summary: "Stopped after \(maxSteps) steps (max step limit). Last note: \(history.last?.observation ?? "none")"))
            }

            let call = await planNextCall(goal: goal, history: history)
            if lock.withLock({ isCancelled }) {
                return setStatus(.cancelled)
            }

            let nextNumber = stepCount + 1
            if call.tool == "done" {
                let finalOutput = await tools.execute(call, approved: true)
                let record = AgentStepRecord(
                    stepNumber: nextNumber,
                    thought: call.thought,
                    tool: "done",
                    arguments: call.arguments,
                    status: .completed,
                    observation: finalOutput.text
                )
                lock.withLock { steps.append(record) }
                return setStatus(.completed(summary: finalOutput.text))
            }

            let output = await tools.execute(call, approved: false)
            if output.requiresApproval {
                let record = AgentStepRecord(
                    stepNumber: nextNumber,
                    thought: call.thought,
                    tool: call.tool,
                    arguments: call.arguments,
                    status: .awaitingApproval,
                    observation: output.text,
                    reason: output.approvalReason
                )
                lock.withLock {
                    steps.append(record)
                    pendingCall = call
                    status = .awaitingApproval(step: record)
                }
                notify()
                return .awaitingApproval(step: record)
            }

            let record = AgentStepRecord(
                stepNumber: nextNumber,
                thought: call.thought,
                tool: call.tool,
                arguments: call.arguments,
                status: output.isDenied ? .denied : .executed,
                observation: output.text,
                reason: output.approvalReason
            )
            lock.withLock {
                steps.append(record)
                status = .running
            }
            notify()
        }
    }

    private func planNextCall(goal: String, history: [AgentStepRecord]) async -> AgentToolCall {
        guard brain.isLLMBacked else {
            return DeterministicAgentPlanner.nextCall(goal: goal, steps: history)
        }

        let transcript = history.map { step in
            "Step \(step.stepNumber) [\(step.status.rawValue)] \(step.tool)(\(step.arguments)): \(String(step.observation.prefix(500)))"
        }.joined(separator: "\n")

        let system = """
        You are Nearhand's private on-device macOS agent. Respond with ONLY ONE JSON object:
        {"thought": "brief reason", "tool": "tool_name", "args": {"key": "value"}}
        Use "done" with {"summary": "..."} once the goal is answered or safely blocked.
        """
        let prompt = """
        Goal: \(goal)
        Preferences: \(tools.preferencesStore.promptSummary())
        Available tools:
        \(AgentToolRegistry.promptCatalog())
        Previous steps:
        \(transcript.isEmpty ? "(none yet)" : transcript)
        """
        if let raw = try? await brain.complete(system: system, prompt: prompt, maxTokens: 256),
           let parsed = AgentToolCallParser.parse(from: raw)
        {
            return parsed
        }
        return DeterministicAgentPlanner.nextCall(goal: goal, steps: history)
    }

    private func setStatus(_ newStatus: AgentRunStatus) -> AgentRunStatus {
        lock.withLock { status = newStatus }
        notify()
        return newStatus
    }

    private func notify() {
        let snapshot = lock.withLock { (status, steps) }
        onUpdate?(snapshot.0, snapshot.1)
    }
}
