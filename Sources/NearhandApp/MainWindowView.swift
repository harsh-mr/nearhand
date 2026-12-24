import AppKit
import NearhandCore
import SwiftUI

struct MainWindowView: View {
    @ObservedObject var state: NearhandAppState

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Nearhand")
                            .font(.headline)
                        Text(state.isAccessibilityTrusted ? "Ready on this Mac" : "Setup needed")
                            .font(.caption2)
                            .foregroundStyle(state.isAccessibilityTrusted ? Color.green : Color.orange)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 10)

                List(SidebarSection.allCases, selection: Binding(
                    get: { state.selectedSection },
                    set: { next in
                        if let next { state.selectedSection = next }
                    }
                )) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .tag(section)
                }
                .listStyle(.sidebar)

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("\(state.indexedCount) items saved locally")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("100% private · Zero cloud")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 205, max: 230)
        } detail: {
            Group {
                switch state.selectedSection {
                case .home:
                    HomeView(state: state)
                case .myInfo:
                    MyInfoView(state: state)
                case .meetings:
                    MeetingsVoiceView(state: state)
                case .automations:
                    AutomationsView(state: state)
                case .settings:
                    SettingsView(state: state)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 820, minHeight: 560)
    }
}

// MARK: - 1. Home (Guided Setup, Try It Sandbox, Ask Nearhand Anything)

private struct HomeView: View {
    @ObservedObject var state: NearhandAppState
    @State private var goalDraft: String = ""
    @State private var showSteps: Bool = false
    @State private var quickAddress: String = ""
    @State private var quickEmail: String = ""
    @State private var quickPhone: String = ""
    @State private var showSetupEvenWhenDone: Bool = false

    private let promptChips = [
        "Find my cab receipt",
        "Organize Downloads",
        "Remind me to send invoice tomorrow",
        "What am I pointing at?",
    ]

