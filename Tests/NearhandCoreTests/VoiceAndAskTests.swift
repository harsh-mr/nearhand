import Foundation
@testable import NearhandCore
import XCTest

final class VoiceAndAskTests: XCTestCase {
    func testDictationFormatterStripsFillersAndAppliesCommands() {
        let raw = "um hey priya comma i mean can you send the invoice new line thanks period"
        let cleaned = DictationFormatter.clean(raw)
        XCTAssertEqual(cleaned, "Hey priya, can you send the invoice\nThanks.")
    }

    func testDictationFormatterCapitalizesMultipleSentences() {
        let raw = "uh hello world period this is offline exclamation mark ready question mark"
        let cleaned = DictationFormatter.clean(raw)
        XCTAssertEqual(cleaned, "Hello world. This is offline! Ready?")
    }

    func testAskEngineRoutesActionsAndSearchesLocalMemory() throws {
        let store = try SQLiteStore(inMemory: true)
        let vaultURL = FileManager.default.temporaryDirectory.appendingPathComponent("ask-vault-\(UUID().uuidString).enc")
        let vault = PersonalVault(fileURL: vaultURL, keyStore: InMemoryVaultKeyStore())
        let pnr = MemoryItem(
            id: "pnr-1",
            kind: .travelPNR,
            title: "IndiGo Flight PNR",
            value: "K9P4LM",
            source: .downloads,
            tags: ["indigo", "pnr", "flight"]
        )
        try store.upsert(pnr, searchableBody: "IndiGo flight PNR K9P4LM")

        let ask = AskEngine(store: store, vault: vault)

        let reminderHits = ask.search(query: "remind me to send invoice tomorrow at 3pm")
        XCTAssertEqual(
            reminderHits.first?.kind,
            .action(.createReminder(title: "send invoice", whenPhrase: "tomorrow at 3pm"))
        )

        let formHits = ask.search(query: "fill this form")
        XCTAssertEqual(formHits.first?.kind, .action(.fillActiveForm))

        let controlHits = ask.search(query: "tile left")
        XCTAssertEqual(controlHits.first?.kind, .action(.runAppControl(command: "tile left")))

        let searchHits = ask.search(query: "indigo")
        XCTAssertTrue(searchHits.contains {
            if case .memoryItem(let item) = $0.kind { return item.value == "K9P4LM" }
            return false
        })
    }
}
