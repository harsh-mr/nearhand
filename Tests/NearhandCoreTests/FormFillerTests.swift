import Foundation
@testable import NearhandCore
import XCTest

final class FormFillerTests: XCTestCase {
    func testBuildsMultiFieldPlanAndSkipsPasswordFields() throws {
        let store = try SQLiteStore(inMemory: true)
        let vaultURL = FileManager.default.temporaryDirectory.appendingPathComponent("form-vault-\(UUID().uuidString).enc")
        let vault = PersonalVault(fileURL: vaultURL, keyStore: InMemoryVaultKeyStore())
        try vault.upsert(VaultEntry(id: "addr", label: "Home Address", category: .address, value: "42 Indiranagar, Bengaluru", requiresTouchID: true))
        try vault.upsert(VaultEntry(id: "mail", label: "Work Email", category: .contact, value: "harsh@example.com", tags: ["email", "contact"], requiresTouchID: false))
        try vault.syncMetadata(to: store)

        let ranker = SuggestionRanker(store: store, vault: vault)
        let fields = [
            DiscoveredFormField(id: "f1", label: "Shipping Address"),
            DiscoveredFormField(id: "f2", label: "Email Address"),
            DiscoveredFormField(id: "f3", label: "Account Password", role: "AXSecureTextField", isSecure: true),
            DiscoveredFormField(id: "f4", label: "Card CVV", role: "AXTextField", isSecure: false),
        ]

        let plan = FormPlanBuilder.buildPlan(
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "Checkout",
            fields: fields,
            ranker: ranker
        )

        XCTAssertEqual(plan.matches.count, 2)
        XCTAssertEqual(plan.skippedSecureCount, 2)
        XCTAssertTrue(plan.requiresTouchID)
        XCTAssertTrue(plan.neverAutoSubmits)
    }

    func testBlockedAppProducesEmptyFormPlan() throws {
        let store = try SQLiteStore(inMemory: true)
        let vaultURL = FileManager.default.temporaryDirectory.appendingPathComponent("form-vault-2-\(UUID().uuidString).enc")
        let vault = PersonalVault(fileURL: vaultURL, keyStore: InMemoryVaultKeyStore())
        let ranker = SuggestionRanker(store: store, vault: vault)

        let plan = FormPlanBuilder.buildPlan(
            appName: "1Password",
            bundleID: "com.1password.1password",
            windowTitle: "Vault",
            fields: [DiscoveredFormField(label: "Email")],
            ranker: ranker
        )
        XCTAssertTrue(plan.matches.isEmpty)
        XCTAssertEqual(plan.skippedSecureCount, 1)
    }
}