    private var needsSetup: Bool {
        !state.isAccessibilityTrusted || state.vaultEntries.isEmpty
    }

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
            VStack(alignment: .leading, spacing: 18) {
                // Header
                VStack(alignment: .leading, spacing: 6) {
                    Text("What can I help with?")
                        .font(.title.weight(.semibold))
                    Text("Nearhand finds your info, writes notes, and handles everyday Mac tasks — privately on this Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                // 3 Clear Shortcut Pills
                HStack(spacing: 10) {
                    shortcutPill(
                        keys: state.config.hotkey.displayLabel,
                        title: "Smart Paste",
                        subtitle: "Paste without copying",
                        active: state.hotkeysActive
                    ) {
                        state.onTriggerSmartPaste?()
                    }
                    shortcutPill(
                        keys: state.config.askHotkey.displayLabel,
                        title: "Quick Bar",
                        subtitle: "Search or command",
                        active: state.hotkeysActive
                    ) {
                        state.onTriggerAskBar?()
                    }
                    shortcutPill(
                        keys: state.config.dictationHotkey.displayLabel,
                        title: "Voice Typing",
                        subtitle: state.isDictating ? "Listening…" : "Speak to type",
                        active: state.hotkeysActive
                    ) {
                        state.selectedSection = .meetings
                        state.toggleVoiceDictation()
                    }
                }

                // Main Command Box
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(Color.accentColor)
                            TextField("Ask anything… e.g. 'Find my cab receipt' or 'Organize Downloads'", text: $goalDraft)
                                .textFieldStyle(.plain)
                                .font(.body)
                                .onSubmit {
                                    state.runAgentGoal(goalDraft)
                                }
                            if isRunning || pendingStep != nil {
                                Button("Stop") { state.stopAgent() }
                            }
                            Button("Run") {
                                state.runAgentGoal(goalDraft)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(goalDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isRunning)
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))

                        HStack(spacing: 6) {
                            ForEach(promptChips, id: \.self) { chip in
                                Button(chip) {
                                    goalDraft = chip
                                    state.runAgentGoal(chip)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(6)
                }

                // Approval Banner when paused
                if let pending = pendingStep {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                            Text("Quick check before I continue")
                                .font(.subheadline.weight(.semibold))
                        }
                        Text(pending.observation)
                            .font(.callout)
                        if let reason = pending.reason {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("Approve") { state.approveAgentStep() }
                                .buttonStyle(.borderedProminent)
                            Button("Cancel") { state.denyAgentStep() }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.14)))
                }

                // Live Result Card
                if isRunning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Working on it locally…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
                } else if case .completed(let summary) = state.agentStatus {
                    GroupBox("Answer") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(summary)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if !state.agentSteps.isEmpty {
                                DisclosureGroup("Show steps (\(state.agentSteps.count))", isExpanded: $showSteps) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(state.agentSteps) { step in
                                            HStack(alignment: .top, spacing: 6) {
                                                Text("\(step.stepNumber).")
                                                    .font(.caption.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(step.thought.isEmpty ? step.tool : step.thought)
                                                        .font(.caption.weight(.medium))
                                                    if !step.observation.isEmpty {
                                                        Text(step.observation)
                                                            .font(.caption2)
                                                            .foregroundStyle(.secondary)
                                                            .lineLimit(3)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    .padding(.top, 4)
                                }
                                .font(.caption)
                            }
                        }
                        .padding(6)
                    }
                } else if case .failed(let msg) = state.agentStatus {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                // Proactive Suggestion Strip (if any)
                if let top = state.proactiveSuggestions.first {
                    HStack(spacing: 10) {
                        Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(top.title).font(.subheadline.weight(.medium))
                            Text(top.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Do It") { state.handleProactiveSuggestion(top) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        Button("Dismiss") { state.dismissProactiveSuggestion(id: top.id) }
                            .controlSize(.small)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.09)))
                }

                // 3-Step Quick Setup (shown automatically until setup is done)
                if needsSetup {
                    setupCard
                } else {
                    DisclosureGroup("Setup Guide & Smart Paste Test Box", isExpanded: $showSetupEvenWhenDone) {
                        setupCard.padding(.top, 6)
                    }
                    .font(.subheadline.weight(.medium))
                }
            }
            .padding(24)
        }
    }

    private var setupCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Quick Setup (Takes 1 minute)")
                        .font(.headline)
                    Spacer()
                    if !needsSetup {
                        Label("All set", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    }
                }

                // Step 1: Accessibility
                HStack(alignment: .top, spacing: 10) {
                    stepBadge("1", done: state.isAccessibilityTrusted)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Allow Mac Access")
                            .font(.subheadline.weight(.semibold))
                        Text(
                            state.isAccessibilityTrusted
                                ? "Enabled — shortcuts now work inside any app."
                                : "Needed so ⌃⇧V, ⌥Space, and ⌥D work in Safari, Slack, Chrome, and Mail. Updates automatically."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if !state.isAccessibilityTrusted {
                            HStack {
                                Button("Turn On Access") {
                                    ScreenContextReader.promptForAccessibility()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                Button("Open System Settings") {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .controlSize(.small)
                            }
                            .padding(.top, 2)
                        }
                    }
                }

                Divider()

                // Step 2: Save Your Basics
                HStack(alignment: .top, spacing: 10) {
                    stepBadge("2", done: !state.vaultEntries.isEmpty)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Save Your Basics (or load sample data)")
                            .font(.subheadline.weight(.semibold))
                        Text("Everything stays encrypted on your Mac. Address is locked with Touch ID.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            TextField("Home address", text: $quickAddress).textFieldStyle(.roundedBorder)
                            TextField("Email", text: $quickEmail).textFieldStyle(.roundedBorder)
                            TextField("Phone", text: $quickPhone).textFieldStyle(.roundedBorder)
                        }
                        HStack {
                            Button("Save Basics") {
                                state.quickAddEssentials(address: quickAddress, email: quickEmail, phone: quickPhone)
                                quickAddress = ""
                                quickEmail = ""
                                quickPhone = ""
                            }
                            .controlSize(.small)
                            .disabled(quickAddress.isEmpty && quickEmail.isEmpty && quickPhone.isEmpty)

                            Button("Load Sample Info") {
                                state.seedSampleData()
                            }
                            .controlSize(.small)
                        }
                    }
                }

                Divider()

                // Step 3: Interactive Try It Sandbox
                HStack(alignment: .top, spacing: 10) {
                    stepBadge("3", done: !state.sandboxText.isEmpty)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Try Smart Paste Right Here")
                            .font(.subheadline.weight(.semibold))
                        Text("Tap a scenario below to see Nearhand pop up and paste directly into this box:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Button("Test Flight PNR") {
                                state.onSimulateContext?(ScreenContextSnapshot(
                                    appName: "Safari",
                                    bundleID: "com.apple.Safari",
                                    windowTitle: "IndiGo Web Check-In",
                                    focusedLabel: "PNR / Booking Reference"
                                ))
                            }
                            .controlSize(.small)

                            Button("Test Address") {
                                state.onSimulateContext?(ScreenContextSnapshot(
                                    appName: "Slack",
                                    bundleID: "com.tinyspeck.slackmacgap",
                                    windowTitle: "DM with Priya",
                                    surroundingTexts: ["Hey, what's your home address so I can ship the parcel?"]
                                ))
                            }
                            .controlSize(.small)

                            Button("Test Invoice") {
                                state.onSimulateContext?(ScreenContextSnapshot(
                                    appName: "Chrome",
                                    bundleID: "com.google.Chrome",
                                    windowTitle: "Expense Reimbursement Form",
                                    focusedLabel: "Upload Uber receipt PDF",
                                    isOpenPanelActive: true
                                ))
                            }
                            .controlSize(.small)
                        }
                        TextField("Test box — pasted result appears here", text: $state.sandboxText)
                            .textFieldStyle(.roundedBorder)
                        if let feedback = state.playgroundResult {
                            Text(feedback)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    private func shortcutPill(keys: String, title: String, subtitle: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(keys)
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.14)))
                    Spacer()
                    Circle()
                        .fill(active ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                }
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private func stepBadge(_ number: String, done: Bool) -> some View {
        ZStack {
            Circle()
                .fill(done ? Color.green : Color.accentColor)
                .frame(width: 22, height: 22)
            if done {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
            } else {
                Text(number)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
            }
        }
    }
}

