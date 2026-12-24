import Foundation
@testable import NearhandCore
import XCTest

final class PersonalVaultTests: XCTestCase {
    func testEncryptDecryptRoundTripAndMetadataOnlySync() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nearhand-vault-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let keyStore = InMemoryVaultKeyStore()
        let vault = PersonalVault(fileURL: tempURL, keyStore: keyStore)
        try vault.upsert(
            VaultEntry(
                id: "pan-1",
                label: "Personal PAN",
                category: .identity,
                value: "ABCDE1234F",
                requiresTouchID: true
            )
        )

        // Encrypted file on disk must not contain plaintext secret.
        let diskData = try Data(contentsOf: tempURL)
        XCTAssertFalse(String(decoding: diskData, as: UTF8.self).contains("ABCDE1234F"))

        // Reloading with the same key decrypts cleanly.
        let reloaded = PersonalVault(fileURL: tempURL, keyStore: keyStore)
        let loadedEntries = try reloaded.load()
        XCTAssertEqual(loadedEntries.first?.value, "ABCDE1234F")

        // Syncing metadata into SQLite must NOT leak the plaintext secret.
        let store = try SQLiteStore(inMemory: true)
        try reloaded.syncMetadata(to: store)

        let bySecret = try store.search(query: "ABCDE1234F")
        XCTAssertTrue(bySecret.isEmpty)

        let byLabel = try store.search(query: "PAN")
        XCTAssertEqual(byLabel.count, 1)
        XCTAssertEqual(byLabel.first?.value, "")
        XCTAssertEqual(byLabel.first?.requiresTouchID, true)
    }

    func testWrongKeyCannotDecryptVault() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nearhand-vault-badkey-\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let vault = PersonalVault(fileURL: tempURL, keyStore: InMemoryVaultKeyStore())
        try vault.upsert(VaultEntry(label: "Secret", category: .snippet, value: "hidden-value-123"))

        let wrongVault = PersonalVault(fileURL: tempURL, keyStore: InMemoryVaultKeyStore())
        XCTAssertThrowsError(try wrongVault.load())
    }
}
