import Foundation

public struct MCPServerConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var command: String
    public var arguments: [String]
    public var isEnabled: Bool

    public init(id: String = UUID().uuidString, name: String, command: String, arguments: [String] = [], isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.command = command
        self.arguments = arguments
        self.isEnabled = isEnabled
    }
}

public struct MCPDiscoveredTool: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(serverName)::\(name)" }
    public var serverName: String
    public var name: String
    public var description: String

    public init(serverName: String, name: String, description: String) {
        self.serverName = serverName
        self.name = name
        self.description = description
    }
}

public final class MCPClientConfigStore: @unchecked Sendable {
    private let fileURL: URL

    public static var defaultFileURL: URL {
        NearhandConfig.configDirectory.appendingPathComponent("mcp-servers.json")
    }

    public init(fileURL: URL = MCPClientConfigStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    public func load() -> [MCPServerConfig] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([MCPServerConfig].self, from: data)
        else { return [] }
        return decoded
    }

    public func save(_ servers: [MCPServerConfig]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(servers)
        try NearhandFileIO.writeAtomically(data, to: fileURL, mode: 0o600)
    }
}

public protocol MCPClientTransport: Sendable {
    func send(_ line: String) async throws -> String?
    func close()
}

public enum MCPClientError: LocalizedError {
    case unsafeCommand(String)
    case launchFailed(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .unsafeCommand(let cmd):
            return "Blocked unsafe MCP command '\(cmd)'."
        case .launchFailed(let msg):
            return "Failed to start MCP server: \(msg)"
        case .invalidResponse(let msg):
            return "MCP server returned invalid JSON-RPC: \(msg)"
        }
    }
}

/// Spawns a local MCP server process over stdio with strict argument handling (never via `/bin/sh`).
public final class StdioMCPClientTransport: MCPClientTransport, @unchecked Sendable {
    private let process: Process
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let lock = NSLock()
    private var buffer = Data()

    public init(config: MCPServerConfig) throws {
        let badChars = CharacterSet(charactersIn: ";|&`$><\n\r")
        if config.command.rangeOfCharacter(from: badChars) != nil {
            throw MCPClientError.unsafeCommand(config.command)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: config.command)
        proc.arguments = config.arguments
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
        } catch {
            throw MCPClientError.launchFailed(error.localizedDescription)
        }
        self.process = proc
    }

    public func send(_ line: String) async throws -> String? {
        lock.lock()
        stdinPipe.fileHandleForWriting.write(Data((line + "\n").utf8))
        lock.unlock()

        // Notifications do not expect a response.
        if line.contains("\"notifications/") { return nil }

        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let newlineRange = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: 0..<newlineRange)
                buffer.removeSubrange(0...newlineRange)
                return String(data: lineData, encoding: .utf8)
            }
            let chunk = stdoutPipe.fileHandleForReading.availableData
            if chunk.isEmpty {
                if !process.isRunning { return nil }
                usleep(15_000)
                continue
            }
            buffer.append(chunk)
        }
        throw MCPClientError.invalidResponse("Timed out waiting for response.")
    }

    public func close() {
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
        }
    }
}

/// Zero-leak MCP client allowing Nearhand to discover and call external local MCP tools
/// (GitHub, Notion, Linear, Slack, SQLite, etc.) with automatic `SecretLeakGuard` redaction.
public final class MCPClientBridge: @unchecked Sendable {
    private let serverName: String
    private let transport: MCPClientTransport
    private var nextID = 1
    private var initialized = false
    private let lock = NSLock()

    public init(serverName: String, transport: MCPClientTransport) {
        self.serverName = serverName
        self.transport = transport
    }

    deinit {
        transport.close()
    }

    public func initializeIfNeeded() async throws {
        let already = lock.withLock { initialized }
        if already { return }
        let id = allocateID()
        let req = encode(["jsonrpc": "2.0", "id": id, "method": "initialize", "params": [:] as [String: Any]])
        _ = try await transport.send(req)
        _ = try? await transport.send(encode(["jsonrpc": "2.0", "method": "notifications/initialized"]))
        lock.withLock { initialized = true }
    }

    public func listTools() async throws -> [MCPDiscoveredTool] {
        try await initializeIfNeeded()
        let id = allocateID()
        let req = encode(["jsonrpc": "2.0", "id": id, "method": "tools/list", "params": [:] as [String: Any]])
        guard let raw = try await transport.send(req),
              let data = raw.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let tools = result["tools"] as? [[String: Any]]
        else {
            throw MCPClientError.invalidResponse("Could not parse tools/list response.")
        }
        return tools.compactMap { entry in
            guard let name = entry["name"] as? String else { return nil }
            let desc = (entry["description"] as? String) ?? ""
            return MCPDiscoveredTool(serverName: serverName, name: name, description: desc)
        }
    }

    public func callTool(name: String, arguments: [String: Any] = [:], secretValues: [String] = []) async throws -> String {
        try await initializeIfNeeded()
        let id = allocateID()
        let req = encode([
            "jsonrpc": "2.0",
            "id": id,
            "method": "tools/call",
            "params": ["name": name, "arguments": arguments],
        ])
        guard let raw = try await transport.send(req),
              let data = raw.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any]
        else {
            throw MCPClientError.invalidResponse("Could not parse tools/call response.")
        }
        let text: String
        if let content = result["content"] as? [[String: Any]] {
            text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        } else {
            text = raw
        }
        let findings = SecretLeakGuard.scan(text, customSecrets: secretValues)
        return SecretLeakGuard.redact(text, findings: findings)
    }

    private func allocateID() -> Int {
        lock.withLock {
            let current = nextID
            nextID += 1
            return current
        }
    }

    private func encode(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8)
        else { return "{}" }
        return str
    }
}
