import AppKit
import NearhandCore
import SwiftUI

struct MainWindowView: View {
    @ObservedObject var state: NearhandAppState

    var body: some View {
        TabView {
            PlaygroundTab(state: state)
                .tabItem { Label("Try It", systemImage: "sparkles") }

            AgentTab(state: state)
                .tabItem { Label("Agent", systemImage: "cpu") }

            EcosystemTab(state: state)
                .tabItem { Label("Ecosystem", systemImage: "square.grid.2x2") }

            VaultTab(state: state)
                .tabItem { Label("Vault", systemImage: "lock.shield") }

            MeetingsTab(state: state)
                .tabItem { Label("Meetings", systemImage: "waveform.and.mic") }

            FormsAndControlTab(state: state)
                .tabItem { Label("Forms & Control", systemImage: "rectangle.and.hand.point.up.left") }

            VoiceAndAskTab(state: state)
                .tabItem { Label("Voice & Ask", systemImage: "mic.badge.plus") }

            SourcesTab(state: state)
                .tabItem { Label("Sources & Privacy", systemImage: "slider.horizontal.3") }
        }
        .padding(16)
        .frame(minWidth: 780, minHeight: 560)
    }
}

// MARK: - Tab 1: Try It Playground

private struct PlaygroundTab: View {
    @ObservedObject var state: NearhandAppState
    @State private var leakTestInput: String = "OPENAI_API_KEY=sk-proj-1234567890abcdefghijklmnop"
    @State private var leakTestOutput: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nearhand — Your All-in-One Local Mac Assistant")
                            .font(.title2.weight(.semibold))
                        Text("Smart Paste (\(state.config.hotkey.displayLabel)) · Ask Your Mac (\(state.config.askHotkey.displayLabel)) · Voice Dictation (\(state.config.dictationHotkey.displayLabel))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Seed Sample Data") { state.seedSampleData() }
                    Button("Open Ask Bar") { state.onTriggerAskBar?() }
                }

                if let msg = state.playgroundResult {
                    Text(msg)
                        .font(.caption)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
                }

                GroupBox("Test Smart Paste (Paste Without Copying)") {
                    VStack(alignment: .leading, spacing: 8) {
                        scenarioRow(
                            title: "IndiGo Flight Check-In",
                            subtitle: "Asks for booking reference / PNR",
                            context: ScreenContextSnapshot(
                                appName: "Safari",
                                bundleID: "com.apple.Safari",
                                windowTitle: "IndiGo Web Check-In",
                                focusedLabel: "PNR / Booking Reference"
                            )
                        )
                        Divider()
                        scenarioRow(
                            title: "Chat DM: Address Request",
                            subtitle: "Someone asks: \"Hey, what's your home address?\"",
                            context: ScreenContextSnapshot(
                                appName: "Slack",
                                bundleID: "com.tinyspeck.slackmacgap",
                                windowTitle: "DM with Priya",
                                surroundingTexts: ["Hey, what's your home address so I can ship the parcel?"]
                            )
                        )
                        Divider()
                        scenarioRow(
                            title: "Reimbursement Form",
                            subtitle: "Asks you to attach your Uber invoice",
                            context: ScreenContextSnapshot(
                                appName: "Chrome",
                                bundleID: "com.google.Chrome",
                                windowTitle: "Expense Reimbursement Form",
                                focusedLabel: "Upload Uber receipt PDF",
                                isOpenPanelActive: true
                            )
                        )
                    }
                    .padding(6)
                }

                GroupBox("Test Secret-Leak Guard") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Paste sample text to scan locally", text: $leakTestInput)
                            .textFieldStyle(.roundedBorder)
                        HStack {
                            Button("Scan & Redact") {
                                let findings = SecretLeakGuard.scan(
                                    leakTestInput,
                                    customSecrets: state.vault.sensitiveValuesForLeakGuard()
                                )
                                if findings.isEmpty {
                                    leakTestOutput = "Clean — no secrets detected."
                                } else {
                                    let labels = findings.map(\.label).joined(separator: ", ")
                                    let redacted = SecretLeakGuard.redact(leakTestInput, findings: findings)
                                    leakTestOutput = "Found: \(labels)\nRedacted: \(redacted)"
                                }
                            }
                            if let warning = state.guardMessage {
                                Text(warning).font(.caption).foregroundStyle(.orange)
                            }
                        }
                        if !leakTestOutput.isEmpty {
                            Text(leakTestOutput).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    private func scenarioRow(title: String, subtitle: String, context: ScreenContextSnapshot) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Test Smart Paste") { state.onSimulateContext?(context) }
        }
    }
}

