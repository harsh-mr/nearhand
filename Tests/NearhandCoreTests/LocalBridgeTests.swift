import Foundation
@testable import NearhandCore
import XCTest

final class LocalBridgeTests: XCTestCase {
    func testRejectsNonLoopbackBindHosts() {
        XCTAssertNoThrow(try LocalBridgeServer.validateBindHost("127.0.0.1"))
        XCTAssertNoThrow(try LocalBridgeServer.validateBindHost("localhost"))
        XCTAssertThrowsError(try LocalBridgeServer.validateBindHost("0.0.0.0"))
        XCTAssertThrowsError(try LocalBridgeServer.validateBindHost("192.168.1.50"))
    }

    func testAuthenticatesAndIndexesChromeFlightConfirmationLocally() throws {
        let store = try SQLiteStore(inMemory: true)
        let bridge = LocalBridgeServer(store: store, port: 47821, authToken: "secret-token-123")

        let payload = BrowserCapturePayload(
            url: "https://mail.google.com/mail/u/0/#inbox/123",
            title: "IndiGo E-Ticket Confirmation",
            text: "IndiGo Flight 6E-204. Booking Reference: Q7M8NP. Have a pleasant flight."
        )
        let body = try JSONEncoder().encode(payload)

        XCTAssertThrowsError(try bridge.processCapture(token: "wrong-token", body: body))

        let indexed = try bridge.processCapture(token: "secret-token-123", body: body)
        XCTAssertEqual(indexed, 1)

        let hits = try store.search(query: "Q7M8NP")
        XCTAssertEqual(hits.first?.kind, .travelPNR)
        XCTAssertEqual(hits.first?.source, .chromeExtension)
        XCTAssertEqual(hits.first?.value, "Q7M8NP")
    }
}
