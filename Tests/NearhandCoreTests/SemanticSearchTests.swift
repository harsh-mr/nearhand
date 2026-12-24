import XCTest
@testable import NearhandCore

final class SemanticSearchTests: XCTestCase {
    func testEmbedderNormalizationAndRoundTrip() throws {
        let embedder = SynonymTrigramEmbedder()
        let v1 = try XCTUnwrap(embedder.embed("cab bill"))
        let v2 = try XCTUnwrap(embedder.embed("Uber trip receipt"))
        let v3 = try XCTUnwrap(embedder.embed("passport renewal document"))

        XCTAssertEqual(v1.count, 128)
        let norm = sqrt(v1.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 0.001)

        let encoded = HybridLocalEmbedder.encodeVector(v1)
        let decoded = HybridLocalEmbedder.decodeVector(encoded)
        XCTAssertEqual(decoded.count, v1.count)
        XCTAssertEqual(HybridLocalEmbedder.cosineSimilarity(v1, decoded), 1.0, accuracy: 0.0001)

        let relatedSim = HybridLocalEmbedder.cosineSimilarity(v1, v2)
        let unrelatedSim = HybridLocalEmbedder.cosineSimilarity(v1, v3)
        XCTAssertGreaterThan(relatedSim, unrelatedSim)
        XCTAssertGreaterThan(relatedSim, 0.25)
    }

    func testHybridSearchMatchesSynonymsWithoutExactKeywords() throws {
        let store = try SQLiteStore(inMemory: true, embedder: HybridLocalEmbedder(useSystemNLEmbedding: false))

        try store.upsert(
            MemoryItem(
                id: "inv-uber",
                kind: .invoice,
                title: "Uber Trip Receipt",
                value: "Uber_Airport_Apr.pdf",
                subtitle: "₹485",
                source: .downloads,
                tags: ["ride", "receipt"]
            ),
            searchableBody: "Uber airport trip receipt 485"
        )
        try store.upsert(
            MemoryItem(
                id: "pnr-indigo",
                kind: .travelPNR,
                title: "IndiGo Booking Reference",
                value: "K9P4LM",
                subtitle: "BLR → DEL",
                source: .downloads,
                tags: ["booking", "airline"]
            ),
            searchableBody: "IndiGo booking reference K9P4LM"
        )
        try store.upsert(
            MemoryItem(
                id: "doc-resume",
                kind: .document,
                title: "Resume PDF",
                value: "Harsh_Resume.pdf",
                subtitle: "Career profile",
                source: .documents,
                tags: ["resume"]
            ),
            searchableBody: "Resume software engineer portfolio"
        )

        let cabHits = try store.hybridSearch(query: "cab bill", limit: 3)
        XCTAssertEqual(cabHits.first?.id, "inv-uber")

        let flightHits = try store.hybridSearch(query: "flight code", limit: 3)
        XCTAssertEqual(flightHits.first?.id, "pnr-indigo")

        let cvHits = try store.hybridSearch(query: "cv", limit: 3)
        XCTAssertEqual(cvHits.first?.id, "doc-resume")
    }

    func testTouchIDPlaintextIsNeverIndexedOrMatchedByHybridSearch() throws {
        let store = try SQLiteStore(inMemory: true, embedder: HybridLocalEmbedder(useSystemNLEmbedding: false))
        let secretValue = "SUPERSECRETTOKEN9988"

        try store.upsert(
            MemoryItem(
                id: "vault-secret-item",
                kind: .personalFact,
                title: "Passport Number",
                value: "",
                subtitle: "Identity · Touch ID",
                source: .vault,
                tags: ["passport", "identity"],
                requiresTouchID: true
            ),
            searchableBody: secretValue
        )

        XCTAssertTrue(try store.search(query: secretValue, limit: 5).isEmpty)
        XCTAssertTrue(try store.hybridSearch(query: secretValue, limit: 5).isEmpty)
    }
}
