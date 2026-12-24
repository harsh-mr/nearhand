import Foundation

/// Zero-latency deterministic intent classifier turning active screen context into a PasteIntent.
public enum IntentEngine {
    private static let airlines = [
        "IndiGo", "Air India", "Vistara", "Akasa Air", "SpiceJet",
        "Emirates", "Qatar Airways", "Etihad", "Lufthansa", "British Airways",
        "Singapore Airlines", "Delta", "United", "American Airlines", "Ryanair",
        "JetBlue", "Southwest", "KLM", "Air France",
    ]

    private static let vendors = [
        "Uber", "Ola", "Lyft", "Rapido", "Swiggy", "Zomato",
        "Airbnb", "Booking.com", "Marriott", "Hilton", "Taj", "Hyatt",
        "AWS", "Stripe", "Apple", "OpenAI", "Anthropic", "GitHub", "Hotel", "Flight",
    ]

    private static let stopwords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "your", "have",
        "what", "can", "you", "here", "please", "send", "enter", "type",
        "click", "page", "chrome", "safari", "slack", "window", "form", "tab",
        "hey", "hello", "need", "want", "give", "share", "http", "https", "www", "com",
    ]

    public static func classify(_ context: ScreenContextSnapshot) -> PasteIntent {
        let text = context.combinedTextForIntent
        let lower = text.lowercased()
        let fieldLower = "\(context.focusedLabel) \(context.focusedPlaceholder)".lowercased()

        // 1. Flight / PNR check-in
        if containsAny(lower, ["pnr", "web check-in", "web checkin", "check-in", "boarding pass", "booking reference", "record locator", "manage booking", "flight status"]) {
            let airline = airlines.first { lower.contains($0.lowercased()) }
            return .flightPNR(airlineHint: airline)
        }

        // 2. Reimbursement / Invoice / Receipt
        if containsAny(lower, ["reimbursement", "expense claim", "upload receipt", "attach invoice", "tax invoice", "invoice", "receipt"]) {
            let vendor = vendors.first { lower.contains($0.lowercased()) }
            return .invoice(vendorHint: vendor)
        }

        // 3. Explicit document attachment requests (or active OS Open/Upload panel)
        let docTopics: [(String, [String])] = [
            ("Resume", ["resume", "cv", "curriculum vitae"]),
            ("Passport", ["passport"]),
            ("PAN Card", ["pan card", "pan pdf", "pan document"]),
            ("Aadhaar", ["aadhaar", "aadhar"]),
            ("Tax Form", ["form 16", "w-2", "1099", "tax return", "itr"]),
            ("Contract", ["contract", "nda", "agreement", "offer letter"]),
            ("ID Proof", ["id proof", "government id", "photo id", "driver license"]),
        ]
        for (topic, triggers) in docTopics {
            if containsAny(fieldLower, triggers) || (containsAny(lower, triggers) && containsAny(lower, ["attach", "upload", "send", "share", "pdf", "file", "document", "copy of"])) {
                return .documentAttachment(topicHint: topic)
            }
        }
        if context.isOpenPanelActive || containsAny(lower, ["attach a file", "choose file", "upload document", "send me the document", "send me the pdf", "share the doc"]) {
            let matchedTopic = docTopics.first { containsAny(lower, $0.1) }?.0
            return .documentAttachment(topicHint: matchedTopic)
        }

        // 4. Identity fields (text values like PAN / Passport number / SSN)
        let idChecks: [(String, [String])] = [
            ("pan", ["pan number", "pan no", "enter pan", "permanent account"]),
            ("passport", ["passport number", "passport no", "passport #"]),
            ("aadhaar", ["aadhaar number", "aadhar number", "uid number"]),
            ("ssn", ["social security", "ssn"]),
            ("gst", ["gstin", "gst number"]),
        ]
        for (kind, triggers) in idChecks {
            if containsAny(fieldLower, triggers) || containsAny(lower, triggers) {
                return .identity(kind: kind)
            }
        }

        // 5. Address
        if containsAny(fieldLower, ["address", "street", "postal", "zip code", "pincode", "shipping", "billing address"])
            || containsAny(lower, ["your address", "home address", "shipping address", "billing address", "mailing address", "where should i send", "what's your address", "share your address"])
        {
            return .address
        }

        // 6. Bank / Payment
        if containsAny(lower, ["upi", "ifsc", "iban", "routing number", "account number", "bank details", "swift code"]) {
            return .bankOrPayment
        }

        // 7. Email
        if containsAny(fieldLower, ["email", "e-mail"]) || containsAny(lower, ["your email", "email address", "send it to your email"]) {
            return .email
        }

        // 8. Phone
        if containsAny(fieldLower, ["phone", "mobile", "contact number"]) || containsAny(lower, ["your phone", "your number", "phone number", "mobile number", "whatsapp number"]) {
            return .phone
        }

        // 9. Generic query terms
        let terms = lower
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopwords.contains($0) }
        var seen = Set<String>()
        let unique = terms.filter { seen.insert($0).inserted }.prefix(6)
        return .genericQuery(terms: Array(unique))
    }

    private static func containsAny(_ haystack: String, _ needles: [String]) -> Bool {
        needles.contains { haystack.contains($0) }
    }
}
