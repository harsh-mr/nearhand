import Foundation

/// Optional local-only AI provider used for tie-breaking or field extraction when deterministic lookup isn't enough.
public protocol LocalBrainProvider: Sendable {
    var name: String { get }
    func rerank(context: ScreenContextSnapshot, candidates: [MemoryItem]) async -> [String]
}

/// Zero-latency default provider requiring zero downloaded weights.
public struct DeterministicBrain: LocalBrainProvider {
    public let name = "Instant Local Rules"

    public init() {}

    public func rerank(context: ScreenContextSnapshot, candidates: [MemoryItem]) async -> [String] {
        candidates.map(\.id)
    }
}

public enum LocalBrainError: LocalizedError {
    case nonLoopbackEndpointRejected(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .nonLoopbackEndpointRejected(let host):
            return "Blocked non-local AI endpoint '\(host)'. Nearhand only allows localhost / 127.0.0.1."
        case .invalidResponse:
            return "Local model returned an unexpected response."
        }
    }
}

/// Optional loopback client for a local OpenAI-compatible server (e.g. MLX / Ollama running Gemma 4 E2B).
/// Strictly refuses any non-loopback host so data can never leave the Mac.
public struct LoopbackLLMBrain: LocalBrainProvider {
    public let name: String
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

    public func rerank(context: ScreenContextSnapshot, candidates: [MemoryItem]) async -> [String] {
        guard candidates.count > 1 else { return candidates.map(\.id) }
        let chatURL = endpoint.appendingPathComponent("v1/chat/completions")
        let candidateLines = candidates.enumerated().map { idx, item in
            "\(idx): \(item.title) [\(item.kind.rawValue)] — \(item.subtitle)"
        }.joined(separator: "\n")

        let prompt = """
        Pick the best item index for what the user needs to paste right now. Reply with comma-separated indices only.
        App: \(context.appName) | Title: \(context.windowTitle) | Field: \(context.focusedLabel) \(context.focusedPlaceholder)
        Items:
        \(candidateLines)
        """

        let body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "max_tokens": 24,
            "messages": [
                ["role": "system", "content": "Return only ranked integer indices like 1,0,2."],
                ["role": "user", "content": prompt],
            ],
        ]

        var request = URLRequest(url: chatURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 1.5
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String
            else {
                return candidates.map(\.id)
            }
            let indices = content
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
        } catch {
            return candidates.map(\.id)
        }
    }
}
