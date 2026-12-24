import Foundation
@testable import NearhandCore
import XCTest

final class IntentAndRankingTests: XCTestCase {
    private func makeFixture() throws -> (SQLiteStore, PersonalVault, SuggestionRanker) {
        let store = try SQLiteStore(inMemory: true)
        let tempVaultURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nearhand-test-vault-\(UUID().uuidString).enc")
        let vault = PersonalVault(fileURL: tempVaultURL, keyStore: InMemoryVaultKeyStore())
        try vault.upsert(
            VaultEntry(
                id: "addr-1",
                label: "Home Address",
                category: .address,
                value: "42 Indiranagar, Bengaluru 560038",
                requiresTouchID: true
            )
        )
        try vault.syncMetadata(to: store)

        let pnr = MemoryItem(
            id: "pnr-indigo",
            kind: .travelPNR,
            title: "IndiGo Flight PNR",
            value: "K9P4LM",
            subtitle: "BLR → DEL",
            source: .downloads,
            tags: ["flight", "pnr", "indigo", "booking"]
        )
        let uber = MemoryItem(
            id: "inv-uber",
            kind: .invoice,
            title: "Uber Invoice",
            value: "Uber_Dec.pdf",
            subtitle: "₹485",
            filePath: "/tmp/Uber_Dec.pdf",
            source: .downloads,
            tags: ["invoice", "receipt", "uber", "reimbursement"],
            extractedFields: ["vendor": "Uber", "amount": "₹485"]
        )
        let resume = MemoryItem(
            id: "doc-resume",
            kind: .document,
            title: "Harsh Resume",
            value: "Harsh_Resume.pdf",
            subtitle: "PDF file",
            filePath: "/tmp/Harsh_Resume.pdf",
            source: .downloads,
            tags: ["document", "file", "resume"]
        )
        try store.upsert(pnr, searchableBody: "IndiGo flight PNR K9P4LM")
        try store.upsert(uber, searchableBody: "Uber receipt invoice ₹485 reimbursement")
        try store.upsert(resume, searchableBody: "Harsh resume cv pdf")

        return (store, vault, SuggestionRanker(store: store, vault: vault))
    }

    func testFlightCheckInReturnsExactPNR() throws {
        let (_, _, ranker) = try makeFixture()
        let context = ScreenContextSnapshot(
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "IndiGo Web Check-In",
            focusedLabel: "Enter PNR"
        )
        let (intent, suggestions) = ranker.suggest(for: context)
        XCTAssertEqual(intent, .flightPNR(airlineHint: "IndiGo"))
        XCTAssertEqual(suggestions.first?.insertPayload, .text("K9P4LM"))
    }

    func testAddressRequestReturnsLockedVaultSuggestion() throws {
        let (_, _, ranker) = try makeFixture()
        let context = ScreenContextSnapshot(
            appName: "Slack",
            bundleID: "com.tinyspeck.slackmacgap",
            windowTitle: "DM with Priya",
            surroundingTexts: ["Hey, what's your home address?"]
        )
        let (intent, suggestions) = ranker.suggest(for: context)
        XCTAssertEqual(intent, .address)
        let top = try XCTUnwrap(suggestions.first)
        XCTAssertEqual(top.displayTitle, "Home Address")
        XCTAssertTrue(top.requiresTouchID)
        XCTAssertEqual(top.displayValue, PersonalVault.lockedPlaceholder)
        XCTAssertEqual(ranker.resolveApprovedPayload(for: top), .text("42 Indiranagar, Bengaluru 560038"))
    }

    func testReimbursementFormReturnsUberInvoiceFile() throws {
        let (_, _, ranker) = try makeFixture()
        let context = ScreenContextSnapshot(
            appName: "Chrome",
            bundleID: "com.google.Chrome",
            windowTitle: "Expense Reimbursement",
            focusedLabel: "Upload Uber receipt PDF"
        )
        let (intent, suggestions) = ranker.suggest(for: context)
        XCTAssertEqual(intent, .invoice(vendorHint: "Uber"))
        XCTAssertEqual(suggestions.first?.insertPayload, .fileURL(URL(fileURLWithPath: "/tmp/Uber_Dec.pdf")))
    }

    func testDocumentRequestReturnsResumeAttachment() throws {
        let (_, _, ranker) = try makeFixture()
        let context = ScreenContextSnapshot(
            appName: "Mail",
            bundleID: "com.apple.mail",
            windowTitle: "Re: Application",
            surroundingTexts: ["Could you please attach your resume PDF?"]
        )
        let (intent, suggestions) = ranker.suggest(for: context)
        XCTAssertEqual(intent, .documentAttachment(topicHint: "Resume"))
        XCTAssertEqual(suggestions.first?.insertPayload, .fileURL(URL(fileURLWithPath: "/tmp/Harsh_Resume.pdf")))
    }

    func testBlockedAppAndSecureFieldReturnNothing() throws {
        let (_, _, ranker) = try makeFixture()

        let blocked = ScreenContextSnapshot(
            appName: "1Password",
            bundleID: "com.1password.1password",
            windowTitle: "Vault",
            isBlockedApp: true
        )
        XCTAssertTrue(ranker.suggest(for: blocked).suggestions.isEmpty)

        let secure = ScreenContextSnapshot(
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "IndiGo Check-In",
            focusedLabel: "Password",
            isSecureField: true
        )
        XCTAssertTrue(ranker.suggest(for: secure).suggestions.isEmpty)
    }

    func testLoopbackBrainRejectsRemoteHosts() {
        XCTAssertThrowsError(try LoopbackLLMBrain(endpointString: "https://api.openai.com"))
        XCTAssertNoThrow(try LoopbackLLMBrain(endpointString: "http://127.0.0.1:11434"))
        XCTAssertNoThrow(try LoopbackLLMBrain(endpointString: "http://localhost:8080"))
    }
}