// MARK: - Tab 2: Multi-Step Local AI Agent

private struct AgentTab: View {
    @ObservedObject var state: NearhandAppState
    @State private var goalDraft: String = ""

    private let examples = [
        "Find my cab receipt",
        "Read screen",
        "Inspect form",
        "Tile left",
        "Remind me to send invoice tomorrow",
    ]

    private var isRunning: Bool {
        if case .running = state.agentStatus { return true }
        return false
    }

    private var pendingStep: AgentStepRecord? {
        if case .awaitingApproval(let step) = state.agentStatus { return step }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local AI Agent (Observe → Plan → Safety Gate → Act)")
                            .font(.title3.weight(.semibold))
                        Text(state.activeBrainSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(state.agentStatus.label)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                }

                HStack(spacing: 8) {
                    TextField("Ask Nearhand to do a multi-step local task…", text: $goalDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            state.runAgentGoal(goalDraft)
                        }
                    Button("Run Agent") {
                        state.runAgentGoal(goalDraft)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(goalDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isRunning)

                    Button("Stop") {
                        state.stopAgent()
                    }
                    .disabled(!isRunning && pendingStep == nil)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(examples, id: \.self) { sample in
                            Button(sample) {
                                goalDraft = sample
                                state.runAgentGoal(sample)
                            }
                            .controlSize(.small)
                        }
                    }
                }

                if let pending = pendingStep {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text("Approval required before running '\(pending.tool)'")
                                .font(.subheadline.weight(.semibold))
                        }
                        if let reason = pending.reason {
                            Text(reason).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(pending.observation).font(.caption.monospaced())
                        HStack {
                            Button("Approve Step") { state.approveAgentStep() }
                                .buttonStyle(.borderedProminent)
                            Button("Deny") { state.denyAgentStep() }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.14)))
                }

                if case .completed(let summary) = state.agentStatus {
                    GroupBox("Result") {
                        Text(summary)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                    }
                }

                GroupBox("Live Step Trace (\(state.agentSteps.count))") {
                    if state.agentSteps.isEmpty {
                        Text("No steps yet. Enter a goal above or tap an example.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(state.agentSteps) { step in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text("#\(step.stepNumber) · \(step.tool)")
                                            .font(.caption.weight(.semibold))
                                        Text(step.status.rawValue)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(colorForStatus(step.status))
                                        Spacer()
                                    }
                                    if !step.thought.isEmpty {
                                        Text(step.thought).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    if !step.observation.isEmpty {
                                        Text(step.observation)
                                            .font(.caption.monospaced())
                                            .textSelection(.enabled)
                                    }
                                }
                                if step.id != state.agentSteps.last?.id {
                                    Divider()
                                }
                            }
                        }
                        .padding(6)
                    }
                }
            }
        }
    }

    private func colorForStatus(_ status: AgentStepStatus) -> Color {
        switch status {
        case .executed, .completed: return .green
        case .awaitingApproval: return .orange
        case .denied, .skipped: return .red
        case .planned: return .secondary
        }
    }
}

// MARK: - Tab 3: Computer Use & Local Agent Ecosystem

private struct EcosystemTab: View {
    @ObservedObject var state: NearhandAppState
    @State private var skillName: String = ""
    @State private var skillTrigger: String = ""
    @State private var skillTool: String = "search_memory"
    @State private var skillArg: String = ""
    @State private var mcpName: String = ""
    @State private var mcpCommand: String = ""
    @State private var mcpArgs: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Computer Use & Local Agent Ecosystem")
                            .font(.title3.weight(.semibold))
                        Text("Proactive suggestions, everyday workflow skills, UI-tree control, safe Downloads organizer, and external MCP clients.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let msg = state.ecosystemStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
                }

