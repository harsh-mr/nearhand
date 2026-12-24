import Foundation

public enum WindowTileLayout: String, Codable, CaseIterable, Equatable, Sendable {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case maximize
    case center

    public var displayName: String {
        switch self {
        case .leftHalf: return "Tile Left Half"
        case .rightHalf: return "Tile Right Half"
        case .topHalf: return "Tile Top Half"
        case .bottomHalf: return "Tile Bottom Half"
        case .maximize: return "Maximize Window"
        case .center: return "Center Window"
        }
    }

    public func targetFrame(in visibleFrame: CGRect) -> CGRect {
        let halfW = floor(visibleFrame.width / 2)
        let halfH = floor(visibleFrame.height / 2)
        switch self {
        case .leftHalf:
            return CGRect(x: visibleFrame.minX, y: visibleFrame.minY, width: halfW, height: visibleFrame.height)
        case .rightHalf:
            return CGRect(x: visibleFrame.minX + halfW, y: visibleFrame.minY, width: visibleFrame.width - halfW, height: visibleFrame.height)
        case .topHalf:
            return CGRect(x: visibleFrame.minX, y: visibleFrame.minY, width: visibleFrame.width, height: halfH)
        case .bottomHalf:
            return CGRect(x: visibleFrame.minX, y: visibleFrame.minY + halfH, width: visibleFrame.width, height: visibleFrame.height - halfH)
        case .maximize:
            return visibleFrame
        case .center:
            let w = floor(visibleFrame.width * 0.72)
            let h = floor(visibleFrame.height * 0.78)
            return CGRect(
                x: visibleFrame.minX + floor((visibleFrame.width - w) / 2),
                y: visibleFrame.minY + floor((visibleFrame.height - h) / 2),
                width: w,
                height: h
            )
        }
    }
}

public enum ShortcutAction: String, Codable, Equatable, Sendable {
    case undo
    case copy
    case paste
    case find
    case newTab
    case closeTab
    case quitApp

    public var displayName: String {
        switch self {
        case .undo: return "Undo (⌘Z)"
        case .copy: return "Copy (⌘C)"
        case .paste: return "Paste (⌘V)"
        case .find: return "Find (⌘F)"
        case .newTab: return "New Tab (⌘T)"
        case .closeTab: return "Close Tab (⌘W)"
        case .quitApp: return "Quit App (⌘Q)"
        }
    }
}

public enum ScrollDirection: String, Codable, Equatable, Sendable {
    case up
    case down
}

public enum ControlAction: Equatable, Sendable {
    case tileWindow(WindowTileLayout)
    case openApp(String)
    case pressShortcut(ShortcutAction)
    case pressMenuCommand(menuPath: [String], title: String)
    case scroll(ScrollDirection)
    case unknown(String)

    public var summary: String {
        switch self {
        case .tileWindow(let layout): return layout.displayName
        case .openApp(let name): return "Open \(name)"
        case .pressShortcut(let shortcut): return shortcut.displayName
        case .pressMenuCommand(let path, let title):
            return (path + [title]).joined(separator: " › ")
        case .scroll(let dir): return dir == .down ? "Scroll Down" : "Scroll Up"
        case .unknown(let raw): return raw
        }
    }
}

public enum SafetyDecision: Equatable, Sendable {
    case allow
    case confirm(reason: String)
    case deny(reason: String)
}

/// Deterministic safety gate strictly outside any LLM.
/// Enforces blocked apps, secure-field protection, destructive command blocks, and mandatory human confirmation.
public enum ControlSafetyGate {
    private static let destructiveTerms = [
        "rm -rf", "sudo ", "mkfs", "dd if=", "git push --force", "git reset --hard",
        "drop table", "chmod 777", "empty trash", "erase disk", "format drive",
    ]

    private static let sensitiveTargetLabels = [
        "send", "submit", "delete", "remove", "trash", "pay", "purchase",
        "checkout", "publish", "post", "approve", "merge", "sign out",
        "log out", "quit", "revoke", "erase", "format", "wipe", "transfer",
    ]

    private static let blockedAppNames = [
        "1password", "bitwarden", "passwords", "keychain access",
        "dashlane", "keepassxc", "system settings", "system preferences",
    ]

    public static func evaluate(
        action: ControlAction,
        rawRequest: String,
        targetBundleID: String = "",
        isSecureField: Bool = false,
        extraBlockedApps: [String] = []
    ) -> SafetyDecision {
        let lowerRaw = rawRequest.lowercased()

        // 1. Hard-deny blocked apps & secure fields
        if !targetBundleID.isEmpty && PrivacyPolicy.isBlockedApp(targetBundleID, extraBlocked: extraBlockedApps) {
            return .deny(reason: "Blocked protected app (\(targetBundleID)).")
        }
        if isSecureField {
            return .deny(reason: "Blocked while focused inside a password field.")
        }
        if let hit = destructiveTerms.first(where: { lowerRaw.contains($0) }) {
            return .deny(reason: "Blocked destructive command ('\(hit)').")
        }

        switch action {
        case .openApp(let name):
            if blockedAppNames.contains(where: { name.lowercased().contains($0) }) {
                return .deny(reason: "Blocked launching protected app '\(name)'.")
            }
            return .allow

        case .pressShortcut(let shortcut):
            switch shortcut {
            case .quitApp, .closeTab:
                return .confirm(reason: "Closing or quitting requires click approval.")
            case .undo, .copy, .paste, .find, .newTab:
                return .allow
            }

        case .pressMenuCommand(_, let title):
            let lowerTitle = title.lowercased()
            if let hit = sensitiveTargetLabels.first(where: { lowerTitle.contains($0) }) {
                return .confirm(reason: "Sensitive menu command ('\(hit)') requires explicit approval.")
            }
            return .confirm(reason: "Confirm menu command before running.")

        case .tileWindow, .scroll:
            return .allow

        case .unknown:
            return .deny(reason: "Could not match a safe local command.")
        }
    }
}

// MARK: - Local JSONL Audit Log

public struct ControlAuditEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var timestamp: Date
    public var request: String
    public var actionSummary: String
    public var targetApp: String
    public var outcome: String

    public init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        request: String,
        actionSummary: String,
        targetApp: String,
        outcome: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.request = request
        self.actionSummary = actionSummary
        self.targetApp = targetApp
        self.outcome = outcome
    }
}

public final class ControlAuditLog: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = NearhandConfig.defaultAuditLogURL) {
        self.fileURL = fileURL
    }

    public func record(_ entry: ControlAuditEntry) {
        lock.lock()
        defer { lock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entry),
              let line = String(data: data, encoding: .utf8)
        else { return }
        try? NearhandFileIO.appendLine(line, to: fileURL, mode: 0o600)
    }

    public func recent(limit: Int = 30) -> [ControlAuditEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = text.split(whereSeparator: \.isNewline).suffix(limit)
        return lines.reversed().compactMap { line in
            try? decoder.decode(ControlAuditEntry.self, from: Data(line.utf8))
        }
    }
}
