import Foundation

/// Combines IntentEngine, SQLiteStore, and PersonalVault metadata to return the top 1–3 Suggestions
/// without ever reading password fields or decrypting Touch ID secrets before user approval.
public final class SuggestionRanker {
    private let store: SQLiteStore
    private let vault: PersonalVault

    public init(store: SQLiteStore, vault: PersonalVault) {
        self.store = store
        self.vault = vault
    }

    public func suggest(for context: ScreenContextSnapshot, limit: Int = 3) -> (intent: PasteIntent, suggestions: [Suggestion]) {
        // Hard privacy stop: never suggest into password fields or blocked apps.
        if context.isBlockedApp || context.isSecureField {
            return (.genericQuery(terms: []), [])
        }

        let intent = IntentEngine.classify(context)
        let candidates = fetchCandidates(for: intent)
        let ranked = scoreAndBuild(candidates: candidates, intent: intent, context: context)
        return (intent, Array(ranked.prefix(max(1, limit))))
    }

    /// Runs instant hybrid search first, then lets an active local AI brain rerank ambiguous results.
    public func suggestAsync(
        for context: ScreenContextSnapshot,
        brain: LocalBrainProvider,
        limit: Int = 3
    ) async -> (intent: PasteIntent, suggestions: [Suggestion]) {
        let baseline = suggest(for: context, limit: max(limit, 5))
        guard baseline.suggestions.count > 1, brain.isLLMBacked else {
            return (baseline.intent, Array(baseline.suggestions.prefix(max(1, limit))))
        }
        let scoreGap = baseline.suggestions[0].score - baseline.suggestions[1].score
        let shouldRerank: Bool = {
            if case .genericQuery = baseline.intent { return true }
            return scoreGap < 15
        }()
        guard shouldRerank else {
            return (baseline.intent, Array(baseline.suggestions.prefix(max(1, limit))))
        }
        let orderedIDs = await brain.rerank(context: context, candidates: baseline.suggestions.map(\.item))
        let byID = Dictionary(uniqueKeysWithValues: baseline.suggestions.map { ($0.item.id, $0) })
        let reordered = orderedIDs.compactMap { byID[$0] }
        return (baseline.intent, Array(reordered.prefix(max(1, limit))))
    }

    private func fetchCandidates(for intent: PasteIntent) -> [MemoryItem] {
        var collected: [MemoryItem] = []
        var seen = Set<String>()

        func appendUnique(_ items: [MemoryItem]) {
            for item in items where seen.insert(item.id).inserted {
                collected.append(item)
            }
        }

        switch intent {
        case .flightPNR(let airline):
            appendUnique((try? store.list(kinds: [.travelPNR], limit: 15)) ?? [])
            if let airline {
                appendUnique((try? store.hybridSearch(query: airline, kinds: [.document, .clipboard, .snippet], limit: 8)) ?? [])
            }
            appendUnique((try? store.hybridSearch(query: "pnr flight booking", limit: 8)) ?? [])

        case .address:
            appendUnique((try? store.hybridSearch(query: "address home shipping billing mailing", kinds: [.personalFact, .contact, .snippet], limit: 12)) ?? [])
            appendUnique((try? store.list(kinds: [.personalFact], limit: 12)) ?? [])

        case .email:
            appendUnique((try? store.hybridSearch(query: "email mail", kinds: [.contact, .personalFact, .snippet], limit: 12)) ?? [])

        case .phone:
            appendUnique((try? store.hybridSearch(query: "phone mobile number", kinds: [.contact, .personalFact, .snippet], limit: 12)) ?? [])

        case .identity(let kind):
            if let kind {
                appendUnique((try? store.hybridSearch(query: kind, kinds: [.personalFact, .document], limit: 12)) ?? [])
            }
            appendUnique((try? store.list(kinds: [.personalFact], limit: 12)) ?? [])

        case .invoice(let vendor):
            if let vendor {
                appendUnique((try? store.hybridSearch(query: "\(vendor) invoice receipt", kinds: [.invoice, .document], limit: 12)) ?? [])
            }
            appendUnique((try? store.list(kinds: [.invoice], limit: 15)) ?? [])
            appendUnique((try? store.hybridSearch(query: "invoice receipt bill", kinds: [.document], limit: 8)) ?? [])

        case .documentAttachment(let topic):
            if let topic {
                appendUnique((try? store.hybridSearch(query: topic, kinds: [.document, .invoice], limit: 12)) ?? [])
            }
            appendUnique((try? store.list(kinds: [.document, .invoice], limit: 15)) ?? [])

        case .bankOrPayment:
            appendUnique((try? store.hybridSearch(query: "bank upi ifsc account iban payment", kinds: [.personalFact, .snippet], limit: 12)) ?? [])

        case .genericQuery(let terms):
            if !terms.isEmpty {
                appendUnique((try? store.hybridSearch(query: terms.joined(separator: " "), limit: 12)) ?? [])
            }
            appendUnique((try? store.list(limit: 12)) ?? [])
        }

        return collected
    }