// MARK: - 2. My Info (Personal Vault)

private struct MyInfoView: View {
    @ObservedObject var state: NearhandAppState
    @State private var label: String = ""
    @State private var value: String = ""
    @State private var category: VaultCategory = .address
    @State private var requiresTouchID: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("My Info")
                    .font(.title2.weight(.semibold))
                Text("Saved securely on your Mac. Items marked with Touch ID stay locked until you approve pasting them.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            GroupBox("Add Something New") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Picker("", selection: $category) {
                            ForEach(VaultCategory.allCases.filter { $0 != .pinnedFile }, id: \.self) { cat in
                                Text(cat.displayName).tag(cat)
                            }
                        }
                        .frame(width: 155)

                        TextField("Name (e.g. Home Address)", text: $label).textFieldStyle(.roundedBorder)
                        TextField("Value", text: $value).textFieldStyle(.roundedBorder)
                        Toggle("Touch ID", isOn: $requiresTouchID).toggleStyle(.checkbox)
                        Button("Save") {
                            guard !label.isEmpty, !value.isEmpty else { return }
                            state.addVaultEntry(label: label, category: category, value: value, requiresTouchID: requiresTouchID)
                            label = ""
                            value = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(label.isEmpty || value.isEmpty)
                    }
                    HStack {
                        Button("Pin an Important File (Resume, ID Scan)…") { pickPinnedFile() }
                        Spacer()
                        Text("\(state.vaultEntries.count) saved")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(6)
            }

