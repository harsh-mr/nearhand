import AppKit
import Combine
import Foundation
import NearhandCore
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case home
    case myInfo
    case meetings
    case automations
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .myInfo: return "My Info"
        case .meetings: return "Meetings & Voice"
        case .automations: return "Automations"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house.fill"
        case .myInfo: return "person.text.rectangle.fill"
        case .meetings: return "waveform.and.mic"
        case .automations: return "bolt.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

@MainActor
final class NearhandAppState: ObservableObject {
    @Published var selectedSection: SidebarSection = .home
    @Published var hotkeysActive: Bool = false
    @Published var sandboxText: String = ""
    @Published var config: NearhandConfig
    @Published var vaultEntries: [VaultEntry] = []
    @Published var indexedCount: Int = 0
    @Published var isAccessibilityTrusted: Bool = ScreenContextReader.isAccessibilityTrusted
    @Published var isContactsAuthorized: Bool = ContactsSource.isAuthorized
    @Published var isCalendarAuthorized: Bool = CalendarSource.isFullAccessAuthorized
    @Published var isSpeechAuthorized: Bool = LocalVoiceDictation.isSpeechAuthorized
    @Published var isMicAuthorized: Bool = LocalVoiceDictation.isMicrophoneAuthorized
    @Published var lastScanStatus: String = "Ready"
    @Published var guardMessage: String?
    @Published var playgroundResult: String?

    // Phase 2: Voice Dictation
    @Published var isDictating: Bool = false
    @Published var liveDictationText: String = ""
    @Published var voiceStatusMessage: String?

    // Phase 3: Meetings & Forms
    @Published var isRecordingMeeting: Bool = false
    @Published var liveMeetingTranscript: String = ""
    @Published var meetings: [MeetingSession] = []
    @Published var meetingStatusMessage: String?
    @Published var systemAudioWarning: String?
    @Published var activeFormPlan: FormFillPlan?
    @Published var formStatusMessage: String?

    // Phase 4: App Control
    @Published var pendingControlPlan: ControlPlan?
    @Published var controlStatusMessage: String?
    @Published var auditEntries: [ControlAuditEntry] = []

    // Phase 5: Full Local AI Agent
    @Published var agentGoal: String = ""
    @Published var agentSteps: [AgentStepRecord] = []
    @Published var agentStatus: AgentRunStatus = .idle
    @Published var activeBrainSummary: String = ""

    // Phase 6: Computer Use & Local Agent Ecosystem
    @Published var actingPolicy: ComputerUseActingPolicy = .ask
    @Published var skills: [NearhandSkill] = []
    @Published var proactiveSuggestions: [ProactiveSuggestion] = []
    @Published var lastUITreePreview: String = ""
    @Published var pendingOrganizeProposals: [FileMoveProposal] = []
    @Published var ecosystemStatusMessage: String?
    @Published var mcpServers: [MCPServerConfig] = []

    let store: SQLiteStore
    let vault: PersonalVault
    let ranker: SuggestionRanker
    let askEngine: AskEngine
    let folderWatcher: FolderWatcher
    let clipboardWatcher: ClipboardWatcher
    let contactsSource = ContactsSource()
    let calendarSource = CalendarSource()
    let contextReader = ScreenContextReader()
    let visionFallback = ScreenVisionFallback()
    let inserter = UniversalInserter()
    let biometricGate = BiometricGate()
    let voiceDictation = LocalVoiceDictation()
    let meetingRecorder = MeetingRecorder()
    let meetingStore = MeetingSessionStore()
    let liveFormFiller = LiveFormFiller()
    let controlEngine = AppControlEngine()
    let uiWalker = UITreeWalker()
    let computerHands: ComputerUseHands
    let fileOrganizer = FileOrganizerHand()
    let shortcutsHand = ShortcutsHand()
    let skillStore = SkillStore()
    let preferencesStore = UserPreferencesStore()
    let triggerEngine = ProactiveTriggerEngine()
    let mcpClientConfigStore = MCPClientConfigStore()
    var brain: UnifiedLocalBrain
    var agentTools: AgentToolRegistry
    var agentOrchestrator: AgentOrchestrator
    var localBridge: LocalBridgeServer?
    private var appActivationObserver: NSObjectProtocol?

    var onTriggerSmartPaste: (() -> Void)?
    var onTriggerAskBar: (() -> Void)?
    var onSimulateContext: ((ScreenContextSnapshot) -> Void)?
    var onHotkeysChanged: (() -> Void)?