    private func scoreAndBuild(
        candidates: [MemoryItem],
        intent: PasteIntent,
        context: ScreenContextSnapshot
    ) -> [Suggestion] {
        let contextLower = context.combinedTextForIntent.lowercased()
        let scored = candidates.compactMap { item -> Suggestion? in
            let score = computeScore(item: item, intent: intent, contextLower: contextLower)
            guard score > 0 else { return nil }
            return buildSuggestion(item: item, intent: intent, score: score)
        }
        return scored.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.001 { return lhs.score > rhs.score }
            return lhs.item.updatedAt > rhs.item.updatedAt
        }
    }

    private func computeScore(item: MemoryItem, intent: PasteIntent, contextLower: String) -> Double {
        let blob = "\(item.title) \(item.subtitle) \(item.tags.joined(separator: " ")) \(item.extractedFields.values.joined(separator: " "))".lowercased()
        var score = 0.0

        // Vault items get a gentle priority boost because they are intentionally curated.
        if item.source == .vault { score += 12 }

        // Recency tie-breaker (up to +10 pts for items updated within 7 days).
        let ageDays = max(0, Date().timeIntervalSince(item.updatedAt) / 86_400)
        score += max(0, 10 - ageDays * 0.5)

        switch intent {
        case .flightPNR(let airline):
            if item.kind == .travelPNR { score += 60 }
            if let airline, blob.contains(airline.lowercased()) { score += 30 }
            if blob.contains("pnr") || blob.contains("flight") { score += 10 }

        case .address:
            if item.kind == .personalFact && blob.contains("address") { score += 70 }
            if blob.contains("home") { score += 15 }
            if item.source == .contacts && blob.contains("address") { score += 45 }

        case .email:
            if blob.contains("email") { score += 65 }

        case .phone:
            if blob.contains("phone") || blob.contains("mobile") { score += 65 }

        case .identity(let kind):
            if item.kind == .personalFact { score += 40 }
            if let kind, blob.contains(kind.lowercased()) { score += 50 }

        case .invoice(let vendor):
            if item.kind == .invoice { score += 60 }
            if item.filePath != nil { score += 15 }
            if let vendor, blob.contains(vendor.lowercased()) { score += 35 }
            if blob.contains("invoice") || blob.contains("receipt") { score += 12 }

        case .documentAttachment(let topic):
            if item.filePath != nil { score += 45 }
            if item.kind == .document { score += 20 }
            if let topic {
                let words = topic.lowercased().split(separator: " ")
                for word in words where blob.contains(word) {
                    score += 40
                }
            }

        case .bankOrPayment:
            if item.kind == .personalFact { score += 30 }
            if blob.contains("bank") || blob.contains("upi") || blob.contains("ifsc") || blob.contains("iban") {
                score += 60
            }

        case .genericQuery(let terms):
            score += 5
            for term in terms where blob.contains(term) {
                score += 18
            }
        }

        // Extra boost if window/chat specifically mentions words from the item title.
        let titleWords = item.title.lowercased().split(separator: " ").filter { $0.count >= 4 }
        for word in titleWords where contextLower.contains(word) {
            score += 6
        }

        return score
    }

    private func buildSuggestion(item: MemoryItem, intent: PasteIntent, score: Double) -> Suggestion? {
        let shouldAttachFile: Bool = {
            guard item.filePath != nil else { return false }
            switch intent {
            case .invoice, .documentAttachment:
                return true
            default:
                return item.kind == .document || item.kind == .invoice
            }
        }()

        let payload: InsertPayload
        if shouldAttachFile, let filePath = item.filePath {
            payload = .fileURL(URL(fileURLWithPath: filePath))
        } else if item.requiresTouchID {
            payload = .text("")
        } else {
            payload = .text(item.value)
        }

        let displayValue: String
        if item.requiresTouchID && !payload.isFile {
            displayValue = PersonalVault.lockedPlaceholder
        } else if payload.isFile, let path = item.filePath {
            let name = URL(fileURLWithPath: path).lastPathComponent
            displayValue = item.subtitle.isEmpty ? name : "\(name) · \(item.subtitle)"
        } else {
            displayValue = item.value
        }

        let reason: String
        switch intent {
        case .flightPNR:
            reason = item.sourceLabel
        case .invoice:
            reason = item.extractedFields["amount"].map { "\(item.sourceLabel) · \($0)" } ?? item.sourceLabel
        case .documentAttachment:
            reason = "Attach file · \(item.sourceLabel)"
        default:
            reason = item.sourceLabel
        }

        return Suggestion(
            id: item.id,
            item: item,
            displayTitle: item.title,
            displayValue: displayValue,
            insertPayload: payload,
            reason: reason,
            score: score,
            requiresTouchID: item.requiresTouchID
        )
    }

    /// Resolves the actual plaintext payload for an approved suggestion (fetching from encrypted Vault only after Touch ID).
    public func resolveApprovedPayload(for suggestion: Suggestion) -> InsertPayload? {
        if case .fileURL(let url) = suggestion.insertPayload {
            return .fileURL(url)
        }
        if suggestion.item.source == .vault,
           let vaultID = suggestion.item.extractedFields["vaultEntryID"],
           let entry = vault.entry(id: vaultID)
        {
            if let filePath = entry.filePath, entry.category == .pinnedFile {
                return .fileURL(URL(fileURLWithPath: filePath))
            }
            return .text(entry.value)
        }
        return suggestion.insertPayload
    }
}
