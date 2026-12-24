import Foundation
@testable import NearhandCore
import XCTest

final class DocumentExtractorTests: XCTestCase {
    func testExtractsFlightPNRAndAirline() {
        let url = URL(fileURLWithPath: "/tmp/IndiGo_BoardingPass.pdf")
        let text = """
        IndiGo E-Ticket Confirmation
        Booking Reference: K9P4LM
        Flight 6E-204 BLR -> DEL
        Date: 28 Dec 2026
        Status: BOOKED
        """
        let items = DocumentExtractor.extractItems(fromText: text, fileURL: url)
        let pnrItem = items.first { $0.kind == .travelPNR }
        XCTAssertNotNil(pnrItem)
        XCTAssertEqual(pnrItem?.value, "K9P4LM")
        XCTAssertEqual(pnrItem?.extractedFields["airline"], "IndiGo")
    }

    func testRejectsEnglishWordFalsePositivePNR() {
        let url = URL(fileURLWithPath: "/tmp/travel_notes.txt")
        let text = """
        Flight itinerary planning
        Status: FLIGHT NUMBER TICKET TRAVEL BOOKED AMOUNT RETURN DIRECT
        """
        let items = DocumentExtractor.extractItems(fromText: text, fileURL: url)
        XCTAssertNil(items.first { $0.kind == .travelPNR })
        XCTAssertNotNil(items.first { $0.kind == .document })
    }

    func testExtractsUberAndAirbnbInvoices() {
        let uberURL = URL(fileURLWithPath: "/tmp/Uber_Receipt_Dec.pdf")
        let uberText = """
        Uber Trip Receipt
        Receipt #: UBR-2026-8841
        Total Paid: ₹485.50
        Thanks for riding with Uber
        """
        let uberItems = DocumentExtractor.extractItems(fromText: uberText, fileURL: uberURL)
        let uberInv = uberItems.first { $0.kind == .invoice }
        XCTAssertEqual(uberInv?.extractedFields["vendor"], "Uber")
        XCTAssertEqual(uberInv?.extractedFields["amount"], "₹485.50")

        let airbnbURL = URL(fileURLWithPath: "/tmp/Airbnb_Invoice.pdf")
        let airbnbText = """
        Airbnb Tax Invoice
        Invoice No: HMX-4421
        Grand Total: $320.00
        """
        let airbnbItems = DocumentExtractor.extractItems(fromText: airbnbText, fileURL: airbnbURL)
        let airbnbInv = airbnbItems.first { $0.kind == .invoice }
        XCTAssertEqual(airbnbInv?.extractedFields["vendor"], "Airbnb")
        XCTAssertEqual(airbnbInv?.extractedFields["amount"], "$320.00")
    }

    func testClassifiesResumeAndMarksSensitiveIDsForTouchID() {
        let resumeURL = URL(fileURLWithPath: "/tmp/Harsh_Resume_2026.pdf")
        let resumeItems = DocumentExtractor.extractItems(fromText: "Curriculum Vitae\nSenior Engineer", fileURL: resumeURL)
        let resumeDoc = resumeItems.first { $0.kind == .document }
        XCTAssertTrue(resumeDoc?.tags.contains("resume") ?? false)
        XCTAssertEqual(resumeDoc?.requiresTouchID, false)

        let passportURL = URL(fileURLWithPath: "/tmp/passport_scan.pdf")
        let passportItems = DocumentExtractor.extractItems(fromText: "Passport Government ID", fileURL: passportURL)
        let passportDoc = passportItems.first { $0.kind == .document }
        XCTAssertTrue(passportDoc?.tags.contains("passport") ?? false)
        XCTAssertEqual(passportDoc?.requiresTouchID, true)
    }
}
