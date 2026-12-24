import Foundation
import NearhandCore

let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "help"

func flagValue(_ name: String) -> String? {
    guard let idx = args.firstIndex(of: name), args.indices.contains(idx + 1) else { return nil }
    return args[idx + 1]
}

func runAsync(_ body: @escaping @Sendable () async -> Void) {
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        await body()
        semaphore.signal()
    }
    semaphore.wait()
}

switch command {
case "doctor":
    let config = NearhandConfig.load()
    let dbURL = NearhandConfig.defaultDatabaseURL
    let brain = UnifiedLocalBrain(endpoint: config.localBrainEndpoint, model: config.localBrainModel)
    let dbStatus: String
    if let store = try? SQLiteStore(url: dbURL) {
        dbStatus = "OK (\(store.count()) items at \(dbURL.path))"
    } else {
        dbStatus = "Not initialized yet"
    }
    let systemAudioReady: Bool
    if #available(macOS 14.2, *) {
        systemAudioReady = true
    } else {
        systemAudioReady = false
    }
    print("Nearhand Doctor (v0.3 · Full Local AI Agent)")
    print("- macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
    print("- Accessibility trusted: \(ScreenContextReader.isAccessibilityTrusted)")
    print("- Screen Recording permission: \(ScreenVisionFallback.hasScreenRecordingPermission)")
    print("- System Audio Tap supported (macOS 14.2+): \(systemAudioReady)")
    print("- Active AI Brain: \(brain.statusDescription())")
    print("- Shortcuts: Smart Paste \(config.hotkey.displayLabel) | Ask \(config.askHotkey.displayLabel) | Dictate \(config.dictationHotkey.displayLabel)")
    print("- Config: \(NearhandConfig.configFileURL.path)")
    print("- Database: \(dbStatus)")
    print("- Watched folders: \(config.watchedFolders.joined(separator: ", "))")
    print("- Local Chrome Bridge: \(config.enableLocalBridge ? "Enabled (127.0.0.1:\(config.localBridgePort))" : "Disabled")")
    if let endpoint = config.localBrainEndpoint, !endpoint.isEmpty {
        let valid = (try? LoopbackLLMBrain(endpointString: endpoint, model: config.localBrainModel)) != nil
        print("- Local LLM endpoint: \(endpoint) (loopback valid: \(valid))")
    } else {
        print("- Local LLM endpoint: Not configured (Apple FoundationModels / instant rules active)")
    }

case "index":
    let config = NearhandConfig.load()
    let folderPath = args.count >= 2 ? args[1] : (config.watchedFolders.first ?? NSHomeDirectory() + "/Downloads")
    let folderURL = URL(fileURLWithPath: (folderPath as NSString).expandingTildeInPath, isDirectory: true)
    do {
        let store = try SQLiteStore(url: NearhandConfig.defaultDatabaseURL)
        let watcher = FolderWatcher(store: store, folders: [folderURL])
        let summary = watcher.scanAll()
        print("Scanned \(summary.scannedFiles) files -> indexed \(summary.indexedItems) items (\(summary.skippedUnchanged) unchanged).")
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "query":
    let title = flagValue("--title") ?? ""
    let field = flagValue("--field") ?? ""
    let url = flagValue("--url")
    let chat = flagValue("--chat")
    let context = ScreenContextSnapshot(
        windowTitle: title,
        urlString: url,
        focusedLabel: field,
        surroundingTexts: chat.map { [$0] } ?? []
    )
    do {
        let store = try SQLiteStore(url: NearhandConfig.defaultDatabaseURL)
        let vault = PersonalVault(fileURL: NearhandConfig.defaultVaultURL)
        let ranker = SuggestionRanker(store: store, vault: vault)
        let (intent, suggestions) = ranker.suggest(for: context, limit: 3)
        print("Intent: \(intent.displayBadge)")
        if suggestions.isEmpty {
            print("No matching suggestions.")
        } else {
            for (idx, item) in suggestions.enumerated() {
                print("\(idx + 1). \(item.displayTitle) — \(item.displayValue) [\(item.reason)]")
            }
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "semantic":
    let query = args.dropFirst().joined(separator: " ")
    do {
        let store = try SQLiteStore(url: NearhandConfig.defaultDatabaseURL)
        let hits = try store.hybridSearch(query: query, limit: 8)
        if hits.isEmpty {
            print("No hybrid semantic matches for '\(query)'.")
        } else {
            for (idx, item) in hits.enumerated() {
                let preview = item.requiresTouchID ? PersonalVault.lockedPlaceholder : String(item.value.prefix(120))
                print("\(idx + 1). [\(item.kind.rawValue)] \(item.title) — \(preview)")
            }
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "ask":
    let query = args.dropFirst().joined(separator: " ")
    do {
        let store = try SQLiteStore(url: NearhandConfig.defaultDatabaseURL)
        let vault = PersonalVault(fileURL: NearhandConfig.defaultVaultURL)
        let ask = AskEngine(store: store, vault: vault)
        let results = ask.search(query: query, limit: 6)
        for (idx, res) in results.enumerated() {
            print("\(idx + 1). [\(res.badge)] \(res.title) — \(res.subtitle)")
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "agent":
    let goal = args.dropFirst().joined(separator: " ")
    guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        fputs("Usage: nearhand-cli agent \"<goal>\"\n", stderr)
        exit(1)
    }
    do {
        let config = NearhandConfig.load()
        let store = try SQLiteStore(url: NearhandConfig.defaultDatabaseURL)
        let vault = PersonalVault(fileURL: NearhandConfig.defaultVaultURL)
        let brain = UnifiedLocalBrain(endpoint: config.localBrainEndpoint, model: config.localBrainModel)
        let tools = AgentToolRegistry(store: store, vault: vault, config: config)
        let orchestrator = AgentOrchestrator(brain: brain, tools: tools)
        print("Agent Brain: \(brain.name)")
        runAsync {
            let finalStatus = await orchestrator.run(goal: goal)
            for step in orchestrator.steps {
                print("Step \(step.stepNumber) [\(step.status.rawValue)] \(step.tool): \(step.observation)")
            }
            print("Status: \(finalStatus.label)")
            if case .completed(let summary) = finalStatus {
                print("Result: \(summary)")
            }
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "mcp":
    let allowActions = args.contains("--allow-actions")
    do {
        let config = NearhandConfig.load()
        let store = try SQLiteStore(url: NearhandConfig.defaultDatabaseURL)
        let vault = PersonalVault(fileURL: NearhandConfig.defaultVaultURL)
        let server = NearhandMCPServer(store: store, vault: vault, config: config, allowActions: allowActions)
        runAsync {
            await server.runStdioLoop()
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

case "dictate-clean":
    let raw = args.dropFirst().joined(separator: " ")
    print(DictationFormatter.clean(raw))

case "brief":
    guard args.count >= 2 else {
        fputs("Usage: nearhand-cli brief <transcript-file>\n", stderr)
        exit(1)
    }
    let path = (args[1] as NSString).expandingTildeInPath
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        fputs("Could not read file: \(path)\n", stderr)
        exit(1)
    }
    let brief = MeetingBriefEngine.generate(from: text)
    print("Summary: \(brief.summary)")
    print("Decisions (\(brief.decisions.count)): \(brief.decisions.joined(separator: " | "))")
    print("Open Questions (\(brief.openQuestions.count)): \(brief.openQuestions.joined(separator: " | "))")
    print("Action Items (\(brief.actionItems.count)):")
    for item in brief.actionItems {
        print("  - \(item.text)\(item.owner.map { " [\($0)]" } ?? "")\(item.duePhrase.map { " (\($0))" } ?? "")")
    }
    print("Scheduled Events (\(brief.scheduledEvents.count)):")
    for evt in brief.scheduledEvents {
        print("  - \(evt.title) (\(evt.whenPhrase))")
    }

case "control":
    let cmd = args.dropFirst().joined(separator: " ")
    let engine = AppControlEngine()
    let plan = engine.plan(request: cmd)
    print("Action: \(plan.action.summary)")
    switch plan.safety {
    case .allow:
        print("Safety Gate: ALLOW")
    case .confirm(let reason):
        print("Safety Gate: CONFIRM (\(reason))")
    case .deny(let reason):
        print("Safety Gate: DENY (\(reason))")
    }

case "guard":
    guard args.count >= 2 else {
        fputs("Usage: nearhand-cli guard \"<text>\"\n", stderr)
        exit(1)
    }
    let text = args.dropFirst().joined(separator: " ")
    let findings = SecretLeakGuard.scan(text)
    if findings.isEmpty {
        print("Clean — no secrets detected.")
    } else {
        print("Findings (\(findings.count)):")
        for f in findings {
            print("- \(f.label): \(f.maskedPreview)")
        }
        print("Redacted: \(SecretLeakGuard.redact(text, findings: findings))")
    }

case "ui-tree":
    let config = NearhandConfig.load()
    let state = UITreeWalker().captureFrontmost(extraBlockedApps: config.blockedApps)
    print(state.compactDescription(maxElements: 60))

case "skills":
    let skills = SkillStore().allSkills()
    print("Nearhand Skills (\(skills.count)):")
    for s in skills {
        let kind = s.isBuiltIn ? "built-in" : "custom"
        print("- [\(s.category) · \(kind)] \(s.name) — \(s.summary) (trigger: \"\(s.triggerPhrase)\")")
    }

case "organize":
    let config = NearhandConfig.load()
    let targetPath = args.count >= 2
        ? (args[1] as NSString).expandingTildeInPath
        : (config.watchedFolders.first ?? NSHomeDirectory() + "/Downloads")
    let folderURL = URL(fileURLWithPath: targetPath, isDirectory: true)
    let proposals = FileOrganizerHand().previewOrganize(folder: folderURL)
    if proposals.isEmpty {
        print("No loose files to organize in \(folderURL.path).")
    } else {
        print("Dry-run organize preview (\(proposals.count) file(s)) in \(folderURL.lastPathComponent):")
        for p in proposals {
            print("- \(URL(fileURLWithPath: p.sourcePath).lastPathComponent) -> \(p.category)/ (\(p.reason))")
        }
    }

default:
    print("""
    nearhand-cli — local utilities for Nearhand (v0.4 · Full Computer Use & Local Agent Ecosystem)

    Commands:
      doctor                              Check permissions, AI brain, Computer Use policy, and config
      index [folder]                      Pre-index a folder (default ~/Downloads)
      query --title ... --field ...       Test Smart Paste ranking from the terminal
      semantic "<query>"                  Run hybrid keyword + semantic vector search
      ask "<query>"                       Search local memory or parse an action
      agent "<goal>"                      Run the multi-step local AI agent loop
      ui-tree                             Inspect clickable UI elements in the frontmost app
      skills                              List built-in and custom workflow skills
      organize [folder]                   Dry-run preview sorting loose Downloads into folders
      mcp [--allow-actions]               Start zero-leak JSON-RPC 2.0 MCP server (9 tools) over stdio
      dictate-clean "<raw speech>"        Test offline filler & punctuation cleanup
      brief <transcript.txt>              Generate an offline meeting brief
      control "<command>"                 Dry-run App Control router & Safety Gate
      guard "<text>"                      Scan and redact secrets locally
    """)
}
