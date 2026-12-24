import Foundation

public struct UserPreferences: Codable, Equatable, Sendable {
    public var actingPolicy: ComputerUseActingPolicy
    public var approvedAppBundleIDs: [String]
    public var replyStyle: String
    public var receiptNamingFormat: String
    public var customNotes: [String]

    public init(
        actingPolicy: ComputerUseActingPolicy = .ask,
        approvedAppBundleIDs: [String] = [],
        replyStyle: String = "Concise, clear, plain English",
        receiptNamingFormat: String = "YYYY-MM-Vendor-Receipt",
        customNotes: [String] = []
    ) {
        self.actingPolicy = actingPolicy
        self.approvedAppBundleIDs = approvedAppBundleIDs
        self.replyStyle = replyStyle
        self.receiptNamingFormat = receiptNamingFormat
        self.customNotes = customNotes
    }
}

/// Persists user habits, reply style, and per-app Computer Use permissions locally (`0o600`).
public final class UserPreferencesStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var cached: UserPreferences?

    public static var defaultFileURL: URL {
        NearhandConfig.configDirectory.appendingPathComponent("preferences.json")
    }

    public init(fileURL: URL = UserPreferencesStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    public func load() -> UserPreferences {
        lock.withLock {
            if let cached { return cached }
            guard let data = try? Data(contentsOf: fileURL),
                  let decoded = try? JSONDecoder().decode(UserPreferences.self, from: data)
            else {
                let fresh = UserPreferences()
                cached = fresh
                return fresh
            }
            cached = decoded
            return decoded
        }
    }

    public func save(_ prefs: UserPreferences) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(prefs)
        try NearhandFileIO.writeAtomically(data, to: fileURL, mode: 0o600)
        lock.withLock { cached = prefs }
    }

    public func setActingPolicy(_ policy: ComputerUseActingPolicy) throws {
        var prefs = load()
        prefs.actingPolicy = policy
        try save(prefs)
    }

    public func approveApp(bundleID: String) throws {
        guard !bundleID.isEmpty else { return }
        var prefs = load()
        if !prefs.approvedAppBundleIDs.contains(where: { $0.lowercased() == bundleID.lowercased() }) {
            prefs.approvedAppBundleIDs.append(bundleID)
            try save(prefs)
        }
    }

    public func revokeApp(bundleID: String) throws {
        var prefs = load()
        prefs.approvedAppBundleIDs.removeAll { $0.lowercased() == bundleID.lowercased() }
        try save(prefs)
    }

    public func promptSummary() -> String {
        let p = load()
        var parts = [
            "Reply style: \(p.replyStyle)",
            "Receipt naming: \(p.receiptNamingFormat)",
            "Computer Use policy: \(p.actingPolicy.rawValue)",
        ]
        if !p.customNotes.isEmpty {
            parts.append("User preferences: " + p.customNotes.prefix(5).joined(separator: "; "))
        }
        return parts.joined(separator: " | ")
    }
}