                if !state.proactiveSuggestions.isEmpty {
                    GroupBox("Proactive Suggestions") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(state.proactiveSuggestions) { suggestion in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(suggestion.title).font(.caption.weight(.semibold))
                                        Text(suggestion.detail).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Run") { state.handleProactiveSuggestion(suggestion) }
                                        .controlSize(.small)
                                        .buttonStyle(.borderedProminent)
                                    Button("Dismiss") { state.dismissProactiveSuggestion(id: suggestion.id) }
                                        .controlSize(.small)
                                }
                            }
                        }
                        .padding(4)
                    }
                }

                GroupBox("Computer Use Controls (Skyfall-Inspired, Safety-Gated)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Acting Policy", selection: Binding(
                            get: { state.actingPolicy },
                            set: { state.setActingPolicy($0) }
                        )) {
                            ForEach(ComputerUseActingPolicy.allCases, id: \.self) { policy in
                                Text(policy.title).tag(policy)
                            }
                        }
                        HStack {
                            Button("Inspect Active UI Tree") { state.inspectActiveUITree() }
                            Button("Preview Organize Downloads") { state.previewOrganizeDownloads() }
                            if !state.pendingOrganizeProposals.isEmpty {
                                Button("Apply (\(state.pendingOrganizeProposals.count) moves)") { state.applyOrganizeProposals() }
                                    .buttonStyle(.borderedProminent)
                            }
                            Button("Undo Last Move") { state.undoLastOrganize() }
                        }
                        if !state.lastUITreePreview.isEmpty {
                            Text(state.lastUITreePreview)
                                .font(.caption2.monospaced())
                                .lineLimit(8)
                                .textSelection(.enabled)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                        }
                        if !state.pendingOrganizeProposals.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(state.pendingOrganizeProposals.prefix(8)) { prop in
                                    Text("• \(URL(fileURLWithPath: prop.sourcePath).lastPathComponent) → \(prop.category)/")
                                        .font(.caption.monospaced())
                                }
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("Everyday Workflow Skills (\(state.skills.count))") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(state.skills) { skill in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(skill.name).font(.subheadline.weight(.medium))
                                        Text(skill.category).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Text(skill.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Run") { state.runSkill(skill) }.controlSize(.small)
                            }
                        }
                        Divider()
                        HStack(spacing: 6) {
                            TextField("Skill name", text: $skillName).textFieldStyle(.roundedBorder)
                            TextField("Trigger phrase", text: $skillTrigger).textFieldStyle(.roundedBorder)
                            Picker("", selection: $skillTool) {
                                Text("search_memory").tag("search_memory")
                                Text("run_app_action").tag("run_app_action")
                                Text("inspect_ui_tree").tag("inspect_ui_tree")
                            }
                            .frame(width: 135)
                            TextField("Query / cmd", text: $skillArg).textFieldStyle(.roundedBorder)
                            Button("Add") {
                                state.addCustomSkill(name: skillName, trigger: skillTrigger, tool: skillTool, queryArg: skillArg)
                                skillName = ""
                                skillTrigger = ""
                                skillArg = ""
                            }
                            .disabled(skillName.isEmpty || skillTrigger.isEmpty)
                        }
                    }
                    .padding(6)
                }

                GroupBox("Connected Local MCP Servers (Client Mode)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Connect local MCP servers (GitHub, Notion, Linear, Slack, SQLite). Outputs are scrubbed by Secret-Leak Guard.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(state.mcpServers) { srv in
                            HStack {
                                Text(srv.name).font(.caption.weight(.semibold))
                                Text(srv.command).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                Spacer()
                                Button(role: .destructive) {
                                    state.removeMCPServer(id: srv.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        HStack(spacing: 6) {
                            TextField("Name (e.g. github)", text: $mcpName).textFieldStyle(.roundedBorder)
                            TextField("Executable path", text: $mcpCommand).textFieldStyle(.roundedBorder)
                            TextField("Args", text: $mcpArgs).textFieldStyle(.roundedBorder)
                            Button("Add") {
                                state.addMCPServer(name: mcpName, command: mcpCommand, argsText: mcpArgs)
                                mcpName = ""
                                mcpCommand = ""
                                mcpArgs = ""
                            }
                            .disabled(mcpName.isEmpty || mcpCommand.isEmpty)
                        }
                    }
                    .padding(6)
                }
            }
        }
    }
}