    init() {
        let loadedConfig = NearhandConfig.load()
        self.config = loadedConfig
        let db = (try? SQLiteStore(url: NearhandConfig.defaultDatabaseURL)) ?? (try! SQLiteStore(inMemory: true))
        self.store = db
        let loadedVault = PersonalVault(fileURL: NearhandConfig.defaultVaultURL)
        self.vault = loadedVault
        self.ranker = SuggestionRanker(store: db, vault: loadedVault)
        self.askEngine = AskEngine(store: db, vault: loadedVault)
        let folders = loadedConfig.watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        self.folderWatcher = FolderWatcher(store: db, folders: folders)
        self.clipboardWatcher = ClipboardWatcher(store: db)
        self.computerHands = ComputerUseHands(auditLog: controlEngine.auditLog)
        let initialBrain = UnifiedLocalBrain(endpoint: loadedConfig.localBrainEndpoint, model: loadedConfig.localBrainModel)
        self.brain = initialBrain
        let initialTools = AgentToolRegistry(
            store: db,
            vault: loadedVault,
            controlEngine: controlEngine,
            visionFallback: visionFallback,
            meetingStore: meetingStore,
            uiWalker: uiWalker,
            computerHands: computerHands,
            fileOrganizer: fileOrganizer,
            shortcutsHand: shortcutsHand,
            skillStore: skillStore,
            preferencesStore: preferencesStore,
            mcpClientConfigStore: mcpClientConfigStore,
            config: loadedConfig
        )
        self.agentTools = initialTools
        self.agentOrchestrator = AgentOrchestrator(brain: initialBrain, tools: initialTools)
        self.activeBrainSummary = initialBrain.statusDescription()
        self.actingPolicy = preferencesStore.load().actingPolicy
        self.skills = skillStore.allSkills()
        self.mcpServers = mcpClientConfigStore.load()

        inserter.onInternalClipboardWrite = { [weak self] in
            self?.clipboardWatcher.markInternalChange()
        }
        clipboardWatcher.isEnabled = loadedConfig.enableClipboardHistory
        clipboardWatcher.extraBlockedApps = loadedConfig.blockedApps
        clipboardWatcher.onTextCopied = { [weak self] text, bundleID in
            Task { @MainActor in
                self?.checkCopiedTextForLeaks(text: text, bundleID: bundleID)
            }
        }

        folderWatcher.onScanCompleted = { [weak self] summary in
            Task { @MainActor in
                self?.indexedCount = self?.store.count() ?? 0
                self?.lastScanStatus = "Indexed \(summary.indexedItems) updates (\(summary.skippedUnchanged) unchanged)"
            }
        }

        voiceDictation.onPartialTranscript = { [weak self] text in
            Task { @MainActor in self?.liveDictationText = text }
        }
        voiceDictation.onFinalTranscript = { [weak self] text in
            Task { @MainActor in
                self?.isDictating = false
                self?.liveDictationText = text
                self?.insertDictatedText(text)
            }
        }
        voiceDictation.onError = { [weak self] msg in
            Task { @MainActor in
                self?.isDictating = false
                self?.voiceStatusMessage = msg
            }
        }

        meetingRecorder.onTranscriptUpdated = { [weak self] text in
            Task { @MainActor in self?.liveMeetingTranscript = text }
        }
        meetingRecorder.onWarning = { [weak self] msg in
            Task { @MainActor in
                self?.systemAudioWarning = msg
                self?.meetingStatusMessage = msg
            }
        }

        agentOrchestrator.onUpdate = { [weak self] status, steps in
            Task { @MainActor in
                self?.agentStatus = status
                self?.agentSteps = steps
                self?.auditEntries = self?.controlEngine.auditLog.recent(limit: 30) ?? []
            }
        }

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let bundle = app.bundleIdentifier ?? ""
            let name = app.localizedName ?? ""
            Task { @MainActor in
                self?.handleAppActivated(bundleID: bundle, appName: name)
            }
        }

