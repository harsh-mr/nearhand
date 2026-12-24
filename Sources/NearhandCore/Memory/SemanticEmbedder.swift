import Accelerate
import Foundation
import NaturalLanguage

public protocol TextEmbeddingProvider: Sendable {
    var dimensions: Int { get }
    func embed(_ text: String) -> [Float]?
}

/// Deterministic 128-dim synonym + word + trigram embedding provider.
/// Always works offline (including headless macOS CI) with zero model downloads
/// so queries like "cab bill" match "Uber Trip Receipt" and "flight code" matches "IndiGo Booking Reference".
public struct SynonymTrigramEmbedder: TextEmbeddingProvider {
    public let dimensions: Int = 128

    private static let synonymMap: [String: String] = [
        "cab": "transport_ride", "taxi": "transport_ride", "ride": "transport_ride",
        "uber": "transport_ride", "ola": "transport_ride", "lyft": "transport_ride",
        "rapido": "transport_ride", "commute": "transport_ride", "trip": "transport_ride",
        "bill": "expense_receipt", "bills": "expense_receipt", "receipt": "expense_receipt",
        "receipts": "expense_receipt", "invoice": "expense_receipt", "invoices": "expense_receipt",
        "expense": "expense_receipt", "expenses": "expense_receipt", "reimbursement": "expense_receipt",
        "reimburse": "expense_receipt", "payment": "expense_receipt", "paid": "expense_receipt",
        "flight": "air_travel", "flights": "air_travel", "plane": "air_travel",
        "airline": "air_travel", "boarding": "air_travel", "indigo": "air_travel",
        "vistara": "air_travel", "airindia": "air_travel", "delta": "air_travel",
        "united": "air_travel", "emirates": "air_travel", "lufthansa": "air_travel",
        "ticket": "booking_ref", "eticket": "booking_ref", "pnr": "booking_ref",
        "locator": "booking_ref", "confirmation": "booking_ref", "booking": "booking_ref",
        "reservation": "booking_ref", "code": "booking_ref", "ref": "booking_ref",
        "cv": "resume_doc", "resume": "resume_doc", "biodata": "resume_doc",
        "curriculum": "resume_doc", "vitae": "resume_doc", "portfolio": "resume_doc",
        "home": "home_address", "house": "home_address", "apartment": "home_address",
        "flat": "home_address", "street": "home_address", "shipping": "home_address",
        "mailing": "home_address", "address": "home_address", "location": "home_address",
        "pincode": "home_address", "postal": "home_address", "zip": "home_address",
        "id": "identity_doc", "passport": "identity_doc", "pan": "identity_doc",
        "aadhaar": "identity_doc", "aadhar": "identity_doc", "license": "identity_doc",
        "ssn": "identity_doc", "tax": "tax_doc", "gst": "tax_doc", "itr": "tax_doc",
        "phone": "phone_contact", "mobile": "phone_contact", "cell": "phone_contact",
        "whatsapp": "phone_contact", "number": "phone_contact", "call": "phone_contact",
        "email": "email_contact", "mail": "email_contact", "gmail": "email_contact",
        "outlook": "email_contact",
        "bank": "bank_payment", "upi": "bank_payment", "ifsc": "bank_payment",
        "iban": "bank_payment", "account": "bank_payment", "swift": "bank_payment",
        "hotel": "stay_booking", "airbnb": "stay_booking", "stay": "stay_booking",
        "marriott": "stay_booking", "hilton": "stay_booking", "room": "stay_booking",
        "meeting": "meeting_notes", "callnotes": "meeting_notes", "sync": "meeting_notes",
        "standup": "meeting_notes", "brief": "meeting_notes", "summary": "meeting_notes",
        "agenda": "meeting_notes", "minutes": "meeting_notes", "recap": "meeting_notes",
        "decision": "meeting_notes", "decisions": "meeting_notes", "tasks": "meeting_notes",
        "contract": "legal_doc", "nda": "legal_doc", "agreement": "legal_doc",
        "offer": "legal_doc", "salary": "tax_doc", "payslip": "tax_doc",
    ]

