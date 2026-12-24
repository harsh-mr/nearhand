import Foundation
@testable import NearhandCore
import XCTest

final class MeetingBriefTests: XCTestCase {
    func testGeneratesStructuredBriefFromTranscript() {
        let transcript = """
        Priya: We decided to ship Nearhand v1 next Tuesday.
        Harsh: I will send the final pricing sheet by Friday.
        Priya: Should we offer an annual discount?
        Harsh: Let's meet tomorrow at 3pm for the launch review.
        """
        let brief = MeetingBriefEngine.generate(from: transcript)

        XCTAssertFalse(brief.summary.isEmpty)
        XCTAssertEqual(brief.decisions.count, 1)
        XCTAssertEqual(brief.openQuestions, ["Should we offer an annual discount?"])
        XCTAssertEqual(brief.actionItems.count, 1)
        XCTAssertEqual(brief.actionItems.first?.owner, "Harsh")
        XCTAssertEqual(brief.scheduledEvents.count, 1)
        XCTAssertNotNil(brief.scheduledEvents.first?.resolvedStart)
        XCTAssertEqual(brief.scheduledEvents.first?.isAllDay, false)
    }

    func testMeetingSessionStorePersistsAndIndexesIntoSQLite() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nearhand-meetings-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try SQLiteStore(inMemory: true)
        let meetingStore = MeetingSessionStore(rootDirectory: tempDir)
        let brief = MeetingBriefEngine.generate(from: "Priya: We agreed to use PostgreSQL for analytics.")
        let session = MeetingSession(
            id: "mtg-1",
            title: "Architecture Sync",
            segments: [MeetingSegment(speaker: "Priya", text: "We agreed to use PostgreSQL for analytics.")],
            brief: brief
        )
        try meetingStore.save(session, indexInto: store)

        let loaded = meetingStore.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.title, "Architecture Sync")

        let hits = try store.search(query: "PostgreSQL")
        XCTAssertEqual(hits.first?.kind, .meetingNote)
    }

    func testExportLedgerDeduplicatesKeys() {
        let suiteName = "nearhand.test.ledger.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let ledger = ExportLedger(defaults: defaults, storageKey: "test-keys")
        XCTAssertFalse(ledger.contains("rem:m1:a1"))
        ledger.record(["rem:m1:a1", "rem:m1:a1"])
        XCTAssertTrue(ledger.contains("rem:m1:a1"))
    }
}
