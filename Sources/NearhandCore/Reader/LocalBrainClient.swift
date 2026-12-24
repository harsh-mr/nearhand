import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Unified local-only AI provider powering Smart Paste reranking, meeting briefs, field extraction,
/// and the multi-step local agent loop. Zero remote endpoints are ever permitted.
public protocol LocalBrainProvider: Sendable {
    var name: String { get }
    var isLLMBacked: Bool { get }
    func complete(system: String, prompt: String, maxTokens: Int) async throws -> String
    func rerank(context: ScreenContextSnapshot, candidates: [MemoryItem]) async -> [String]
    func extractBestValue(context: ScreenContextSnapshot, candidateText: String) async -> String?
}

public extension LocalBrainProvider {
    func extractBestValue(context: ScreenContextSnapshot, candidateText: String) async -> String? {
        guard isLLMBacked else { return nil }
        let prompt = """
        Extract ONLY the exact short value to paste (no explanation, no quotes) for this field.
        App: \(context.appName) | Window: \(context.windowTitle) | Field: \(context.focusedLabel) \(context.focusedPlaceholder)
        Source text:
        \(String(candidateText.prefix(2000)))
        """
        guard let raw = try? await complete(
            system: "Output only the exact requested value, nothing else.",
            prompt: prompt,
            maxTokens: 64
        ) else { return nil }
        let cleaned = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`")))
        return cleaned.isEmpty ? nil : cleaned
    }
}

public enum LocalBrainError: LocalizedError {
    case nonLoopbackEndpointRejected(String)
    case invalidResponse
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .nonLoopbackEndpointRejected(let host):
            return "Blocked non-local AI endpoint '\(host)'. Nearhand only allows localhost / 127.0.0.1."
        case .invalidResponse:
            return "Local model returned an unexpected response."
        case .unavailable(let reason):
            return reason
        }
    }
}

/// Zero-latency default provider requiring zero downloaded weights.
public struct DeterministicBrain: LocalBrainProvider {
    public let name = "Instant Local Rules"
    public let isLLMBacked = false

    public init() {}

    public func complete(system: String, prompt: String, maxTokens: Int) async throws -> String {
        throw LocalBrainError.unavailable("No local LLM backend is active.")
    }

    public func rerank(context: ScreenContextSnapshot, candidates: [MemoryItem]) async -> [String] {
        candidates.map(\.id)
    }
}

#if canImport(FoundationModels)
/// Zero-download on-device Apple Intelligence LLM (macOS 26+).
@available(macOS 26.0, *)
public struct AppleFoundationBrain: LocalBrainProvider {
    public let name = "Apple FoundationModels (On-Device)"
    public let isLLMBacked = true

    public init() {}

    public static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability {
            return true
        }
        return false
    }

    public static var availabilitySummary: String {
        switch SystemLanguageModel.default.availability {
        case .available:
            return "Ready (Apple Intelligence on-device)"
        case .unavailable(let reason):
            return "Unavailable (\(String(describing: reason)))"
        @unknown default:
            return "Unavailable"
        }
    }

    public func complete(system: String, prompt: String, maxTokens: Int = 512) async throws -> String {
        guard Self.isAvailable else {
            throw LocalBrainError.unavailable(Self.availabilitySummary)
        }
        let session = LanguageModelSession(instructions: system)
        let response = try await session.respond(to: prompt)
        return response.content
    }

    public func rerank(context: ScreenContextSnapshot, candidates: [MemoryItem]) async -> [String] {
        guard candidates.count > 1, Self.isAvailable else { return candidates.map(\.id) }
        let candidateLines = candidates.enumerated().map { idx, item in
            "\(idx): \(item.title) [\(item.kind.rawValue)] — \(item.subtitle)"
        }.joined(separator: "\n")

        let prompt = """
        Rank the best candidate indices for what the user wants to paste. Reply with comma-separated integers only (e.g. 1,0,2).
        App: \(context.appName) | Title: \(context.windowTitle) | Field: \(context.focusedLabel) \(context.focusedPlaceholder)
        Candidates:
        \(candidateLines)
        """
        guard let output = try? await complete(
            system: "Return only comma-separated integer indices.",
            prompt: prompt,
            maxTokens: 24
        ) else { return candidates.map(\.id) }
        return BrainRankingParser.parseOrderedIDs(from: output, candidates: candidates)
    }
}
#endif

/// Optional loopback client for a local OpenAI-compatible server (Ollama, MLX, llama-server running Gemma 4 E2B / Qwen).
/// Strictly refuses any non-loopback host so data can never leave the Mac.
public struct LoopbackLLMBrain: LocalBrainProvider {
    public let name: String
    public let isLLMBacked = true
    public let endpoint: URL
    public let model: String

    public init(endpointString: String, model: String = "gemma4:e2b") throws {
        guard let url = URL(string: endpointString), let host = url.host?.lowercased(),
              Self.isLoopbackHost(host)
        else {
            throw LocalBrainError.nonLoopbackEndpointRejected(endpointString)
        }
        self.endpoint = url
        self.model = model
        self.name = "Local Loopback (\(model))"
    }

    public static func isLoopbackHost(_ host: String) -> Bool {
        host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    public func isReachable(timeout: TimeInterval = 0.8) async -> Bool {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse) != nil
        } catch {
            return false
        }
    }

    public func complete(system: String, prompt: String, maxTokens: Int = 512) async throws -> String {
        let chatURL = endpoint.appendingPathComponent("v1/chat/completions")
        let body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "max_tokens": maxTokens,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": prompt],
            ],
        ]

        var request = URLRequest(url: chatURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String
        else {
            throw LocalBrainError.invalidResponse
        }
        return content
    }

    public func rerank(context: ScreenContextSnapshot, candidates: [MemoryItem]) async -> [String] {
        guard candidates.count > 1 else { return candidates.map(\.id) }
        let candidateLines = candidates.enumerated().map { idx, item in
            "\(idx): \(item.title) [\(item.kind.rawValue)] — \(item.subtitle)"
        }.joined(separator: "\n")

        let prompt = """
        Pick the best item index for what the user needs to paste right now. Reply with comma-separated indices only.
        App: \(context.appName) | Title: \(context.windowTitle) | Field: \(context.focusedLabel) \(context.focusedPlaceholder)
        Items:
        \(candidateLines)
        """
        guard let content = try? await complete(
            system: "Return only ranked integer indices like 1,0,2.",
            prompt: prompt,
            maxTokens: 24
        ) else {
            return candidates.map(\.id)
        }
        return BrainRankingParser.parseOrderedIDs(from: content, candidates: candidates)
    }
}

/// Composes all available local AI backends cleanly:
/// 1. Configured Loopback LLM (Ollama / MLX / Gemma 4 E2B on 127.0.0.1)
/// 2. Apple FoundationModels (macOS 26+ on-device Apple Intelligence)
/// 3. Instant Deterministic Fallback (0 ms)
public final class UnifiedLocalBrain: LocalBrainProvider, @unchecked Sendable {
    private let loopback: LoopbackLLMBrain?
    private let fallback = DeterministicBrain()
    private let lock = NSLock()
    private var lastActiveName: String = "Instant Local Rules"

    public init(endpoint: String? = nil, model: String = "gemma4:e2b") {
        if let endpoint, !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.loopback = try? LoopbackLLMBrain(endpointString: endpoint, model: model)
        } else {
            self.loopback = nil
        }
        self.lastActiveName = Self.detectPreferredName(loopback: self.loopback)
    }

    public var name: String {
        lock.withLock { lastActiveName }
    }

    public var isLLMBacked: Bool {
        if loopback != nil { return true }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), AppleFoundationBrain.isAvailable {
            return true
        }
        #endif
        return false
    }

    public func statusDescription() -> String {
        var parts: [String] = []
        if let loopback {
            parts.append("Loopback configured: \(loopback.model) at \(loopback.endpoint.host ?? "127.0.0.1")")
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            parts.append("Apple FoundationModels: \(AppleFoundationBrain.availabilitySummary)")
        }
        #endif
        parts.append("Fallback: Instant Local Rules (always ready)")
        return parts.joined(separator: " · ")
    }

    public func complete(system: String, prompt: String, maxTokens: Int = 512) async throws -> String {
        if let loopback, await loopback.isReachable(timeout: 0.4) {
            if let text = try? await loopback.complete(system: system, prompt: prompt, maxTokens: maxTokens) {
                lock.withLock { lastActiveName = loopback.name }
                return text
            }
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), AppleFoundationBrain.isAvailable {
            let apple = AppleFoundationBrain()
            if let text = try? await apple.complete(system: system, prompt: prompt, maxTokens: maxTokens) {
                lock.withLock { lastActiveName = apple.name }
                return text
            }
        }
        #endif
        lock.withLock { lastActiveName = fallback.name }
        return try await fallback.complete(system: system, prompt: prompt, maxTokens: maxTokens)
    }

    public func rerank(context: ScreenContextSnapshot, candidates: [MemoryItem]) async -> [String] {
        guard candidates.count > 1 else { return candidates.map(\.id) }
        if let loopback, await loopback.isReachable(timeout: 0.4) {
            lock.withLock { lastActiveName = loopback.name }
            return await loopback.rerank(context: context, candidates: candidates)
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), AppleFoundationBrain.isAvailable {
            let apple = AppleFoundationBrain()
            lock.withLock { lastActiveName = apple.name }
            return await apple.rerank(context: context, candidates: candidates)
        }
        #endif
        lock.withLock { lastActiveName = fallback.name }
        return await fallback.rerank(context: context, candidates: candidates)
    }

    private static func detectPreferredName(loopback: LoopbackLLMBrain?) -> String {
        if let loopback { return loopback.name }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), AppleFoundationBrain.isAvailable {
            return "Apple FoundationModels (On-Device)"
        }
        #endif
        return "Instant Local Rules"
    }
}

public enum BrainRankingParser {
    public static func parseOrderedIDs(from raw: String, candidates: [MemoryItem]) -> [String] {
        let indices = raw
            .components(separatedBy: CharacterSet.decimalDigits.inverted)
            .compactMap { Int($0) }
            .filter { $0 >= 0 && $0 < candidates.count }
        var seen = Set<String>()
        var ordered: [String] = []
        for idx in indices {
            let id = candidates[idx].id
            if seen.insert(id).inserted { ordered.append(id) }
        }
        for item in candidates where seen.insert(item.id).inserted {
            ordered.append(item.id)
        }
        return ordered
    }
}