            if state.vaultEntries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No saved info yet")
                        .font(.headline)
                    Text("Add your address, email, phone, or pin your resume — or load sample info to try it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Load Sample Info") { state.seedSampleData() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(state.vaultEntries) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(entry.label).font(.subheadline.weight(.medium))
                                    if entry.requiresTouchID {
                                        Label("Locked with Touch ID", systemImage: "touchid")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                                Text(entry.category.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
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
                .listStyle(.inset)
            }
        }
        .padding(24)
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

// MARK: - 3. Meetings & Voice

private struct MeetingsVoiceView: View {
    @ObservedObject var state: NearhandAppState
    @State private var draftTitle: String = ""
    @State private var draftTranscript: String = "Priya: We decided to launch v1 next Tuesday.\nHarsh: I will send the final pricing sheet by Friday.\nPriya: Should we include annual billing?\nHarsh: Let's meet tomorrow at 3pm for the launch review."
    @State private var showPasteBox: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Meetings & Voice")
                        .font(.title2.weight(.semibold))
                    Text("Record meeting notes without bots or speak anywhere to type — all processed privately on your Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                GroupBox("Meeting Notes") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            TextField("Optional meeting title (e.g. Product Sync)", text: $draftTitle)
                                .textFieldStyle(.roundedBorder)
                            Button(state.isRecordingMeeting ? "Stop & Summarize" : "Start Recording Meeting") {
                                state.toggleMeetingRecording(title: draftTitle.isEmpty ? nil : draftTitle)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(state.isRecordingMeeting ? .red : .accentColor)
                        }

                        Toggle("Also record other people on the call (Zoom / Meet / Teams)", isOn: Binding(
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
                            Text(state.liveMeetingTranscript.isEmpty ? "Listening locally…" : state.liveMeetingTranscript)
                                .font(.body)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                        }

                        DisclosureGroup("Or paste meeting notes to summarize", isExpanded: $showPasteBox) {
                            VStack(alignment: .leading, spacing: 8) {
                                TextEditor(text: $draftTranscript)
                                    .font(.caption.monospaced())
                                    .frame(height: 85)
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                                Button("Summarize Notes") {
                                    state.generateBriefFromPastedTranscript(title: draftTitle, transcript: draftTranscript)
                                }
                            }
                            .padding(.top, 6)
                        }
                        .font(.caption)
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
                                        Text("Tasks (\(brief.actionItems.count)):").font(.caption.weight(.semibold))
                                        ForEach(brief.actionItems) { item in
                                            Text("• \(item.text)\(item.owner.map { " [\($0)]" } ?? "")\(item.duePhrase.map { " (\($0))" } ?? "")")
                                                .font(.caption)
                                        }
                                    }
                                }
                                if !brief.scheduledEvents.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Follow-Ups (\(brief.scheduledEvents.count)):").font(.caption.weight(.semibold))
                                        ForEach(brief.scheduledEvents) { evt in
                                            Text("• \(evt.title) (\(evt.whenPhrase))").font(.caption)
                                        }
                                    }
                                }
                                HStack {
                                    Button("Add to Reminders") { state.exportMeetingReminders(session: session) }
                                        .disabled(brief.actionItems.isEmpty)
                                    Button("Add to Calendar") { state.exportMeetingEvents(session: session) }
                                        .disabled(brief.scheduledEvents.isEmpty)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }
                }

                GroupBox("Voice Typing (\(state.config.dictationHotkey.displayLabel))") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button(state.isDictating ? "Stop & Type" : "Start Voice Typing") {
                                state.toggleVoiceDictation()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(state.isDictating ? .red : .accentColor)
                            Text(state.isSpeechAuthorized && state.isMicAuthorized ? "Ready" : "Will ask Mic & Speech permission on first use")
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
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                        }
                    }
                    .padding(6)
                }
            }
            .padding(24)
        }
    }
}

// MARK: - 4. Automations (Cleanup, Workflows, Form Filler, Window Layout)

private struct AutomationsView: View {
    @ObservedObject var state: NearhandAppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Automations")
                        .font(.title2.weight(.semibold))
                    Text("One-click helpers for everyday chores. Nearhand always previews changes before moving files or clicking risky buttons.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let msg = state.ecosystemStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
                }

