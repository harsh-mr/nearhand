import AppKit
import NearhandCore
import SwiftUI

struct MainWindowView: View {
    @ObservedObject var state: NearhandAppState

    var body: some View {
        TabView {
            PlaygroundTab(state: state)
                .tabItem { Label("Try It", systemImage: "sparkles") }

            VaultTab(state: state)
                .tabItem { Label("Vault", systemImage: "lock.shield") }

            SourcesTab(state: state)
                .tabItem { Label("Sources & Modules", systemImage: "slider.horizontal.3") }
        }
        .padding(16)
        .frame(minWidth: 700, minHeight: 500)
    }
}

private struct PlaygroundTab: View {
    @ObservedObject var state: NearhandAppState
    @State private var leakTestInput: String = "OPENAI_API_KEY=sk-proj-1234567890abcdefghijklmnop"
    @State private var leakTestOutput: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Paste without copying")
                            .font(.title2.weight(.semibold))
                        Text("Press \(state.config.hotkey.displayLabel) in any app. Nearhand checks your local Mac only and asks before inserting.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Seed Sample Data") {
                        state.seedSampleData()
                    }
                }

                if let msg = state.playgroundResult {
                    Text(msg)
                        .font(.caption)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
                }

                GroupBox("Simulate Smart Paste Popups") {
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

                GroupBox("Secret-Leak Guard Tester") {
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
                                Text(warning)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        if !leakTestOutput.isEmpty {
                            Text(leakTestOutput)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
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
            Button("Test Smart Paste") {
                state.onSimulateContext?(context)
            }
        }
    }
}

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

                TextField("Label (e.g. Home Address)", text: $label)
                    .textFieldStyle(.roundedBorder)
                TextField("Value", text: $value)
                    .textFieldStyle(.roundedBorder)
                Toggle("Touch ID", isOn: $requiresTouchID)
                    .toggleStyle(.checkbox)
                Button("Add") {
                    guard !label.isEmpty, !value.isEmpty else { return }
                    state.addVaultEntry(
                        label: label,
                        category: category,
                        value: value,
                        requiresTouchID: requiresTouchID
                    )
                    label = ""
                    value = ""
                }
                .disabled(label.isEmpty || value.isEmpty)
            }

            HStack {
                Button("Pin Document File (Resume, ID Scan)…") {
                    pickPinnedFile()
                }
                Spacer()
                Text("\(state.vaultEntries.count) vault entries")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            List {
                ForEach(state.vaultEntries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(entry.label).font(.subheadline.weight(.medium))
                                if entry.requiresTouchID {
                                    Image(systemName: "touchid")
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

private struct SourcesTab: View {
    @ObservedObject var state: NearhandAppState
    @State private var llmEndpointDraft: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Permissions & Shortcut") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(
                                state.isAccessibilityTrusted ? "Accessibility enabled" : "Accessibility needed for ⌃⇧V",
                                systemImage: state.isAccessibilityTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(state.isAccessibilityTrusted ? .green : .orange)
                            Spacer()
                            Button("Request Access") {
                                ScreenContextReader.promptForAccessibility()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                    state.refreshPermissions()
                                }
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
                        Toggle("Keep recent clipboard history (skips password managers)", isOn: Binding(
                            get: { state.config.enableClipboardHistory },
                            set: {
                                state.config.enableClipboardHistory = $0
                                state.saveConfig()
                            }
                        ))
                        Toggle("Warn before pasting secrets (Secret-Leak Guard)", isOn: Binding(
                            get: { state.config.enablePrivacyGuard },
                            set: {
                                state.config.enablePrivacyGuard = $0
                                state.saveConfig()
                            }
                        ))
                    }
                    .padding(6)
                }

                GroupBox("Optional Local Model (Loopback Only)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Defaults to instant zero-download local rules. Optionally point to local MLX/Ollama on 127.0.0.1.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            TextField("http://127.0.0.1:11434", text: $llmEndpointDraft)
                                .textFieldStyle(.roundedBorder)
                            Button("Save") {
                                let trimmed = llmEndpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                state.config.localBrainEndpoint = trimmed.isEmpty ? nil : trimmed
                                state.saveConfig()
                            }
                        }
                    }
                    .padding(6)
                    .onAppear {
                        llmEndpointDraft = state.config.localBrainEndpoint ?? ""
                    }
                }

                GroupBox("Ecosystem Modules (1 Core → Plug-in Modules)") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(NearhandModule.allCases) { module in
                            HStack(alignment: .top) {
                                Image(systemName: module.isAvailableInCurrentPhase ? "checkmark.seal.fill" : "circle.dashed")
                                    .foregroundStyle(module.isAvailableInCurrentPhase ? .green : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(module.title).font(.subheadline.weight(.medium))
                                        Text(module.phaseLabel)
                                            .font(.caption2)
                                            .foregroundStyle(module.isAvailableInCurrentPhase ? .green : .secondary)
                                    }
                                    Text(module.summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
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
