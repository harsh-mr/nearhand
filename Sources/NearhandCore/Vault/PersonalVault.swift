import CryptoKit
import Foundation
import LocalAuthentication
import Security

public enum VaultCategory: String, Codable, CaseIterable, Equatable, Sendable {
    case address
    case identity
    case bank
    case contact
    case snippet
    case pinnedFile

    public var displayName: String {
        switch self {
        case .address: return "Address"
        case .identity: return "ID / Passport / PAN"
        case .bank: return "Bank / UPI"
        case .contact: return "Email / Phone"
        case .snippet: return "Snippet"
        case .pinnedFile: return "Pinned File"
        }
    }

    public var defaultMemoryKind: MemoryKind {
        switch self {
        case .address, .identity, .bank: return .personalFact
        case .contact: return .contact
        case .snippet: return .snippet
        case .pinnedFile: return .document
        }
    }

    public var defaultTags: [String] {
        switch self {
        case .address: return ["address", "home", "shipping", "billing", "personal"]
        case .identity: return ["id", "identity", "passport", "pan", "ssn", "aadhaar", "personal"]
        case .bank: return ["bank", "payment", "upi", "ifsc", "account", "iban"]
        case .contact: return ["contact", "email", "phone", "mobile"]
        case .snippet: return ["snippet", "note"]
        case .pinnedFile: return ["document", "file", "attachment", "pinned"]
        }
    }
}

public struct VaultEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var category: VaultCategory
    public var value: String
    public var filePath: String?
    public var tags: [String]
    public var requiresTouchID: Bool
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        label: String,
        category: VaultCategory,
        value: String,
        filePath: String? = nil,
        tags: [String] = [],
        requiresTouchID: Bool = true,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.label = label
        self.category = category
        self.value = value
        self.filePath = filePath
        self.tags = tags.isEmpty ? category.defaultTags : tags
        self.requiresTouchID = requiresTouchID
        self.updatedAt = updatedAt
    }
}

// MARK: - Key Store & Biometric Abstraction

public protocol VaultKeyStore: Sendable {
    func loadOrCreateKey() throws -> SymmetricKey
}

public final class InMemoryVaultKeyStore: VaultKeyStore, @unchecked Sendable {
    private let key: SymmetricKey

    public init(key: SymmetricKey = SymmetricKey(size: .bits256)) {
        self.key = key
    }

    public func loadOrCreateKey() throws -> SymmetricKey {
        key
    }
}

public enum VaultError: LocalizedError {
    case keychainFailure(OSStatus)
    case corruptedVault

    public var errorDescription: String? {
        switch self {
        case .keychainFailure(let status): return "Keychain error (\(status))."
        case .corruptedVault: return "Could not decrypt the local Vault file."
        }
    }
}

public final class KeychainVaultKeyStore: VaultKeyStore, @unchecked Sendable {
    private let service: String
    private let account: String

    public init(service: String = "com.nearhand.vault", account: String = "master-key-v1") {
        self.service = service
        self.account = account
    }

    public func loadOrCreateKey() throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        if status != errSecItemNotFound {
            throw VaultError.keychainFailure(status)
        }

        let newKey = SymmetricKey(size: .bits256)
        let keyData = newKey.withUnsafeBytes { Data($0) }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw VaultError.keychainFailure(addStatus)
        }
        return newKey
    }
}

public protocol BiometricAuthenticating: Sendable {
    func authenticate(reason: String) async -> Bool
}

public struct BiometricGate: BiometricAuthenticating {
    public init() {}

    public func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometricsOrWatch, error: &error)
            ? .deviceOwnerAuthenticationWithBiometricsOrWatch
            : .deviceOwnerAuthentication
        guard context.canEvaluatePolicy(policy, error: &error) else {
            return false
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(policy, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

// MARK: - Encrypted Personal Vault

/// Stores personal facts, IDs, and pinned document references encrypted with AES-GCM.
/// Sensitive Touch ID entries never write plaintext values into SQLiteStore.
public final class PersonalVault: @unchecked Sendable {
    public static let lockedPlaceholder = "Locked · Touch ID to paste"

    private let fileURL: URL
    private let keyStore: VaultKeyStore
    private let lock = NSRecursiveLock()
    private var entries: [VaultEntry] = []
    private var loaded = false

    public init(fileURL: URL = NearhandConfig.defaultVaultURL, keyStore: VaultKeyStore = KeychainVaultKeyStore()) {
        self.fileURL = fileURL
        self.keyStore = keyStore
    }

    public func load() throws -> [VaultEntry] {
        try lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                entries = []
                loaded = true
                return []
            }
            let combined = try Data(contentsOf: fileURL)
            let key = try keyStore.loadOrCreateKey()
            let box = try AES.GCM.SealedBox(combined: combined)
            guard let plaintext = try? AES.GCM.open(box, using: key) else {
                throw VaultError.corruptedVault
            }
            entries = try JSONDecoder().decode([VaultEntry].self, from: plaintext)
            loaded = true
            return entries
        }
    }

    public func allEntries() -> [VaultEntry] {
        lock.withLock {
            if !loaded {
                _ = try? load()
            }
            return entries
        }
    }

    public func entry(id: String) -> VaultEntry? {
        allEntries().first(where: { $0.id == id })
    }

    public func upsert(_ entry: VaultEntry) throws {
        try lock.withLock {
            if !loaded { _ = try? load() }
            if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
                entries[idx] = entry
            } else {
                entries.append(entry)
            }
            try persist()
        }
    }

    public func delete(id: String) throws {
        try lock.withLock {
            if !loaded { _ = try? load() }
            entries.removeAll { $0.id == id }
            try persist()
        }
    }

    public func sensitiveValuesForLeakGuard() -> [String] {
        allEntries()
            .filter { $0.category != .pinnedFile && $0.requiresTouchID && $0.value.count >= 6 }
            .map(\.value)
    }

    private func persist() throws {
        let key = try keyStore.loadOrCreateKey()
        let plaintext = try JSONEncoder().encode(entries)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw VaultError.corruptedVault
        }
        try NearhandFileIO.writeAtomically(combined, to: fileURL, mode: 0o600)
    }

    /// Indexes ONLY safe metadata for Touch ID items; plaintext values stay solely inside `vault.enc`.
    public func syncMetadata(to store: SQLiteStore) throws {
        let current = allEntries()
        try store.deleteBySource(.vault)
        for entry in current {
            let safeValue = entry.requiresTouchID ? "" : entry.value
            let subtitle = entry.requiresTouchID
                ? "\(entry.category.displayName) · Touch ID"
                : entry.category.displayName
            let item = MemoryItem(
                id: "vault-\(entry.id)",
                kind: entry.category.defaultMemoryKind,
                title: entry.label,
                value: safeValue,
                subtitle: subtitle,
                filePath: entry.filePath,
                source: .vault,
                sourceLabel: "Vault · \(entry.category.displayName)",
                tags: Array(Set(entry.tags + entry.category.defaultTags + ["vault"])),
                requiresTouchID: entry.requiresTouchID,
                extractedFields: ["vaultEntryID": entry.id, "category": entry.category.rawValue],
                updatedAt: entry.updatedAt
            )
            let searchable = entry.requiresTouchID
                ? "\(entry.label) \(entry.category.displayName) \(entry.tags.joined(separator: " "))"
                : "\(entry.label) \(entry.value) \(entry.category.displayName) \(entry.tags.joined(separator: " "))"
            try store.upsert(item, searchableBody: searchable)
        }
    }
}