// MARK: - Tab 4: Personal Vault

private struct VaultTab: View {
    @ObservedObject var state: NearhandAppState
    @State private var label: String = ""
    @State private var value: String = ""
    @State private var category: VaultCategory = .address
    @State private var requiresTouchID: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Personal Vault (Encrypted AES-GCM)")
                .font(.title3.weight(.semibold))
            Text("Touch ID items keep only their label searchable — real values stay encrypted in vault.enc until you approve.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Picker("", selection: $category) {
                    ForEach(VaultCategory.allCases.filter { $0 != .pinnedFile }, id: \.self) { cat in
                        Text(cat.displayName).tag(cat)
                    }
                }
                .frame(width: 150)

                TextField("Label (e.g. Home Address)", text: $label).textFieldStyle(.roundedBorder)
                TextField("Value", text: $value).textFieldStyle(.roundedBorder)
                Toggle("Touch ID", isOn: $requiresTouchID).toggleStyle(.checkbox)
                Button("Add") {
                    guard !label.isEmpty, !value.isEmpty else { return }
                    state.addVaultEntry(label: label, category: category, value: value, requiresTouchID: requiresTouchID)
                    label = ""
                    value = ""
                }
                .disabled(label.isEmpty || value.isEmpty)
            }

            HStack {
                Button("Pin Document File (Resume, ID Scan)…") { pickPinnedFile() }
                Spacer()
                Text("\(state.vaultEntries.count) vault entries").font(.caption).foregroundStyle(.secondary)
            }

            List {
                ForEach(state.vaultEntries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(entry.label).font(.subheadline.weight(.medium))
                                if entry.requiresTouchID {
                                    Image(systemName: "touchid").font(.caption2).foregroundStyle(.orange)
                                }
                            }
                            Text(entry.category.displayName).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(entry.requiresTouchID ? "Encrypted" : entry.value)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Button(role: .destructive) {
                            state.deleteVaultEntry(id: entry.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func pickPinnedFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            state.addVaultEntry(
                label: url.deletingPathExtension().lastPathComponent,
                category: .pinnedFile,
                value: url.lastPathComponent,
                filePath: url.path,
                requiresTouchID: false
            )
        }
    }
}

// MARK: - Tab 3: Offline Meetings + Apple Reminders & Calendar Export

private struct MeetingsTab: View {
    @ObservedObject var state: NearhandAppState
    @State private var draftTitle: String = ""
    @State private var draftTranscript: String = "Priya: We decided to launch v1 next Tuesday.\nHarsh: I will send the final pricing sheet by Friday.\nPriya: Should we include annual billing?\nHarsh: Let's meet tomorrow at 3pm for the launch review."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Offline Call & Meeting Notes")
                            .font(.title3.weight(.semibold))
                        Text("Records locally on-device (no bots), writes structured briefs, and exports to Apple Reminders & Calendar.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(state.isRecordingMeeting ? "Stop & Write Brief" : "Start Offline Recording") {
                        state.toggleMeetingRecording(title: draftTitle.isEmpty ? nil : draftTitle)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(state.isRecordingMeeting ? .red : .accentColor)
                }

                Toggle("Capture remote call audio via CoreAudio Tap (Zoom/Meet/Teams — bot-free, macOS 14.2+)", isOn: Binding(
                    get: { state.config.enableSystemAudioCapture },
                    set: { state.config.enableSystemAudioCapture = $0; state.saveConfig() }
                ))
                .font(.caption)

                if let warn = state.systemAudioWarning {
                    Text(warn).font(.caption).foregroundStyle(.orange)
                }

                if let msg = state.meetingStatusMessage {
                    Text(msg).font(.caption).foregroundStyle(.secondary)
                }

                if state.isRecordingMeeting {
                    GroupBox("Live On-Device Transcript") {
                        Text(state.liveMeetingTranscript.isEmpty ? "Listening…" : state.liveMeetingTranscript)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                    }
                }