                if !state.proactiveSuggestions.isEmpty {
                    GroupBox("Suggestions For You") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(state.proactiveSuggestions) { suggestion in
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(suggestion.title).font(.subheadline.weight(.medium))
                                        Text(suggestion.detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Run") { state.handleProactiveSuggestion(suggestion) }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    Button("Dismiss") { state.dismissProactiveSuggestion(id: suggestion.id) }
                                        .controlSize(.small)
                                }
                            }
                        }
                        .padding(6)
                    }
                }

                GroupBox("Clean Up Downloads") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sorts loose receipts, tickets, screenshots, documents, and installers into neat folders. Always reversible.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Preview Cleanup") { state.previewOrganizeDownloads() }
                            if !state.pendingOrganizeProposals.isEmpty {
                                Button("Move \(state.pendingOrganizeProposals.count) Files") { state.applyOrganizeProposals() }
                                    .buttonStyle(.borderedProminent)
                            }
                            Button("Undo Last Move") { state.undoLastOrganize() }
                        }
                        if !state.pendingOrganizeProposals.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(state.pendingOrganizeProposals.prefix(10)) { prop in
                                    Text("• \(URL(fileURLWithPath: prop.sourcePath).lastPathComponent) → \(prop.category)/")
                                        .font(.caption.monospaced())
                                }
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("One-Click Workflows") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(state.skills) { skill in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(skill.name).font(.subheadline.weight(.medium))
                                    Text(skill.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Run") { state.runSkill(skill) }
                                    .controlSize(.small)
                            }
                            if skill.id != state.skills.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("Fill Active Form (Never Clicks Submit)") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button("Inspect Active Window") { state.inspectActiveForm() }
                            Button("Try Demo Form") { state.buildDemoFormPlan() }
                            if state.activeFormPlan != nil {
                                Button("Approve & Fill") { state.executeActiveFormPlan() }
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
                                }
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("Quick Window Layout") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button("Left Half") { state.runControlCommand("tile left") }
                            Button("Right Half") { state.runControlCommand("tile right") }
                            Button("Maximize") { state.runControlCommand("maximize") }
                            Button("Center") { state.runControlCommand("center window") }
                        }
                        if let pending = state.pendingControlPlan {
                            HStack {
                                Text("Confirm: \(pending.action.summary)").font(.caption.weight(.semibold))
                                Spacer()
                                Button("Allow") { state.approvePendingControlPlan() }.buttonStyle(.borderedProminent)
                                Button("Cancel") { state.cancelPendingControlPlan() }
                            }
                        }
                        if let msg = state.controlStatusMessage {
                            Text(msg).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }
            }
            .padding(24)
        }
    }
}

// MARK: - 5. Settings (Simple Controls + Collapsed Advanced Section)

private struct SettingsView: View {
    private static let mcpSnippet = """
    {"mcpServers":{"nearhand":{"command":"/Applications/Nearhand.app/Contents/MacOS/nearhand-cli","args":["mcp"]}}}
    """

    @ObservedObject var state: NearhandAppState
    @State private var llmEndpointDraft: String = ""
    @State private var showAdvanced: Bool = false
    @State private var skillName: String = ""
    @State private var skillTrigger: String = ""
    @State private var skillTool: String = "search_memory"
    @State private var skillArg: String = ""
    @State private var mcpName: String = ""
    @State private var mcpCommand: String = ""
    @State private var mcpArgs: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Settings")
                    .font(.title2.weight(.semibold))

                GroupBox("Permissions") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(
                                state.isAccessibilityTrusted ? "Mac Access enabled" : "Mac Access needed for shortcuts",
                                systemImage: state.isAccessibilityTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(state.isAccessibilityTrusted ? .green : .orange)
                            Spacer()
                            Button("Turn On") {
                                ScreenContextReader.promptForAccessibility()
                            }
                            Button("Open Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                        HStack {
                            Label(
                                state.isMicAuthorized && state.isSpeechAuthorized ? "Microphone & Speech enabled" : "Microphone & Speech requested on first voice use",
                                systemImage: state.isMicAuthorized && state.isSpeechAuthorized ? "checkmark.circle.fill" : "mic"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                    .padding(6)
                }

                GroupBox("Keyboard Shortcuts") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Smart Paste Shortcut", selection: Binding(
                            get: { state.config.hotkey.displayLabel },
                            set: { label in
                                state.config.hotkey = label == "⌘⇧V" ? .commandShiftV : .defaultSmartPaste
                                state.saveConfig()
                            }
                        )) {
                            Text("⌃⇧V (Recommended)").tag("⌃⇧V")
                            Text("⌘⇧V").tag("⌘⇧V")
                        }
                        Text("Quick Bar: \(state.config.askHotkey.displayLabel)  ·  Voice Typing: \(state.config.dictationHotkey.displayLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(6)
                }

