import Foundation
import Network

public struct BrowserCapturePayload: Codable, Equatable, Sendable {
    public var url: String
    public var title: String
    public var text: String
    public var activeFieldLabel: String?
    public var activeFieldPlaceholder: String?

    public init(
        url: String,
        title: String,
        text: String,
        activeFieldLabel: String? = nil,
        activeFieldPlaceholder: String? = nil
    ) {
        self.url = url
        self.title = title
        self.text = text
        self.activeFieldLabel = activeFieldLabel
        self.activeFieldPlaceholder = activeFieldPlaceholder
    }
}

public enum LocalBridgeError: LocalizedError {
    case nonLoopbackHostRejected(String)
    case unauthorized
    case invalidPayload

    public var errorDescription: String? {
        switch self {
        case .nonLoopbackHostRejected(let host):
            return "Refused to bind Local Bridge on non-loopback host '\(host)'."
        case .unauthorized:
            return "Invalid or missing Nearhand local bridge token."
        case .invalidPayload:
            return "Malformed capture payload."
        }
    }
}

/// Strictly loopback (127.0.0.1) HTTP bridge for the optional local Chrome extension.
/// Accepts authenticated page/form captures from Gmail/web portals and indexes PNRs/invoices locally.
public final class LocalBridgeServer: @unchecked Sendable {
    private let store: SQLiteStore
    private let port: UInt16
    private let authToken: String
    private let queue = DispatchQueue(label: "com.nearhand.local-bridge", qos: .utility)
    private var listener: NWListener?
    private let lock = NSLock()
    private var latestContext: BrowserCapturePayload?

    public var onCaptureIndexed: ((Int) -> Void)?

    public init(store: SQLiteStore, port: UInt16 = 47821, authToken: String) {
        self.store = store
        self.port = port
        self.authToken = authToken
    }

    deinit {
        stop()
    }

    public static func validateBindHost(_ host: String) throws {
        let lower = host.lowercased()
        guard lower == "127.0.0.1" || lower == "::1" || lower == "localhost" else {
            throw LocalBridgeError.nonLoopbackHostRejected(host)
        }
    }

    public func latestBrowserContext() -> BrowserCapturePayload? {
        lock.lock()
        defer { lock.unlock() }
        return latestContext
    }

    public func start(bindHost: String = "127.0.0.1") throws {
        try Self.validateBindHost(bindHost)
        stop()

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(bindHost),
            port: NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: 47821)
        )
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection: connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    /// Pure request handler (testable without opening sockets).
    public func processCapture(token: String?, body: Data) throws -> Int {
        guard let token, Self.constantTimeEquals(token, authToken) else {
            throw LocalBridgeError.unauthorized
        }
        guard let payload = try? JSONDecoder().decode(BrowserCapturePayload.self, from: body) else {
            throw LocalBridgeError.invalidPayload
        }

        lock.lock()
        latestContext = payload
        lock.unlock()

        let syntheticURL = URL(fileURLWithPath: "/chrome/\(DocumentExtractor.stableID(prefix: "tab", path: payload.url)).txt")
        let combined = "\(payload.title)\n\(payload.url)\n\(payload.text)"
        let extracted = DocumentExtractor.extractItems(
            fromText: combined,
            fileURL: syntheticURL,
            source: .chromeExtension
        )

        var saved = 0
        for var item in extracted where item.kind == .travelPNR || item.kind == .invoice {
            item.filePath = nil
            item.source = .chromeExtension
            item.sourceLabel = "Chrome · \(String(payload.title.prefix(40)))"
            try store.upsert(item, searchableBody: combined)
            saved += 1
        }
        if saved > 0 {
            onCaptureIndexed?(saved)
        }
        return saved
    }

    public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(aBytes, bBytes) {
            diff |= x ^ y
        }
        return diff == 0
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, _, _ in
            guard let self, let data else {
                connection.cancel()
                return
            }
            let response = self.handleRawHTTP(data)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    private func handleRawHTTP(_ data: Data) -> Data {
        guard let raw = String(data: data, encoding: .utf8),
              let separator = raw.range(of: "\r\n\r\n")
        else {
            return httpResponse(status: "400 Bad Request", body: #"{"error":"bad_request"}"#)
        }
        let headerPart = String(raw[..<separator.lowerBound])
        let bodyPart = String(raw[separator.upperBound...])
        let lines = headerPart.components(separatedBy: "\r\n")
        let requestLine = lines.first ?? ""

        if requestLine.hasPrefix("OPTIONS ") {
            return httpResponse(status: "204 No Content", body: "")
        }
        if requestLine.hasPrefix("GET /health") {
            return httpResponse(status: "200 OK", body: #"{"ok":true,"app":"nearhand"}"#)
        }
        guard requestLine.hasPrefix("POST /v1/capture") else {
            return httpResponse(status: "404 Not Found", body: #"{"error":"not_found"}"#)
        }

        var token: String?
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("x-nearhand-token:") {
                token = line.dropFirst("x-nearhand-token:".count).trimmingCharacters(in: .whitespaces)
            }
        }

        do {
            let count = try processCapture(token: token, body: Data(bodyPart.utf8))
            return httpResponse(status: "200 OK", body: "{\"ok\":true,\"indexed\":\(count)}")
        } catch LocalBridgeError.unauthorized {
            return httpResponse(status: "401 Unauthorized", body: #"{"error":"unauthorized"}"#)
        } catch {
            return httpResponse(status: "400 Bad Request", body: #"{"error":"invalid_payload"}"#)
        }
    }

    private func httpResponse(status: String, body: String) -> Data {
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json",
            "Content-Length: \(body.utf8.count)",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Headers: Content-Type, X-Nearhand-Token",
            "Access-Control-Allow-Methods: GET, POST, OPTIONS",
            "Connection: close",
            "",
            body,
        ].joined(separator: "\r\n")
        return Data(headers.utf8)
    }
}
