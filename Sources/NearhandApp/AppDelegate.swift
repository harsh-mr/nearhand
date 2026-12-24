import AppKit
import Combine
import Foundation
import NearhandCore
import SwiftUI

@MainActor
final class NearhandAppState: ObservableObject {
    @Published var config: NearhandConfig
    @Published var vaultEntries: [VaultEntry] = []
    @Published var indexedCount: Int = 0
    @Published var isAccessibilityTrusted: Bool = ScreenContextReader.isAccessibilityTrusted
    @Published var isContactsAuthorized: Bool = ContactsSource.isAuthorized
    @Published var lastScanStatus: String = "Ready"
    @Published var guardMessage: String?
    @Published var playgroundResult: String?

    let store: SQLiteStore
    let vault: PersonalVault
    let ranker: SuggestionRanker
    let folderWatcher: FolderWatcher
    let clipboardWatcher: ClipboardWatcher
    let contactsSource = ContactsSource()
    let contextReader = ScreenContextReader()
    let inserter = UniversalInserter()
    let biometricGate = BiometricGate()

    var onTriggerSmartPaste: (() -> Void)?
    var onSimulateContext: ((ScreenContextSnapshot) -> Void)?
    var onHotkeyChanged: ((HotkeyConfig) -> Void)?

    init() {
        let loadedConfig = NearhandConfig.load()
        self.config = loadedConfig
        let db = (try? SQLiteStore(url: NearhandConfig.defaultDatabaseURL)) ?? (try! SQLiteStore(inMemory: true))
        self.store = db
        self.vault = PersonalVault(fileURL: NearhandConfig.defaultVaultURL)
        self.ranker = SuggestionRanker(store: db, vault: vault)
        let folders = loadedConfig.watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        self.folderWatcher = FolderWatcher(store: db, folders: folders)
        self.clipboardWatcher = ClipboardWatcher(store: db)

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

        reloadVault()
        startWatchers()
    }

    func startWatchers() {
        folderWatcher.start()
        clipboardWatcher.start()
    }

    func reloadVault() {
        vaultEntries = (try? vault.load()) ?? []
        try? vault.syncMetadata(to: store)
        indexedCount = store.count()
    }

    func refreshPermissions() {
        isAccessibilityTrusted = ScreenContextReader.isAccessibilityTrusted
        isContactsAuthorized = ContactsSource.isAuthorized
    }

    func saveConfig() {
        try? config.save()
        clipboardWatcher.isEnabled = config.enableClipboardHistory
        clipboardWatcher.extraBlockedApps = config.blockedApps
        folderWatcher.folders = config.watchedFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        onHotkeyChanged?(config.hotkey)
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
            VaultEntry(
                label: "Home Address",
                category: .address,
                value: "42 Indiranagar 100ft Rd, Bengaluru, KA 560038",
                requiresTouchID: true
            ),
            VaultEntry(
                label: "Sample Resume (Demo)",
                category: .pinnedFile,
                value: "Harsh_Resume_Demo.pdf",
                filePath: nil,
                tags: ["resume", "cv", "document", "demo"],
                requiresTouchID: false
            ),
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
            requiresTouchID: false,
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
            requiresTouchID: false,
            extractedFields: ["vendor": "Uber", "amount": "₹485"]
        )
        try? store.upsert(pnrItem, searchableBody: "IndiGo flight PNR K9P4LM booking reference BLR DEL")
        try? store.upsert(invoiceItem, searchableBody: "Uber trip receipt invoice reimbursement ₹485 airport")

        vaultEntries = vault.allEntries()
        indexedCount = store.count()
        playgroundResult = "Added demo Home Address, IndiGo PNR (K9P4LM), Uber Invoice, and Resume tag."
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
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            self.setup()
        }
    }

    @MainActor
    private func setup() {
        state = NearhandAppState()
        overlayController = SuggestionOverlayController()

        state.onTriggerSmartPaste = { [weak self] in
            self?.triggerSmartPaste()
        }
        state.onSimulateContext = { [weak self] context in
            self?.presentSuggestions(for: context, dryRun: true)
        }
        state.onHotkeyChanged = { [weak self] newHotkey in
            self?.hotkeyMonitor?.updateConfig(newHotkey)
        }

        setupMenuBar()
        startHotkeyMonitor()
    }

    @MainActor
    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "sparkle.magnifyingglass", accessibilityDescription: "Nearhand")
        item.button?.toolTip = "Nearhand — Local Smart Paste"
        self.statusItem = item
        rebuildMenu()

        state.$indexedCount
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildMenu() }
            .store(in: &cancellables)
        state.$isAccessibilityTrusted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildMenu() }
            .store(in: &cancellables)
    }

    @MainActor
    private func rebuildMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()

        let smartPaste = NSMenuItem(
            title: "Smart Paste Now (\(state.config.hotkey.displayLabel))",
            action: #selector(handleSmartPasteClick),
            keyEquivalent: ""
        )
        smartPaste.target = self
        menu.addItem(smartPaste)

        let openItem = NSMenuItem(
            title: "Open Nearhand (Vault & Playground)…",
            action: #selector(handleOpenMainWindow),
            keyEquivalent: ","
        )
        openItem.target = self
        menu.addItem(openItem)

        let reindexItem = NSMenuItem(
            title: "Re-index Watched Folders",
            action: #selector(handleReindex),
            keyEquivalent: ""
        )
        reindexItem.target = self
        menu.addItem(reindexItem)

        menu.addItem(.separator())

        let statusText = state.isAccessibilityTrusted
            ? "\(state.indexedCount) local items indexed · Ready"
            : "\(state.indexedCount) items · Enable Accessibility"
        let infoItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        infoItem.isEnabled = false
        menu.addItem(infoItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Nearhand", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @MainActor
    private func startHotkeyMonitor() {
        hotkeyMonitor = GlobalHotkeyMonitor(config: state.config.hotkey) { [weak self] in
            Task { @MainActor in
                self?.triggerSmartPaste()
            }
        }
        _ = hotkeyMonitor?.start()
    }

    @objc private func handleSmartPasteClick() {
        Task { @MainActor in triggerSmartPaste() }
    }

    @objc private func handleOpenMainWindow() {
        Task { @MainActor in showMainWindow() }
    }

    @objc private func handleReindex() {
        Task { @MainActor in state.reindexNow() }
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }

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
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Nearhand — Local Mac Assistant"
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
    private func triggerSmartPaste() {
        let context = state.contextReader.capture(extraBlockedApps: state.config.blockedApps)
        presentSuggestions(for: context, dryRun: false)
    }

    @MainActor
    private func presentSuggestions(for context: ScreenContextSnapshot, dryRun: Bool) {
        if context.isBlockedApp || context.isSecureField {
            return
        }
        let (intent, suggestions) = state.ranker.suggest(for: context, limit: 3)
        overlayController.showSuggestions(
            intentBadge: intent.displayBadge,
            suggestions: suggestions,
            near: context.caretRect
        ) { [weak self] chosen in
            self?.handleSuggestionAccepted(chosen, context: context, dryRun: dryRun)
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
                    state.playgroundResult = "Inserted preview: \"\(text)\""
                case .fileURL(let url):
                    state.playgroundResult = "Would attach file: \(url.lastPathComponent)"
                }
            } else {
                state.inserter.insert(payload, context: context)
            }
        }
    }
}