                GroupBox("Generate Brief From Notes / Transcript (Offline)") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Meeting Title (e.g. Launch Sync)", text: $draftTitle)
                            .textFieldStyle(.roundedBorder)
                        TextEditor(text: $draftTranscript)
                            .font(.caption.monospaced())
                            .frame(height: 90)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                        Button("Generate Local Brief & Save") {
                            state.generateBriefFromPastedTranscript(title: draftTitle, transcript: draftTranscript)
                        }
                    }
                    .padding(6)
                }

                ForEach(state.meetings) { session in
                    GroupBox(session.title) {
                        VStack(alignment: .leading, spacing: 8) {
                            if let brief = session.brief {
                                if !brief.summary.isEmpty {
                                    Text(brief.summary).font(.subheadline)
                                }
                                if !brief.decisions.isEmpty {
                                    Text("Decisions: " + brief.decisions.joined(separator: " • "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if !brief.openQuestions.isEmpty {
                                    Text("Open Questions: " + brief.openQuestions.joined(separator: " • "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if !brief.actionItems.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Action Items (\(brief.actionItems.count)):").font(.caption.weight(.semibold))
                                        ForEach(brief.actionItems) { item in
                                            Text("• \(item.text)\(item.owner.map { " [\($0)]" } ?? "")\(item.duePhrase.map { " (\($0))" } ?? "")")
                                                .font(.caption)
                                        }
                                    }
                                }
                                if !brief.scheduledEvents.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Scheduled Follow-Ups (\(brief.scheduledEvents.count)):").font(.caption.weight(.semibold))
                                        ForEach(brief.scheduledEvents) { evt in
                                            Text("• \(evt.title) (\(evt.whenPhrase))").font(.caption)
                                        }
                                    }
                                }
                                HStack {
                                    Button("Add Tasks to Reminders") { state.exportMeetingReminders(session: session) }
                                        .disabled(brief.actionItems.isEmpty)
                                    Button("Add Events to Calendar") { state.exportMeetingEvents(session: session) }
                                        .disabled(brief.scheduledEvents.isEmpty)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }
                }
            }
        }
    }
}

// MARK: - Tab 4: Multi-Field Form Filler & Approved App Control

private struct FormsAndControlTab: View {
    @ObservedObject var state: NearhandAppState
    @State private var controlCommand: String = "tile left"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Multi-Field Form Filler (Never Auto-Submits)") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button("Inspect Active Window") { state.inspectActiveForm() }
                            Button("Try Demo Form Preview") { state.buildDemoFormPlan() }
                            if state.activeFormPlan != nil {
                                Button("Approve & Fill Fields") { state.executeActiveFormPlan() }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                        if let msg = state.formStatusMessage {
                            Text(msg).font(.caption).foregroundStyle(.secondary)
                        }
                        if let plan = state.activeFormPlan {
                            ForEach(plan.matches) { match in
                                HStack {
                                    Image(systemName: match.suggestion.requiresTouchID ? "touchid" : "checkmark.circle.fill")
                                        .foregroundStyle(match.suggestion.requiresTouchID ? .orange : .green)
                                    Text(match.field.label).font(.caption.weight(.semibold))
                                    Text("→").foregroundStyle(.tertiary)
                                    Text(match.suggestion.displayValue).font(.caption.monospaced())
                                    Spacer()
                                    Text(match.suggestion.reason).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("Approved App Control (Deterministic Safety Gate)") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("Try: tile left, maximize, open Safari, close tab, export as PDF", text: $controlCommand)
                                .textFieldStyle(.roundedBorder)
                            Button("Run") { state.runControlCommand(controlCommand) }
                        }
                        HStack(spacing: 8) {
                            Button("Tile Left") { state.runControlCommand("tile left") }
                            Button("Tile Right") { state.runControlCommand("tile right") }
                            Button("Maximize") { state.runControlCommand("maximize") }
                            Button("Center") { state.runControlCommand("center window") }
                        }
                        if let pending = state.pendingControlPlan {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                Text("Confirm action: \(pending.action.summary)").font(.caption.weight(.semibold))
                                Spacer()
                                Button("Allow Once") { state.approvePendingControlPlan() }
                                    .buttonStyle(.borderedProminent)
                                Button("Cancel") { state.cancelPendingControlPlan() }
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                        }
                        if let msg = state.controlStatusMessage {
                            Text(msg).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }

                GroupBox("Local Action Audit Log (action-log.jsonl)") {
                    VStack(alignment: .leading, spacing: 4) {
                        if state.auditEntries.isEmpty {
                            Text("No actions logged yet.").font(.caption).foregroundStyle(.secondary)
                        } else {
                            ForEach(state.auditEntries.prefix(10)) { entry in
                                HStack {
                                    Text(entry.actionSummary).font(.caption.weight(.medium))
                                    Text("· \(entry.targetApp)").font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(entry.outcome).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .padding(6)
                }
            }
        }
    }
}

// MARK: - Tab 5: Voice Dictation & Ask Bar

private struct VoiceAndAskTab: View {
    @ObservedObject var state: NearhandAppState
    @State private var sampleSpeech: String = "um hey priya comma i mean can you send the invoice new line thanks period"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Offline Voice Dictation (\(state.config.dictationHotkey.displayLabel))") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button(state.isDictating ? "Stop & Paste" : "Start Offline Dictation") {
                                state.toggleVoiceDictation()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(state.isDictating ? .red : .accentColor)

                            Text(state.isSpeechAuthorized && state.isMicAuthorized ? "Mic & Speech Ready" : "Permissions requested on first start")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let msg = state.voiceStatusMessage {
                            Text(msg).font(.caption).foregroundStyle(.secondary)
                        }
                        if !state.liveDictationText.isEmpty {
                            Text(state.liveDictationText)
                                .font(.body)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
                        }
                    }
                    .padding(6)
                }

                GroupBox("Filler & Punctuation Cleanup Preview") {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Sample raw speech", text: $sampleSpeech).textFieldStyle(.roundedBorder)
                        Text("Cleaned: \(DictationFormatter.clean(sampleSpeech))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .padding(6)
                }

                GroupBox("Ask Your Mac Bar (\(state.config.askHotkey.displayLabel))") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Press \(state.config.askHotkey.displayLabel) anywhere to search Vault, Downloads, Meetings, Calendar, or run commands like \"remind me to send invoice tomorrow at 3pm\", \"fill form\", or \"tile left\".")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Open Ask Bar Now") { state.onTriggerAskBar?() }
                    }
                    .padding(6)
                }
            }
        }
    }
}

