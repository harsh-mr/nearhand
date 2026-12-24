import Foundation
@testable import NearhandCore
import XCTest

final class SQLiteStoreTests: XCTestCase {
    func testUpsertSearchAndDelete() throws {
        let store = try SQLiteStore(inMemory: true)
        let item = MemoryItem(
            id: "test-1",
            kind: .travelPNR,
            title: "IndiGo Flight PNR",
            value: "K9P4LM",
            subtitle: "BLR to DEL",
            source: .downloads,
            tags: ["flight", "indigo", "pnr"]
        )
        try store.upsert(item, searchableBody: "IndiGo ticket booking reference K9P4LM", contentHash: "abc123")

        XCTAssertEqual(store.count(), 1)
        XCTAssertEqual(store.contentHash(forFilePath: "/missing"), nil)

        let hits = try store.search(query: "indigo")
        XCTAssertEqual(hits.map(\.id), ["test-1"])

        try store.delete(id: "test-1")
        XCTAssertEqual(store.count(), 0)
    }

    func testFTSQuerySanitizesSpecialCharacters() throws {
        let store = try SQLiteStore(inMemory: true)
        let item = MemoryItem(
            id: "cpp-note",
            kind: .snippet,
            title: "C++ foo-bar snippet",
            value: "std::vector<int>",
            source: .manual,
            tags: ["cpp", "foobar"]
        )
        try store.upsert(item, searchableBody: "C++ foo-bar \"quoted\" OR NOT NEAR")

        XCTAssertNoThrow(try store.search(query: "C++ foo-bar \"broken OR NOT"))
        let hits = try store.search(query: "foo-bar")
        XCTAssertEqual(hits.first?.id, "cpp-note")
    }

    func testDeleteByFilePathAndContentHash() throws {
        let store = try SQLiteStore(inMemory: true)
        let path = "/tmp/sample-invoice.pdf"
        let item = MemoryItem(
            id: "inv-1",
            kind: .invoice,
            title: "Uber Invoice",
            value: "sample-invoice.pdf",
            filePath: path,
            source: .downloads
        )
        try store.upsert(item, contentHash: "hash-v1")
        XCTAssertEqual(store.contentHash(forFilePath: path), "hash-v1")

        try store.deleteByFilePath(path)
        XCTAssertEqual(store.count(), 0)
        XCTAssertNil(store.contentHash(forFilePath: path))
    }

    func testTouchIDItemsNeverIndexPlaintextInFTS() throws {
        let store = try SQLiteStore(inMemory: true)
        let item = MemoryItem(
            id: "secret-1",
            kind: .personalFact,
            title: "Passport",
            value: "TOPSECRET999",
            source: .vault,
            tags: ["passport"],
            requiresTouchID: true
        )
        try store.upsert(item, searchableBody: "TOPSECRET999 passport number")

        let bySecret = try store.search(query: "TOPSECRET999")
        XCTAssertTrue(bySecret.isEmpty)

        let byLabel = try store.search(query: "passport")
        XCTAssertEqual(byLabel.map(\.id), ["secret-1"])
    }
}