                GroupBox("Folders & Sources") {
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
                            Button("Refresh Index") { state.reindexNow() }
                            Spacer()
                            Text(state.lastScanStatus).font(.caption).foregroundStyle(.secondary)
                        }
                        Divider()
                        Toggle("Search Apple Contacts (read-only)", isOn: Binding(
                            get: { state.config.enableContacts },
                            set: { state.toggleContacts($0) }
                        ))
                        Toggle("Search Apple Calendar events & flight PNRs (read-only)", isOn: Binding(
                            get: { state.config.enableCalendarRead },
                            set: { state.toggleCalendarRead($0) }
                        ))
                        Toggle("Remember recent clipboard items (skips password managers)", isOn: Binding(
                            get: { state.config.enableClipboardHistory },
                            set: { state.config.enableClipboardHistory = $0; state.saveConfig() }
                        ))
                        Toggle("Warn before pasting secrets (API keys, cards, IDs)", isOn: Binding(
                            get: { state.config.enablePrivacyGuard },
                            set: { state.config.enablePrivacyGuard = $0; state.saveConfig() }
                        ))
                        Toggle("Allow Voice Typing (\(state.config.dictationHotkey.displayLabel))", isOn: Binding(
                            get: { state.config.enableVoiceDictation },
                            set: { state.config.enableVoiceDictation = $0; state.saveConfig() }
                        ))
                        Toggle("Allow window & app control", isOn: Binding(
                            get: { state.config.enableAppControl },
                            set: { state.config.enableAppControl = $0; state.saveConfig() }
                        ))
                        Toggle("Read text from screen when apps hide it (skips password apps)", isOn: Binding(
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

                GroupBox("When Nearhand Acts") {
                    Picker("Safety Mode", selection: Binding(
                        get: { state.actingPolicy },
                        set: { state.setActingPolicy($0) }
                    )) {
                        ForEach(ComputerUseActingPolicy.allCases, id: \.self) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }
                    .padding(6)
                }

                // Tucked away neatly so everyday users aren't hit with jargon
                DisclosureGroup("Advanced — Local AI, MCP, Chrome Bridge & Activity Log", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 12) {
                        GroupBox("On-Device AI Brain") {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(state.activeBrainSummary).font(.caption).foregroundStyle(.secondary)
                                HStack {
                                    TextField("Optional Ollama/MLX URL (http://127.0.0.1:11434)", text: $llmEndpointDraft)
                                        .textFieldStyle(.roundedBorder)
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

                        GroupBox("Connect Claude Code / Cursor (MCP Server)") {
                            HStack {
                                Text(Self.mcpSnippet)
                                    .font(.caption2.monospaced())
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                                Spacer()
                                Button("Copy JSON") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(Self.mcpSnippet, forType: .string)
                                }
                            }
                            .padding(6)
                        }

                        GroupBox("External Local MCP Servers (Client Mode)") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(state.mcpServers) { srv in
                                    HStack {
                                        Text(srv.name).font(.caption.weight(.semibold))
                                        Text(srv.command).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                        Spacer()
                                        Button(role: .destructive) {
                                            state.removeMCPServer(id: srv.id)
                                        } label: { Image(systemName: "trash") }
                                        .buttonStyle(.borderless)
                                    }
                                }
                                HStack(spacing: 6) {
                                    TextField("Name", text: $mcpName).textFieldStyle(.roundedBorder)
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

                        GroupBox("Optional Local Chrome Extension Bridge (127.0.0.1)") {
                            VStack(alignment: .leading, spacing: 6) {
                                Toggle("Run local bridge on 127.0.0.1:\(state.config.localBridgePort)", isOn: Binding(
                                    get: { state.config.enableLocalBridge },
                                    set: { state.config.enableLocalBridge = $0; state.saveConfig() }
                                ))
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

                        GroupBox("Create Custom Workflow") {
                            HStack(spacing: 6) {
                                TextField("Name", text: $skillName).textFieldStyle(.roundedBorder)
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
                            .padding(6)
                        }

                        GroupBox("UI Tree Inspector") {
                            VStack(alignment: .leading, spacing: 6) {
                                Button("Inspect Frontmost Window UI Tree") { state.inspectActiveUITree() }
                                if !state.lastUITreePreview.isEmpty {
                                    Text(state.lastUITreePreview)
                                        .font(.caption2.monospaced())
                                        .lineLimit(10)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(6)
                        }

                        GroupBox("Recent Activity Log") {
                            VStack(alignment: .leading, spacing: 4) {
                                if state.auditEntries.isEmpty {
                                    Text("No actions logged yet.").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    ForEach(state.auditEntries.prefix(12)) { entry in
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
                    .padding(.top, 8)
                }
                .font(.subheadline.weight(.medium))
            }
            .padding(24)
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