// MARK: - Tab 6: Sources, Local Bridge & Privacy

private struct SourcesTab: View {
    private static let mcpSnippet = """
    {"mcpServers":{"nearhand":{"command":"/Applications/Nearhand.app/Contents/MacOS/nearhand-cli","args":["mcp"]}}}
    """

    @ObservedObject var state: NearhandAppState
    @State private var llmEndpointDraft: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Permissions & Shortcuts") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(
                                state.isAccessibilityTrusted ? "Accessibility enabled" : "Accessibility needed for hotkeys & smart paste",
                                systemImage: state.isAccessibilityTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(state.isAccessibilityTrusted ? .green : .orange)
                            Spacer()
                            Button("Request Access") {
                                ScreenContextReader.promptForAccessibility()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { state.refreshPermissions() }
                            }
                            Button("Open Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }

                        Picker("Smart Paste Shortcut", selection: Binding(
                            get: { state.config.hotkey.displayLabel },
                            set: { label in
                                state.config.hotkey = label == "⌘⇧V" ? .commandShiftV : .defaultSmartPaste
                                state.saveConfig()
                            }
                        )) {
                            Text("⌃⇧V (Recommended — no Mac conflict)").tag("⌃⇧V")
                            Text("⌘⇧V").tag("⌘⇧V")
                        }
                    }
                    .padding(6)
                }

                GroupBox("Local Data Sources (100% On-Device)") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(state.config.watchedFolders, id: \.self) { path in
                            HStack {
                                Image(systemName: "folder")
                                Text(path).font(.caption.monospaced())
                                Spacer()
                                Button("Remove") {
                                    state.config.watchedFolders.removeAll { $0 == path }
                                    state.saveConfig()
                                }
                            }
                        }
                        HStack {
                            Button("Add Folder…") { addFolder() }
                            Button("Re-index Now") { state.reindexNow() }
                            Spacer()
                            Text(state.lastScanStatus).font(.caption).foregroundStyle(.secondary)
                        }
                        Divider()
                        Toggle("Read Apple Contacts (read-only)", isOn: Binding(
                            get: { state.config.enableContacts },
                            set: { state.toggleContacts($0) }
                        ))
                        Toggle("Read Apple Calendar events & flight PNRs (read-only)", isOn: Binding(
                            get: { state.config.enableCalendarRead },
                            set: { state.toggleCalendarRead($0) }
                        ))
                        Toggle("Keep recent clipboard history (skips password managers)", isOn: Binding(
                            get: { state.config.enableClipboardHistory },
                            set: { state.config.enableClipboardHistory = $0; state.saveConfig() }
                        ))
                        Toggle("Secret-Leak Guard (warn before pasting secrets)", isOn: Binding(
                            get: { state.config.enablePrivacyGuard },
                            set: { state.config.enablePrivacyGuard = $0; state.saveConfig() }
                        ))
                        Toggle("Enable Offline Voice Dictation (\(state.config.dictationHotkey.displayLabel))", isOn: Binding(
                            get: { state.config.enableVoiceDictation },
                            set: { state.config.enableVoiceDictation = $0; state.saveConfig() }
                        ))
                        Toggle("Enable Approved App Control", isOn: Binding(
                            get: { state.config.enableAppControl },
                            set: { state.config.enableAppControl = $0; state.saveConfig() }
                        ))
                        Toggle("Screen Vision OCR fallback (compositor-safe, skips password managers)", isOn: Binding(
                            get: { state.config.enableScreenVisionFallback },
                            set: {
                                state.config.enableScreenVisionFallback = $0
                                if $0 && !ScreenVisionFallback.hasScreenRecordingPermission {
                                    ScreenVisionFallback.requestScreenRecordingPermission()
                                }
                                state.saveConfig()
                            }
                        ))
                    }
                    .padding(6)
                }

                GroupBox("Zero-Leak Local MCP Server (Claude Code / Cursor)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Connect external coding agents safely over stdio. All responses scrub secrets and Touch ID Vault items stay locked.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Text(Self.mcpSnippet)
                                .font(.caption2.monospaced())
                                .lineLimit(2)
                                .textSelection(.enabled)
                            Spacer()
                            Button("Copy MCP JSON") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(Self.mcpSnippet, forType: .string)
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("Optional Local-Only Chrome Bridge (127.0.0.1)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Run local bridge on 127.0.0.1:\(state.config.localBridgePort) for Chrome extension", isOn: Binding(
                            get: { state.config.enableLocalBridge },
                            set: { state.config.enableLocalBridge = $0; state.saveConfig() }
                        ))
                        Text("Load chrome-extension/ unpacked in Chrome and paste this token so Gmail confirmations/PNRs stay 100% local:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Text(state.config.localBridgeToken)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                            Spacer()
                            Button("Copy Token") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(state.config.localBridgeToken, forType: .string)
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("On-Device AI Brain (Zero Cloud)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.activeBrainSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Uses Apple FoundationModels on macOS 26+ automatically, or an optional local Ollama/MLX endpoint on 127.0.0.1.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            TextField("http://127.0.0.1:11434", text: $llmEndpointDraft).textFieldStyle(.roundedBorder)
                            Button("Save") {
                                let trimmed = llmEndpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                state.config.localBrainEndpoint = trimmed.isEmpty ? nil : trimmed
                                state.saveConfig()
                            }
                        }
                    }
                    .padding(6)
                    .onAppear { llmEndpointDraft = state.config.localBrainEndpoint ?? "" }
                }

                GroupBox("All Active Modules (Phases 1–4)") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(NearhandModule.allCases) { module in
                            HStack(alignment: .top) {
                                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(module.title).font(.subheadline.weight(.medium))
                                        Text(module.phaseLabel).font(.caption2).foregroundStyle(.green)
                                    }
                                    Text(module.summary).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            if !state.config.watchedFolders.contains(url.path) {
                state.config.watchedFolders.append(url.path)
                state.saveConfig()
                state.reindexNow()
            }
        }
    }
}
