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
    print("Nearhand Doctor")
    print("- macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
    print("- Accessibility trusted: \(ScreenContextReader.isAccessibilityTrusted)")
    print("- Hotkey: \(config.hotkey.displayLabel)")
    print("- Config: \(NearhandConfig.configFileURL.path)")
    print("- Database: \(dbStatus)")
    print("- Watched folders: \(config.watchedFolders.joined(separator: ", "))")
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
    nearhand-cli — local utilities for Nearhand (Paste without copying)

    Commands:
      doctor                              Check permissions, local DB, and config
      index [folder]                      Pre-index a folder (default ~/Downloads)
      query --title ... --field ...       Test Smart Paste ranking from the terminal
            [--url ...] [--chat ...]
      guard "<text>"                      Scan and redact secrets locally
    """)
}
