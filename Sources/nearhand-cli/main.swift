import Foundation
import NearhandCore

let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "help"

func flagValue(_ name: String) -> String? {
    guard let idx = args.firstIndex(of: name), args.indices.contains(idx + 1) else { return nil }
    return args[idx + 1]
}

switch command {
case "doctor":
    let config = NearhandConfig.load()
    let dbURL = NearhandConfig.defaultDatabaseURL
    let dbStatus: String
    if let store = try? SQLiteStore(url: dbURL) {
        dbStatus = "OK (\(store.count()) items at \(dbURL.path))"
    } else {
        dbStatus = "Not initialized yet"
    }
    print("Nearhand Doctor (Phases 1–4)")
    print("- macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
    print("- Accessibility trusted: \(ScreenContextReader.isAccessibilityTrusted)")
    print("- Shortcuts: Smart Paste \(config.hotkey.displayLabel) | Ask \(config.askHotkey.displayLabel) | Dictate \(config.dictationHotkey.displayLabel)")
    print("- Config: \(NearhandConfig.configFileURL.path)")
    print("- Database: \(dbStatus)")
    print("- Watched folders: \(config.watchedFolders.joined(separator: ", "))")
    print("- Local Chrome Bridge: \(config.enableLocalBridge ? "Enabled (127.0.0.1:\(config.localBridgePort))" : "Disabled")")
    if let endpoint = config.localBrainEndpoint, !endpoint.isEmpty {
        let valid = (try? LoopbackLLMBrain(endpointString: endpoint, model: config.localBrainModel)) != nil
        print("- Local LLM endpoint: \(endpoint) (loopback valid: \(valid))")
    } else {
        print("- Local LLM endpoint: Disabled (using instant local rules)")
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

default:
    print("""
    nearhand-cli — local utilities for Nearhand (Phases 1–4)

    Commands:
      doctor                              Check permissions, local DB, and config
      index [folder]                      Pre-index a folder (default ~/Downloads)
      query --title ... --field ...       Test Smart Paste ranking from the terminal
      ask "<query>"                       Search local memory or parse an action
      dictate-clean "<raw speech>"        Test offline filler & punctuation cleanup
      brief <transcript.txt>              Generate an offline meeting brief
      control "<command>"                 Dry-run App Control router & Safety Gate
      guard "<text>"                      Scan and redact secrets locally
    """)
}