        reloadVault()
        meetings = meetingStore.loadAll()
        auditEntries = controlEngine.auditLog.recent(limit: 30)
        startWatchers()
        configureLocalBridge()
    }

    func startWatchers() {
        folderWatcher.start()
        clipboardWatcher.start()
    }

    func configureLocalBridge() {
        localBridge?.stop()
        localBridge = nil
        guard config.enableLocalBridge else { return }
        let bridge = LocalBridgeServer(
            store: store,
            port: config.localBridgePort,
            authToken: config.localBridgeToken
        )
        bridge.onCaptureIndexed = { [weak self] count in
            Task { @MainActor in
                self?.indexedCount = self?.store.count() ?? 0
                self?.lastScanStatus = "Chrome Bridge indexed \(count) local item(s)"
            }
        }
        do {
            try bridge.start(bindHost: "127.0.0.1")
            localBridge = bridge
        } catch {
            lastScanStatus = error.localizedDescription
        }
    }

    func reloadVault() {
        vaultEntries = (try? vault.load()) ?? []
        try? vault.syncMetadata(to: store)
        indexedCount = store.count()
    }

    func refreshPermissions() {
        isAccessibilityTrusted = ScreenContextReader.isAccessibilityTrusted
        isContactsAuthorized = ContactsSource.isAuthorized
        isCalendarAuthorized = CalendarSource.isFullAccessAuthorized
        isSpeechAuthorized = LocalVoiceDictation.isSpeechAuthorized
        isMicAuthorized = LocalVoiceDictation.isMicrophoneAuthorized
    }

    func saveConfig() {
        try? config.save()
        clipboardWatcher.isEnabled = config.enableClipboardHistory
        clipboardWatcher.extraBlockedApps = config.blockedApps
        folderWatcher.folders = config.watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let updatedBrain = UnifiedLocalBrain(endpoint: config.localBrainEndpoint, model: config.localBrainModel)
        brain = updatedBrain
        let updatedTools = AgentToolRegistry(
            store: store,
            vault: vault,
            controlEngine: controlEngine,
            visionFallback: visionFallback,
            meetingStore: meetingStore,
            uiWalker: uiWalker,
            computerHands: computerHands,
            fileOrganizer: fileOrganizer,
            shortcutsHand: shortcutsHand,
            skillStore: skillStore,
            preferencesStore: preferencesStore,
            mcpClientConfigStore: mcpClientConfigStore,
            config: config
        )
        agentTools = updatedTools
        let updatedAgent = AgentOrchestrator(brain: updatedBrain, tools: updatedTools)
        updatedAgent.onUpdate = { [weak self] status, steps in
            Task { @MainActor in
                self?.agentStatus = status
                self?.agentSteps = steps
                self?.auditEntries = self?.controlEngine.auditLog.recent(limit: 30) ?? []
            }
        }
        agentOrchestrator = updatedAgent
        activeBrainSummary = updatedBrain.statusDescription()
        configureLocalBridge()
        onHotkeysChanged?()
    }

    func reindexNow() {
        lastScanStatus = "Scanning folders…"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let summary = self.folderWatcher.scanAll()
            Task { @MainActor in
                self.indexedCount = self.store.count()
                self.lastScanStatus = "Indexed \(summary.scannedFiles) files (\(summary.indexedItems) new items)"
            }
        }
    }

    // MARK: - Vault & Demo Data

    func addVaultEntry(label: String, category: VaultCategory, value: String, filePath: String? = nil, requiresTouchID: Bool) {
        let entry = VaultEntry(
            label: label,
            category: category,
            value: value,
            filePath: filePath,
            requiresTouchID: requiresTouchID
        )
        try? vault.upsert(entry)
        try? vault.syncMetadata(to: store)
        vaultEntries = vault.allEntries()
        indexedCount = store.count()
    }

    func deleteVaultEntry(id: String) {
        try? vault.delete(id: id)
        try? vault.syncMetadata(to: store)
        vaultEntries = vault.allEntries()
        indexedCount = store.count()
    }

    func seedSampleData() {
        let samples: [VaultEntry] = [
            VaultEntry(label: "Home Address", category: .address, value: "42 Indiranagar 100ft Rd, Bengaluru, KA 560038", requiresTouchID: true),
            VaultEntry(label: "Work Email", category: .contact, value: "harsh@example.com", tags: ["email", "contact", "work"], requiresTouchID: false),
            VaultEntry(label: "Mobile Phone", category: .contact, value: "+91 98765 43210", tags: ["phone", "mobile", "contact"], requiresTouchID: false),
            VaultEntry(label: "Sample Resume (Demo)", category: .pinnedFile, value: "Harsh_Resume_Demo.pdf", filePath: nil, tags: ["resume", "cv", "document", "demo"], requiresTouchID: false),
        ]
        for entry in samples {
            try? vault.upsert(entry)
        }
        try? vault.syncMetadata(to: store)

        let pnrItem = MemoryItem(
            id: "demo-indigo-pnr",
            kind: .travelPNR,
            title: "IndiGo Flight PNR (Demo)",
            value: "K9P4LM",
            subtitle: "IndiGo 6E-204 · BLR → DEL · Demo",
            source: .downloads,
            sourceLabel: "Demo · IndiGo_Ticket.pdf",
            tags: ["flight", "pnr", "indigo", "booking", "travel", "ticket"],
            extractedFields: ["pnr": "K9P4LM", "airline": "IndiGo"]
        )
        let invoiceItem = MemoryItem(
            id: "demo-uber-invoice",
            kind: .invoice,
            title: "Uber Trip Invoice (Demo)",
            value: "Uber_Airport_Receipt_Demo.pdf",
            subtitle: "₹485 · Demo receipt",
            source: .downloads,
            sourceLabel: "Demo · Uber_Airport_Receipt_Demo.pdf",
            tags: ["invoice", "receipt", "uber", "expense", "reimbursement"],
            extractedFields: ["vendor": "Uber", "amount": "₹485"]
        )
        try? store.upsert(pnrItem, searchableBody: "IndiGo flight PNR K9P4LM booking reference BLR DEL")
        try? store.upsert(invoiceItem, searchableBody: "Uber trip receipt invoice reimbursement ₹485 airport")

        vaultEntries = vault.allEntries()
        indexedCount = store.count()
        playgroundResult = "Seeded demo Home Address, Email, Phone, IndiGo PNR (K9P4LM), Uber Invoice, and Resume."
    }

    // MARK: - Phase 2: Voice Dictation & Optional Sources

    func toggleVoiceDictation() {
        guard config.enableVoiceDictation else {
            voiceStatusMessage = "Enable Voice Dictation in Sources & Privacy first."
            return
        }
        if isDictating {
            let final = voiceDictation.stop(emitFinal: false)
            isDictating = false
            liveDictationText = final
            insertDictatedText(final)
            return
        }
        Task { @MainActor in
            let granted = await LocalVoiceDictation.requestPermissions()
            refreshPermissions()
            guard granted else {
                voiceStatusMessage = VoiceDictationError.permissionDenied.localizedDescription
                return
            }
            do {
                try voiceDictation.start()
                isDictating = true
                voiceStatusMessage = "Listening offline on this Mac… Press \(config.dictationHotkey.displayLabel) again to paste."
            } catch {
                voiceStatusMessage = error.localizedDescription
            }
        }
    }

    private func insertDictatedText(_ text: String) {
        guard !text.isEmpty else { return }
        let context = contextReader.capture(extraBlockedApps: config.blockedApps)
        guard !context.isBlockedApp && !context.isSecureField else {
            voiceStatusMessage = "Skipped pasting dictation into protected or password field."
            return
        }
        inserter.insert(.text(text), context: context)
        voiceStatusMessage = "Inserted: \"\(String(text.prefix(80)))\""
    }

    func toggleContacts(_ enabled: Bool) {
        config.enableContacts = enabled
        saveConfig()
        guard enabled else {
            try? store.deleteBySource(.contacts)
            indexedCount = store.count()
            return
        }
        Task { @MainActor in
            let granted = await contactsSource.requestAccess()
            isContactsAuthorized = granted
            if granted {
                let imported = (try? contactsSource.sync(into: store)) ?? 0
                indexedCount = store.count()
                lastScanStatus = "Synced \(imported) Contact fields locally"
            } else {
                config.enableContacts = false
                saveConfig()
            }
        }
    }

    func toggleCalendarRead(_ enabled: Bool) {
        config.enableCalendarRead = enabled
        saveConfig()
        guard enabled else {
            try? store.deleteBySource(.calendar)
            indexedCount = store.count()
            return
        }
        Task { @MainActor in
            let granted = await calendarSource.requestReadAccess()
            isCalendarAuthorized = granted
            if granted {
                let imported = (try? calendarSource.sync(into: store)) ?? 0
                indexedCount = store.count()
                lastScanStatus = "Synced \(imported) Calendar events/PNRs locally"
            } else {
                config.enableCalendarRead = false
                saveConfig()
            }
        }
    }

    // MARK: - Phase 3: Offline Meetings & Multi-Field Forms

    func toggleMeetingRecording(title: String? = nil) {
        if isRecordingMeeting {
            let session = meetingRecorder.stopAndCreateSession(title: title)
            isRecordingMeeting = false
            try? meetingStore.save(session, indexInto: store)
            meetings = meetingStore.loadAll()
            indexedCount = store.count()
            meetingStatusMessage = "Saved '\(session.title)' with brief."
            return
        }
        Task { @MainActor in
            let granted = await LocalVoiceDictation.requestPermissions()
            refreshPermissions()
            guard granted else {
                meetingStatusMessage = VoiceDictationError.permissionDenied.localizedDescription
                return
            }
            do {
                liveMeetingTranscript = ""
                systemAudioWarning = nil
                try meetingRecorder.start(captureSystemAudio: config.enableSystemAudioCapture)
                isRecordingMeeting = true
                meetingStatusMessage = config.enableSystemAudioCapture
                    ? "Recording mic + remote call audio offline…"
                    : "Recording microphone offline on this Mac…"
            } catch {
                meetingStatusMessage = error.localizedDescription
            }
        }
    }

    func generateBriefFromPastedTranscript(title: String, transcript: String) {
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        meetingStatusMessage = "Generating brief locally (\(brain.name))…"
        Task { @MainActor in
            let brief = await MeetingBriefEngine.generateWithBrain(from: transcript, brain: brain)
            let session = MeetingSession(
                title: cleanedTitle.isEmpty ? "Offline Meeting Notes" : cleanedTitle,
                segments: [MeetingSegment(speaker: "Notes", text: transcript)],
                brief: brief
            )
            try? meetingStore.save(session, indexInto: store)
            meetings = meetingStore.loadAll()
            indexedCount = store.count()
            meetingStatusMessage = "Generated brief (\(brain.name)): \(brief.decisions.count) decisions, \(brief.actionItems.count) tasks, \(brief.scheduledEvents.count) events."
        }
    }

    func exportMeetingReminders(session: MeetingSession) {
        guard let brief = session.brief else { return }
        Task { @MainActor in
            do {
                let count = try await MeetingExporter.exportReminders(session: session, items: brief.actionItems)
                meetingStatusMessage = count == 0 ? "Nothing new to add to Reminders." : "Added \(count) task(s) to Apple Reminders."
            } catch {
                meetingStatusMessage = error.localizedDescription
            }
        }
    }

    func exportMeetingEvents(session: MeetingSession) {
        guard let brief = session.brief else { return }
        Task { @MainActor in
            do {
                let count = try await MeetingExporter.exportCalendarEvents(session: session, events: brief.scheduledEvents)
                meetingStatusMessage = count == 0 ? "No new dated events to add." : "Added \(count) event(s) to Apple Calendar."
            } catch {
                meetingStatusMessage = error.localizedDescription
            }
        }
    }

    func inspectActiveForm() {
        if let plan = liveFormFiller.inspectFrontmostForm(ranker: ranker), !plan.matches.isEmpty {
            activeFormPlan = plan
            formStatusMessage = "Found \(plan.matches.count) fillable field(s) in \(plan.appName) (skipped \(plan.skippedSecureCount) secure). Review before filling."
        } else {
            activeFormPlan = nil
            formStatusMessage = "No matching non-password fields detected in the active window."
        }
    }

    func buildDemoFormPlan() {
        let demoFields = [
            DiscoveredFormField(label: "Home Address", placeholder: "Enter shipping address"),
            DiscoveredFormField(label: "Email Address", placeholder: "you@example.com"),
            DiscoveredFormField(label: "Mobile Phone", placeholder: "+91 ..."),
            DiscoveredFormField(label: "Password", placeholder: "Secret", role: "AXSecureTextField", isSecure: true),
        ]
        activeFormPlan = FormPlanBuilder.buildPlan(
            appName: "Demo Checkout Form",
            bundleID: "com.apple.Safari",
            windowTitle: "Checkout & Delivery Details",
            fields: demoFields,
            ranker: ranker
        )
        formStatusMessage = "Preview ready — Nearhand skipped the Password field and will never click Submit."
    }

    func executeActiveFormPlan() {
        guard let plan = activeFormPlan else { return }
        Task { @MainActor in
            if plan.requiresTouchID {
                let ok = await biometricGate.authenticate(reason: "Unlock Vault entries to fill \(plan.appName)")
                guard ok else {
                    formStatusMessage = "Touch ID cancelled."
                    return
                }
            }
            let filled = liveFormFiller.executeApprovedPlan(plan, ranker: ranker)
            formStatusMessage = filled > 0
                ? "Filled \(filled) field(s). Review and click Submit yourself."
                : "Demo/offline plan verified (\(plan.matches.filter(\.isEnabled).count) field(s) matched; no live AX target)."
        }
    }

    // MARK: - Phase 4: Safe App Control

    func runControlCommand(_ raw: String, confirmed: Bool = false) {
        guard config.enableAppControl else {
            controlStatusMessage = "Enable Approved App Control in Sources & Privacy first."
            return
        }
        let context = contextReader.capture(extraBlockedApps: config.blockedApps)
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let menus = controlEngine.menuScanner.listCommands(pid: frontPID)
        let plan = controlEngine.plan(
            request: raw,
            targetBundleID: context.bundleID,
            isSecureField: context.isSecureField,
            extraBlockedApps: config.blockedApps,
            availableMenus: menus
        )
        switch plan.safety {
        case .confirm where !confirmed:
            pendingControlPlan = plan
            controlStatusMessage = "Approval needed: \(plan.action.summary)"
        default:
            pendingControlPlan = nil
            controlStatusMessage = controlEngine.execute(plan, userConfirmed: confirmed)
            auditEntries = controlEngine.auditLog.recent(limit: 30)
        }
    }

    func approvePendingControlPlan() {
        guard let plan = pendingControlPlan else { return }
        pendingControlPlan = nil
        controlStatusMessage = controlEngine.execute(plan, userConfirmed: true)
        auditEntries = controlEngine.auditLog.recent(limit: 30)
    }

    func cancelPendingControlPlan() {
        pendingControlPlan = nil
        controlStatusMessage = "Action cancelled."
    }

    // MARK: - Phase 5: Multi-Step Local AI Agent

    func runAgentGoal(_ goal: String) {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        agentGoal = trimmed
        agentStatus = .running
        agentSteps = []
        Task { @MainActor in
            let finalStatus = await agentOrchestrator.run(goal: trimmed)
            agentStatus = finalStatus
            agentSteps = agentOrchestrator.steps
            auditEntries = controlEngine.auditLog.recent(limit: 30)
        }
    }

    func approveAgentStep() {
        Task { @MainActor in
            let status = await agentOrchestrator.approvePendingStep()
            agentStatus = status
            agentSteps = agentOrchestrator.steps
            auditEntries = controlEngine.auditLog.recent(limit: 30)
        }
    }

    func denyAgentStep() {
        Task { @MainActor in
            let status = await agentOrchestrator.denyPendingStep()
            agentStatus = status
            agentSteps = agentOrchestrator.steps
            auditEntries = controlEngine.auditLog.recent(limit: 30)
        }
    }

    func stopAgent() {
        agentOrchestrator.cancel()
        agentStatus = .cancelled
        agentSteps = agentOrchestrator.steps
        auditEntries = controlEngine.auditLog.recent(limit: 30)
    }

    // MARK: - Phase 6: Computer Use & Local Agent Ecosystem

    func setActingPolicy(_ policy: ComputerUseActingPolicy) {
        actingPolicy = policy
        try? preferencesStore.setActingPolicy(policy)
        ecosystemStatusMessage = "Computer Use policy set to: \(policy.title)"
    }

    func inspectActiveUITree() {
        let state = uiWalker.captureFrontmost(extraBlockedApps: config.blockedApps)
        lastUITreePreview = state.compactDescription(maxElements: 40)
        ecosystemStatusMessage = state.isBlockedApp
            ? "Blocked protected app (\(state.bundleID))."
            : "Captured \(state.elements.count) UI elements from \(state.appName)."
    }

    func quickAddEssentials(address: String, email: String, phone: String) {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPhone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        var saved: [String] = []
        if !trimmedAddress.isEmpty {
            addVaultEntry(label: "Home Address", category: .address, value: trimmedAddress, requiresTouchID: true)
            saved.append("Home Address")
        }
        if !trimmedEmail.isEmpty {
            addVaultEntry(label: "Email Address", category: .contact, value: trimmedEmail, requiresTouchID: false)
            saved.append("Email")
        }
        if !trimmedPhone.isEmpty {
            addVaultEntry(label: "Phone Number", category: .contact, value: trimmedPhone, requiresTouchID: false)
            saved.append("Phone")
        }
        if !saved.isEmpty {
            playgroundResult = "Saved securely on your Mac: \(saved.joined(separator: ", "))."
        }
    }

    func runSkill(_ skill: NearhandSkill) {
        selectedSection = .home
        ecosystemStatusMessage = "Running '\(skill.name)'…"
        runAgentGoal(skill.triggerPhrase)
    }

    func addCustomSkill(name: String, trigger: String, tool: String, queryArg: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTrigger = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanTrigger.isEmpty else { return }
        var args: [String: String] = [:]
        if tool == "search_memory" && !queryArg.isEmpty { args["query"] = queryArg }
        if tool == "run_app_action" && !queryArg.isEmpty { args["command"] = queryArg }
        let skill = NearhandSkill(
            name: cleanName,
            summary: "Custom workflow calling \(tool)",
            category: "Custom",
            triggerPhrase: cleanTrigger,
            steps: [SkillStep(tool: tool, arguments: args, note: cleanName)],
            isBuiltIn: false
        )
        try? skillStore.save(skill)
        skills = skillStore.allSkills()
        ecosystemStatusMessage = "Saved custom skill '\(cleanName)'."
    }

    func previewOrganizeDownloads() {
        let path = config.watchedFolders.first ?? (NSHomeDirectory() + "/Downloads")
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let proposals = fileOrganizer.previewOrganize(folder: folder)
        pendingOrganizeProposals = proposals
        ecosystemStatusMessage = proposals.isEmpty
            ? "No loose files to sort in \(folder.lastPathComponent)."
            : "Preview ready: \(proposals.count) file(s) can be sorted into folders."
    }

    func applyOrganizeProposals() {
        guard !pendingOrganizeProposals.isEmpty else { return }
        do {
            let moved = try fileOrganizer.applyProposals(pendingOrganizeProposals, approved: true, auditLog: controlEngine.auditLog)
            pendingOrganizeProposals = []
            auditEntries = controlEngine.auditLog.recent(limit: 30)
            ecosystemStatusMessage = "Moved \(moved.count) file(s) safely. Tap Undo to restore."
        } catch {
            ecosystemStatusMessage = error.localizedDescription
        }
    }

    func undoLastOrganize() {
        let count = fileOrganizer.undoLastBatch(auditLog: controlEngine.auditLog)
        auditEntries = controlEngine.auditLog.recent(limit: 30)
        ecosystemStatusMessage = count > 0 ? "Restored \(count) file(s)." : "Nothing to undo."
    }

    func addMCPServer(name: String, command: String, argsText: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanCmd.isEmpty else { return }
        let parsedArgs = argsText.split(separator: " ").map(String.init)
        var list = mcpClientConfigStore.load()
        list.append(MCPServerConfig(name: cleanName, command: cleanCmd, arguments: parsedArgs, isEnabled: true))
        try? mcpClientConfigStore.save(list)
        mcpServers = list
        ecosystemStatusMessage = "Added local MCP server '\(cleanName)'."
    }

    func removeMCPServer(id: String) {
        var list = mcpClientConfigStore.load()
        list.removeAll { $0.id == id }
        try? mcpClientConfigStore.save(list)
        mcpServers = list
    }

    func handleProactiveSuggestion(_ suggestion: ProactiveSuggestion) {
        proactiveSuggestions.removeAll { $0.id == suggestion.id }
        if suggestion.goal == "start_meeting_notes" {
            selectedSection = .meetings
            toggleMeetingRecording()
        } else {
            selectedSection = .home
            runAgentGoal(suggestion.goal)
        }
    }

    func dismissProactiveSuggestion(id: String) {
        proactiveSuggestions.removeAll { $0.id == id }
    }

    private func handleAppActivated(bundleID: String, appName: String) {
        let hits = triggerEngine.evaluateAppActivated(bundleID: bundleID, appName: appName)
        guard !hits.isEmpty else { return }
        proactiveSuggestions = Array((hits + proactiveSuggestions).prefix(5))
    }

    private func checkCopiedTextForLeaks(text: String, bundleID: String) {
        guard config.enablePrivacyGuard else { return }
        let findings = SecretLeakGuard.scan(text, customSecrets: vault.sensitiveValuesForLeakGuard())
        guard !findings.isEmpty else {
            guardMessage = nil
            return
        }
        let labels = Array(Set(findings.map(\.label))).sorted().joined(separator: ", ")
        guardMessage = "Copied text contains sensitive data: \(labels). Nearhand will warn before pasting into external apps."
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var mainWindow: NSWindow?
    private var state: NearhandAppState!
    private var hotkeyMonitor: GlobalHotkeyMonitor?
    private var overlayController: SuggestionOverlayController!
    private var askBarController: AskBarController!
    private var accessibilityPollTimer: Timer?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            self.setup()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in
            self.showMainWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = nil
        WebAccessibilityWaker.shared.restoreAll()
    }

    @MainActor
    private func setup() {
        state = NearhandAppState()
        overlayController = SuggestionOverlayController()
        askBarController = AskBarController()

        state.onTriggerSmartPaste = { [weak self] in
            self?.triggerSmartPaste()
        }
        state.onTriggerAskBar = { [weak self] in
            self?.triggerAskBar()
        }
        state.onSimulateContext = { [weak self] context in
            self?.presentSuggestions(for: context, dryRun: true)
        }
        state.onHotkeysChanged = { [weak self] in
            self?.refreshHotkeys()
        }

        setupMenuBar()
        startHotkeyMonitor()
        startAccessibilityWatcher()
        showMainWindow()
    }

    @MainActor
    private func startAccessibilityWatcher() {
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let trusted = ScreenContextReader.isAccessibilityTrusted
                if self.state.isAccessibilityTrusted != trusted {
                    self.state.isAccessibilityTrusted = trusted
                }
                if trusted && self.hotkeyMonitor?.isRunning != true {
                    self.startHotkeyMonitor()
                    self.rebuildMenu()
                }
            }
        }
    }

    @MainActor
    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "sparkle.magnifyingglass", accessibilityDescription: "Nearhand")
        item.button?.toolTip = "Nearhand — Your Mac Assistant"
        self.statusItem = item
        rebuildMenu()

        state.$indexedCount.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.rebuildMenu() }.store(in: &cancellables)
        state.$isAccessibilityTrusted.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.rebuildMenu() }.store(in: &cancellables)
        state.$hotkeysActive.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.rebuildMenu() }.store(in: &cancellables)
        state.$isDictating.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.rebuildMenu() }.store(in: &cancellables)
        state.$isRecordingMeeting.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.rebuildMenu() }.store(in: &cancellables)
    }

    @MainActor
    private func rebuildMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()

        addMenuItem(menu, title: "Open Nearhand", action: #selector(handleOpenMainWindow), key: ",")
        menu.addItem(.separator())
        addMenuItem(menu, title: "Paste Without Copying (\(state.config.hotkey.displayLabel))", action: #selector(handleSmartPasteClick))
        addMenuItem(menu, title: "Quick Command Bar (\(state.config.askHotkey.displayLabel))", action: #selector(handleAskBarClick))
        addMenuItem(
            menu,
            title: state.isDictating ? "Stop Voice Typing (\(state.config.dictationHotkey.displayLabel))" : "Voice Typing (\(state.config.dictationHotkey.displayLabel))",
            action: #selector(handleDictationClick)
        )
        menu.addItem(.separator())
        addMenuItem(
            menu,
            title: state.isRecordingMeeting ? "Stop & Summarize Meeting" : "Record Meeting Notes",
            action: #selector(handleMeetingClick)
        )
        addMenuItem(menu, title: "Fill Active Form", action: #selector(handleFormInspectClick))
        menu.addItem(.separator())

        let statusText: String
        if !state.isAccessibilityTrusted {
            statusText = "Setup needed — Turn on Mac Access"
        } else if !state.hotkeysActive {
            statusText = "Shortcuts starting…"
        } else {
            statusText = "Ready · \(state.indexedCount) items saved"
        }
        let infoItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        infoItem.isEnabled = false
        menu.addItem(infoItem)

        menu.addItem(.separator())
        addMenuItem(menu, title: "Quit Nearhand", action: #selector(handleQuit), key: "q")

        statusItem.menu = menu
    }

    private func addMenuItem(_ menu: NSMenu, title: String, action: Selector, key: String = "") {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }

    @MainActor
    private func buildHotkeyBindings() -> [HotkeyBinding] {
        [
            HotkeyBinding(id: "smartPaste", config: state.config.hotkey) { [weak self] in
                Task { @MainActor in self?.triggerSmartPaste() }
            },
            HotkeyBinding(id: "askBar", config: state.config.askHotkey) { [weak self] in
                Task { @MainActor in self?.triggerAskBar() }
            },
            HotkeyBinding(id: "dictation", config: state.config.dictationHotkey) { [weak self] in
                Task { @MainActor in self?.state.toggleVoiceDictation() }
            },
        ]
    }

    @MainActor
    private func startHotkeyMonitor() {
        hotkeyMonitor = GlobalHotkeyMonitor(bindings: buildHotkeyBindings())
        state.hotkeysActive = hotkeyMonitor?.start() ?? false
    }

    @MainActor
    private func refreshHotkeys() {
        hotkeyMonitor?.setBindings(buildHotkeyBindings())
        if hotkeyMonitor?.isRunning != true && ScreenContextReader.isAccessibilityTrusted {
            startHotkeyMonitor()
        }
    }

    @objc private func handleSmartPasteClick() { Task { @MainActor in triggerSmartPaste() } }
    @objc private func handleAskBarClick() { Task { @MainActor in triggerAskBar() } }
    @objc private func handleDictationClick() { Task { @MainActor in state.toggleVoiceDictation() } }
    @objc private func handleMeetingClick() {
        Task { @MainActor in
            state.selectedSection = .meetings
            state.toggleMeetingRecording()
            showMainWindow()
        }
    }
    @objc private func handleFormInspectClick() {
        Task { @MainActor in
            state.selectedSection = .automations
            state.inspectActiveForm()
            showMainWindow()
        }
    }
    @objc private func handleOpenMainWindow() { Task { @MainActor in showMainWindow() } }
    @objc private func handleReindex() { Task { @MainActor in state.reindexNow() } }
    @objc private func handleQuit() { NSApp.terminate(nil) }

    @MainActor
    private func showMainWindow() {
        state.refreshPermissions()
        if let window = mainWindow {
            NSApp.setActivationPolicy(.regular)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = MainWindowView(state: state)
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Nearhand"
        window.minSize = NSSize(width: 820, height: 560)
        window.contentView = hosting
        window.center()
        window.delegate = self
        window.isReleasedWhenClosed = false
        self.mainWindow = window

        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === mainWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @MainActor
    private func triggerAskBar() {
        askBarController.toggle(
            engine: state.askEngine,
            onSelectResult: { [weak self] result in
                self?.handleAskSelection(result)
            },
            onRunAgentGoal: { [weak self] goal in
                guard let self else { return }
                self.state.selectedSection = .home
                self.state.runAgentGoal(goal)
                self.showMainWindow()
            }
        )
    }

    @MainActor
    private func handleAskSelection(_ result: AskResult) {
        switch result.kind {
        case .memoryItem(let item):
            let payload: InsertPayload = item.filePath.map { .fileURL(URL(fileURLWithPath: $0)) } ?? .text(item.value)
            let suggestion = Suggestion(
                item: item,
                displayTitle: item.title,
                displayValue: item.value,
                insertPayload: payload,
                reason: item.sourceLabel,
                score: 100,
                requiresTouchID: item.requiresTouchID
            )
            let context = state.contextReader.capture(extraBlockedApps: state.config.blockedApps)
            handleSuggestionAccepted(suggestion, context: context, dryRun: false)

        case .action(let action):
            switch action {
            case .fillActiveForm:
                state.inspectActiveForm()
                showMainWindow()
            case .startMeetingNotes, .stopMeetingNotes:
                state.toggleMeetingRecording()
            case .createReminder(let title, let when):
                Task { @MainActor in
                    do {
                        try await MeetingExporter.createQuickReminder(title: title, whenPhrase: when)
                        state.playgroundResult = "Added to Apple Reminders: \(title)"
                    } catch {
                        state.playgroundResult = error.localizedDescription
                    }
                }
            case .runAppControl(let cmd):
                state.runControlCommand(cmd)
                if state.pendingControlPlan != nil {
                    showMainWindow()
                }
            case .scanClipboardForLeaks:
                let text = NSPasteboard.general.string(forType: .string) ?? ""
                let findings = SecretLeakGuard.scan(text, customSecrets: state.vault.sensitiveValuesForLeakGuard())
                state.guardMessage = findings.isEmpty
                    ? "Clipboard looks clean."
                    : "Found \(findings.count) secret(s): \(findings.map(\.label).joined(separator: ", "))"
                showMainWindow()
            case .reindexFolders:
                state.reindexNow()
            }
        }
    }

    @MainActor
    private func triggerSmartPaste() {
        let context = state.contextReader.capture(extraBlockedApps: state.config.blockedApps)
        presentSuggestions(for: context, dryRun: false)
    }

    @MainActor
    private func presentSuggestions(for context: ScreenContextSnapshot, dryRun: Bool) {
        if context.isBlockedApp || context.isSecureField {
            return
        }
        Task { @MainActor in
            var enriched = context
            if !dryRun,
               state.config.enableScreenVisionFallback,
               enriched.surroundingTexts.count < 2,
               enriched.focusedLabel.isEmpty
            {
                let ocrLines = await state.visionFallback.captureTextFallback(extraBlocked: state.config.blockedApps)
                enriched.surroundingTexts.append(contentsOf: ocrLines.prefix(8))
            }
            let (intent, suggestions) = await state.ranker.suggestAsync(for: enriched, brain: state.brain, limit: 3)
            overlayController.showSuggestions(
                intentBadge: intent.displayBadge,
                suggestions: suggestions,
                near: enriched.caretRect
            ) { [weak self] chosen in
                self?.handleSuggestionAccepted(chosen, context: enriched, dryRun: dryRun)
            }
        }
    }

    @MainActor
    private func handleSuggestionAccepted(_ suggestion: Suggestion, context: ScreenContextSnapshot, dryRun: Bool) {
        Task { @MainActor in
            if suggestion.requiresTouchID && !dryRun {
                let allowed = await state.biometricGate.authenticate(
                    reason: "Unlock '\(suggestion.displayTitle)' to paste"
                )
                guard allowed else { return }
            }

            guard let payload = state.ranker.resolveApprovedPayload(for: suggestion) else { return }

            if case .text(let text) = payload,
               SecretLeakGuard.shouldWarn(bundleID: context.bundleID, windowTitle: context.windowTitle, config: state.config)
            {
                let findings = SecretLeakGuard.scan(text, customSecrets: state.vault.sensitiveValuesForLeakGuard())
                if !findings.isEmpty {
                    overlayController.showLeakWarning(
                        findings: findings,
                        originalText: text,
                        near: context.caretRect
                    ) { [weak self] choice in
                        guard let self else { return }
                        switch choice {
                        case .pasteRedacted:
                            let redacted = SecretLeakGuard.redact(text, findings: findings)
                            if dryRun {
                                self.state.playgroundResult = "Would paste redacted: \(redacted)"
                            } else {
                                self.state.inserter.insert(.text(redacted), context: context)
                            }
                        case .pasteOriginal:
                            if dryRun {
                                self.state.playgroundResult = "Would paste original: \(text)"
                            } else {
                                self.state.inserter.insert(.text(text), context: context)
                            }
                        case .cancel:
                            break
                        }
                    }
                    return
                }
            }

            if dryRun {
                switch payload {
                case .text(let text):
                    state.sandboxText = text
                    state.playgroundResult = "Pasted into the test box: \"\(text)\""
                case .fileURL(let url):
                    state.sandboxText = url.lastPathComponent
                    state.playgroundResult = "Would attach file: \(url.lastPathComponent)"
                }
            } else {
                state.inserter.insert(payload, context: context)
            }
        }
    }
}