    public init() {}

    public func embed(_ text: String) -> [Float]? {
        let cleaned = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        guard !cleaned.isEmpty else { return nil }

        var vec = [Float](repeating: 0, count: dimensions)
        for token in cleaned.prefix(128) {
            // Concept bucket (high weight so synonyms align cleanly)
            if let concept = Self.synonymMap[token] {
                addHashed("CONCEPT:\(concept)", weight: 3.0, to: &vec)
            }
            // Exact word token
            addHashed("W:\(token)", weight: 1.2, to: &vec)
            // Character trigrams for typos / plurals / partial words
            if token.count >= 3 {
                let chars = Array(token)
                for i in 0...(chars.count - 3) {
                    let tri = String(chars[i..<(i + 3)])
                    addHashed("T:\(tri)", weight: 0.35, to: &vec)
                }
            }
        }
        return Self.normalize(vec)
    }

    private func addHashed(_ key: String, weight: Float, to vector: inout [Float]) {
        // Stable FNV-1a 64-bit hash (deterministic across runs & platforms, unlike Swift Hasher)
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let bucket = Int(hash % UInt64(dimensions))
        let sign: Float = ((hash >> 63) & 1) == 0 ? 1.0 : -1.0
        vector[bucket] += sign * weight
    }

    public static func normalize(_ v: [Float]) -> [Float]? {
        var sumSq: Float = 0
        vDSP_dotpr(v, 1, v, 1, &sumSq, vDSP_Length(v.count))
        let norm = sqrt(sumSq)
        guard norm > 1e-6 else { return nil }
        var inv = 1.0 / norm
        var out = [Float](repeating: 0, count: v.count)
        vDSP_vsmul(v, 1, &inv, &out, 1, vDSP_Length(v.count))
        return out
    }
}

/// Hybrid local embedder combining deterministic synonym/trigram vectors with optional
/// macOS NaturalLanguage `NLEmbedding.sentenceEmbedding(for: .english)` when available.
public final class HybridLocalEmbedder: TextEmbeddingProvider, @unchecked Sendable {
    public let dimensions: Int = 128
    private let fallback = SynonymTrigramEmbedder()
    private let nlEmbedding: NLEmbedding?
    private let lock = NSLock()

    public init(useSystemNLEmbedding: Bool = true) {
        if useSystemNLEmbedding {
            self.nlEmbedding = NLEmbedding.sentenceEmbedding(for: .english)
        } else {
            self.nlEmbedding = nil
        }
    }

    public var isSystemEmbeddingAvailable: Bool {
        nlEmbedding != nil
    }

    /// Always returns the deterministic 128-dim vector for compact SQLite storage and stable cosine math.
    /// System NLEmbedding distance is exposed via `systemDistance(between:and:)` for extra rerank boost.
    public func embed(_ text: String) -> [Float]? {
        fallback.embed(text)
    }

    public func systemSimilarity(between lhs: String, and rhs: String) -> Float {
        guard let nlEmbedding else { return 0 }
        let dist: NLDistance = lock.withLock {
            nlEmbedding.distance(between: lhs, and: rhs, distanceType: .cosine)
        }
        guard dist.isFinite else { return 0 }
        // Apple NLEmbedding cosine distance is in [0, 2]; convert to similarity in [-1, 1].
        return max(0, min(1, Float(1.0 - dist)))
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        var magA: Float = 0
        var magB: Float = 0
        let n = vDSP_Length(a.count)
        vDSP_dotpr(a, 1, b, 1, &dot, n)
        vDSP_dotpr(a, 1, a, 1, &magA, n)
        vDSP_dotpr(b, 1, b, 1, &magB, n)
        let denom = sqrt(magA) * sqrt(magB)
        guard denom > 1e-6 else { return 0 }
        return max(-1, min(1, dot / denom))
    }

    public static func encodeVector(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { buffer in
            Data(buffer: buffer)
        }
    }

    public static func decodeVector(_ data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Float>.stride
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self).prefix(count))
        }
    }
}
