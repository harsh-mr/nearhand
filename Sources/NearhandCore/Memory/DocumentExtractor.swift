import AppKit
import CryptoKit
import Foundation
import PDFKit
import Vision

/// Pre-extracts structured facts (PNRs, invoices, ID/doc tags) from local files in the background
/// so Smart Paste lookup finishes instantly on keypress without waking an LLM.
public enum DocumentExtractor {
    public static let supportedExtensions: Set<String> = [
        "pdf", "txt", "md", "csv", "json", "png", "jpg", "jpeg", "heic",
    ]

    private static let textExtensions: Set<String> = ["txt", "md", "csv", "json"]
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]
    private static let maxTextBytes = 512 * 1024

    private static let airlineNames = [
        "IndiGo", "Air India", "Vistara", "Akasa Air", "SpiceJet",
        "Emirates", "Qatar Airways", "Etihad", "Lufthansa", "British Airways",
        "Singapore Airlines", "Delta", "United", "American Airlines", "Ryanair",
        "JetBlue", "Southwest", "KLM", "Air France",
    ]

    private static let vendorNames = [
        "Uber", "Ola", "Lyft", "Rapido", "Swiggy", "Zomato",
        "Airbnb", "Booking.com", "MakeMyTrip", "Cleartrip", "Expedia",
        "Marriott", "Hilton", "Taj", "Oyo", "Hyatt",
        "AWS", "Amazon", "Apple", "Google Cloud", "Stripe", "OpenAI", "Anthropic", "GitHub",
    ]

    private static let pnrStopwords: Set<String> = [
        "FLIGHT", "TICKET", "TRAVEL", "BOOKED", "STATUS", "AMOUNT", "NUMBER",
        "INVOICE", "RETURN", "DIRECT", "INDIGO", "BOOKED", "DEPART", "ARRIVE",
        "AIRWAY", "AIRBUS", "MOBILE", "ONLINE", "CHANGE", "REFUND", "CHARGE",
        "CREDIT", "DEBIT", "OFFICE", "STREET", "PLEASE", "THANK", "TOTALS",
        "RECEIP", "BOOKIN", "CONFI", "BORDER", "PASSED", "MEMBER", "POINTS",
        "SEATS", "WINDOW", "NORMAL", "ISSUED", "EXPIRE", "CHECKD", "CHECKI",
        "REPORT", "RESUME", "SYSTEM", "CLIENT", "PAYMEN", "METHOD", "BILLED",
    ]

    private static let dateDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)

    // MARK: - File Text Extraction

    public static func extractText(from url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if textExtensions.contains(ext) {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return "" }
            let slice = data.prefix(maxTextBytes)
            return String(data: slice, encoding: .utf8)
                ?? String(data: slice, encoding: .isoLatin1)
                ?? ""
        }
        if ext == "pdf" {
            return extractPDFText(from: url)
        }
        if imageExtensions.contains(ext) {
            return recognizeText(inImageURL: url)
        }
        return ""
    }

    private static func extractPDFText(from url: URL) -> String {
        guard let document = PDFDocument(url: url) else { return "" }
        var combined = ""
        let pageLimit = min(document.pageCount, 4)
        for index in 0..<pageLimit {
            if let pageText = document.page(at: index)?.string {
                combined.append(pageText)
                combined.append("\n")
            }
        }
        let nonWS = combined.filter { !$0.isWhitespace }
        if nonWS.count >= 20 {
            return combined
        }
        // Scanned PDF fallback: OCR first 2 pages with Apple Vision on ANE.
        var ocrParts: [String] = []
        let ocrLimit = min(document.pageCount, 2)
        for index in 0..<ocrLimit {
            guard let page = document.page(at: index) else { continue }
            let targetSize = NSSize(width: 1400, height: 1800)
            let image = page.thumbnail(of: targetSize, for: .mediaBox)
            var rect = CGRect(origin: .zero, size: image.size)
            if let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                ocrParts.append(recognizeText(in: cgImage))
            }
        }
        let ocrJoined = ocrParts.joined(separator: "\n")
        return ocrJoined.isEmpty ? combined : ocrJoined
    }

    private static func recognizeText(inImageURL url: URL) -> String {
        guard let image = NSImage(contentsOf: url) else { return "" }
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return "" }
        return recognizeText(in: cgImage)
    }

    private static func recognizeText(in cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let observations = request.results ?? []
            return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        } catch {
            return ""
        }
    }

    // MARK: - Pure Structured Extraction

    public static func extractItems(
        fromText text: String,
        fileURL: URL,
        source: MemorySource = .downloads,
        updatedAt: Date = Date()
    ) -> [MemoryItem] {
        let fileName = fileURL.lastPathComponent
        let baseName = fileURL.deletingPathExtension().lastPathComponent
        let haystack = "\(fileName)\n\(text)"
        let lower = haystack.lowercased()
        let pathKey = stableID(prefix: "doc", path: fileURL.path)
        let sourceLabel = "\(source == .downloads ? "Downloads" : source.rawValue.capitalized) · \(fileName)"

        var results: [MemoryItem] = []

        // 1. Flight / Travel PNR
        if let pnr = detectPNR(in: haystack, lower: lower) {
            let airline = detectFirstMatch(in: haystack, candidates: airlineNames)
            let dateStr = detectDateString(in: haystack)
            var fields: [String: String] = ["pnr": pnr]
            if let airline { fields["airline"] = airline }
            if let dateStr { fields["date"] = dateStr }
            let title = [airline, "Flight PNR"].compactMap { $0 }.joined(separator: " ")
            let subtitleParts = [airline, dateStr, fileName].compactMap { $0 }.filter { !$0.isEmpty }
            results.append(
                MemoryItem(
                    id: "\(pathKey):pnr",
                    kind: .travelPNR,
                    title: title,
                    value: pnr,
                    subtitle: subtitleParts.joined(separator: " · "),
                    filePath: fileURL.path,
                    source: source,
                    sourceLabel: sourceLabel,
                    tags: uniqueTags(["flight", "pnr", "booking", "travel", "ticket", airline?.lowercased() ?? ""]),
                    requiresTouchID: false,
                    extractedFields: fields,
                    updatedAt: updatedAt
                )
            )
        }

        // 2. Invoice / Receipt
        if isInvoice(lower: lower) {
            let vendor = detectVendor(in: haystack, fileName: baseName)
            let amount = detectAmount(in: haystack)
            let invoiceNumber = detectInvoiceNumber(in: haystack)
            let dateStr = detectDateString(in: haystack)
            var fields: [String: String] = [:]
            if let vendor { fields["vendor"] = vendor }
            if let amount { fields["amount"] = amount }
            if let invoiceNumber { fields["invoiceNumber"] = invoiceNumber }
            if let dateStr { fields["date"] = dateStr }

            let title = vendor.map { "\($0) Invoice" } ?? baseName
            let subtitle = [amount, dateStr, invoiceNumber.map { "#\($0)" }]
                .compactMap { $0 }
                .joined(separator: " · ")

            results.append(
                MemoryItem(
                    id: "\(pathKey):invoice",
                    kind: .invoice,
                    title: title,
                    value: fileName,
                    subtitle: subtitle.isEmpty ? "Receipt / Invoice PDF" : subtitle,
                    filePath: fileURL.path,
                    source: source,
                    sourceLabel: sourceLabel,
                    tags: uniqueTags([
                        "invoice", "receipt", "bill", "expense", "reimbursement",
                        vendor?.lowercased() ?? "",
                    ]),
                    requiresTouchID: false,
                    extractedFields: fields,
                    updatedAt: updatedAt
                )
            )
        }

        // 3. Always index document itself (with smart tags & Touch ID for ID/tax docs)
        let docTags = classifyDocumentTags(lower: lower)
        let isSensitive = isSensitiveDocument(lower: lower)
        let docSubtitle = isSensitive ? "Sensitive document · Touch ID" : fileURL.pathExtension.uppercased() + " file"
        results.append(
            MemoryItem(
                id: pathKey,
                kind: .document,
                title: baseName.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "),
                value: fileName,
                subtitle: docSubtitle,
                filePath: fileURL.path,
                source: source,
                sourceLabel: sourceLabel,
                tags: docTags,
                requiresTouchID: isSensitive,
                extractedFields: [:],
                updatedAt: updatedAt
            )
        )

        return results
    }

    public static func stableID(prefix: String, path: String) -> String {
        let digest = SHA256.hash(data: Data(path.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(prefix)-\(hex)"
    }

    // MARK: - Detectors

    private static let travelKeywords = [
        "pnr", "booking ref", "booking reference", "confirmation code",
        "e-ticket", "eticket", "boarding pass", "flight", "itinerary",
        "indigo", "air india", "vistara", "akasa", "spicejet",
        "emirates", "lufthansa", "delta", "united", "british airways",
        "makemytrip", "cleartrip",
    ]

    private static func detectPNR(in text: String, lower: String) -> String? {
        guard travelKeywords.contains(where: { lower.contains($0) }) else { return nil }

        // First: explicit label like "PNR: AB12CD" or "Booking Reference - K9P4LM"
        let labeledPattern = #"(?i)(?:\bpnr\b|booking\s*(?:ref(?:erence)?|code|id)|confirmation\s*(?:code|number|no\.?)|record\s*locator)\s*[:#\-]?\s*([A-Z0-9]{6})\b"#
        if let match = firstCapture(in: text, pattern: labeledPattern, caseSensitive: false) {
            let candidate = match.uppercased()
            if isValidPNR(candidate, hadExplicitLabel: true) {
                return candidate
            }
        }

        // Second: uppercase 6-char alphanumeric token containing at least one digit and one letter.
        let fallbackPattern = #"\b([A-Z0-9]{6})\b"#
        for raw in allCaptures(in: text, pattern: fallbackPattern) {
            if isValidPNR(raw, hadExplicitLabel: false) {
                return raw
            }
        }
        return nil
    }

    private static func isValidPNR(_ token: String, hadExplicitLabel: Bool) -> Bool {
        guard token.count == 6, !pnrStopwords.contains(token) else { return false }
        let hasLetter = token.contains(where: { $0.isLetter })
        let hasDigit = token.contains(where: { $0.isNumber })
        if hadExplicitLabel {
            return hasLetter && (hasDigit || token.allSatisfy(\.isUppercase))
        }
        return hasLetter && hasDigit && token.allSatisfy { $0.isUppercase || $0.isNumber }
    }

    private static let invoiceKeywords = [
        "invoice", "receipt", "tax invoice", "bill to", "gst", "gstin",
        "total due", "amount paid", "subtotal", "reimbursement", "fare breakdown",
        "trip receipt", "uber", "ola", "lyft", "airbnb", "hotel", "aws", "stripe",
    ]

    private static func isInvoice(lower: String) -> Bool {
        invoiceKeywords.contains(where: { lower.contains($0) })
    }

    private static func detectVendor(in text: String, fileName: String) -> String? {
        if let fromName = detectFirstMatch(in: fileName, candidates: vendorNames) {
            return fromName
        }
        return detectFirstMatch(in: text, candidates: vendorNames)
    }

    private static func detectAmount(in text: String) -> String? {
        let labeledTotal = #"(?i)(?:total(?:\s+paid|\s+amount|\s+due)?|amount\s+paid|grand\s+total)\s*[:\-]?\s*((?:₹|INR|Rs\.?|\$|USD|€|EUR|£|GBP)\s?[0-9][0-9,]*(?:\.[0-9]{1,2})?)"#
        if let match = firstCapture(in: text, pattern: labeledTotal, caseSensitive: false) {
            return match.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let currencyPattern = #"((?:₹|INR|Rs\.?|\$|USD|€|EUR|£|GBP)\s?[0-9][0-9,]*(?:\.[0-9]{1,2})?)"#
        return firstCapture(in: text, pattern: currencyPattern, caseSensitive: false)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func detectInvoiceNumber(in text: String) -> String? {
        let pattern = #"(?i)(?:invoice|receipt)\s*(?:no\.?|number|id|#)\s*[:\-]?\s*([A-Z0-9][A-Z0-9\-/]{3,20})"#
        return firstCapture(in: text, pattern: pattern, caseSensitive: false)
    }

    private static func detectFirstMatch(in text: String, candidates: [String]) -> String? {
        let lower = text.lowercased()
        for candidate in candidates where lower.contains(candidate.lowercased()) {
            return candidate
        }
        return nil
    }

    private static func detectDateString(in text: String) -> String? {
        guard let detector = dateDetector else { return nil }
        let sample = String(text.prefix(4000))
        let range = NSRange(sample.startIndex..., in: sample)
        guard let match = detector.firstMatch(in: sample, range: range),
              let date = match.date
        else { return nil }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private static func classifyDocumentTags(lower: String) -> [String] {
        var tags: [String] = ["document", "file"]
        let map: [(String, [String])] = [
            ("resume", ["resume", "curriculum vitae", "cv"]),
            ("passport", ["passport"]),
            ("pan", ["permanent account number", "pan card", "pan_"]),
            ("aadhaar", ["aadhaar", "aadhar", "uidai"]),
            ("tax", ["form 16", "w-2", "1099", "tax return", "itr", "gst"]),
            ("license", ["driver", "driving license", "dl no"]),
            ("contract", ["agreement", "contract", "nda", "offer letter"]),
            ("bank", ["bank statement", "cancelled cheque", "account statement", "ifsc"]),
            ("insurance", ["policy", "insurance"]),
            ("ticket", ["boarding pass", "e-ticket", "itinerary", "pnr"]),
        ]
        for (tag, triggers) in map {
            if triggers.contains(where: { lower.contains($0) }) {
                tags.append(tag)
            }
        }
        return uniqueTags(tags)
    }

    private static func isSensitiveDocument(lower: String) -> Bool {
        let sensitiveKeywords = [
            "passport", "permanent account number", "pan card", "aadhaar", "aadhar",
            "uidai", "form 16", "w-2", "tax return", "bank statement",
            "cancelled cheque", "social security", "ssn",
        ]
        return sensitiveKeywords.contains(where: { lower.contains($0) })
    }

    private static func uniqueTags(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        return raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func firstCapture(in text: String, pattern: String, caseSensitive: Bool = true) -> String? {
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[captureRange])
    }

    private static func allCaptures(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }
}
