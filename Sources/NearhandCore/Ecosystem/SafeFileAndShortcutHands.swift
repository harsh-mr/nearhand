import Foundation

public struct FileMoveProposal: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var sourcePath: String
    public var destinationPath: String
    public var category: String
    public var reason: String

    public init(id: String = UUID().uuidString, sourcePath: String, destinationPath: String, category: String, reason: String) {
        self.id = id
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.category = category
        self.reason = reason
    }
}

public enum FileOrganizerError: LocalizedError {
    case approvalRequired
    case protectedPath(String)

    public var errorDescription: String? {
        switch self {
        case .approvalRequired:
            return "File organization requires approval before moving files."
        case .protectedPath(let path):
            return "Refused to touch protected path '\(path)'."
        }
    }
}

/// Safe, undoable local file organizer. Always previews before moving and blocks system/secret paths.
public final class FileOrganizerHand: @unchecked Sendable {
    private let lock = NSLock()
    private var lastBatch: [(movedFrom: URL, movedTo: URL)] = []

    public init() {}

    public static func isProtectedPath(_ path: String) -> Bool {
        let lower = (path as NSString).expandingTildeInPath.lowercased()
        let blockedPrefixes = ["/system", "/library", "/usr", "/bin", "/sbin", "/etc", "/private/etc"]
        if blockedPrefixes.contains(where: { lower == $0 || lower.hasPrefix($0 + "/") }) {
            return true
        }
        let blockedSubstrings = [
            "/.ssh", "/.aws", "/.gnupg", "/.config", "/keychains",
            "vault.enc", "id_rsa", "id_ed25519",
        ]
        if blockedSubstrings.contains(where: { lower.contains($0) }) {
            return true
        }
        let name = URL(fileURLWithPath: lower).lastPathComponent
        return name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".pem") || name.hasSuffix(".key") || name.hasSuffix(".p12")
    }

    /// Scans loose top-level files in `folder` and returns proposed moves without modifying disk.
    public func previewOrganize(folder: URL) -> [FileMoveProposal] {
        guard !Self.isProtectedPath(folder.path),
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: folder,
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles]
              )
        else { return [] }

        var proposals: [FileMoveProposal] = []
        for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard !Self.isProtectedPath(url.path) else { continue }
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile else { continue }
            guard let (category, reason) = classify(url: url) else { continue }

            let destDir = folder.appendingPathComponent(category, isDirectory: true)
            let destURL = destDir.appendingPathComponent(url.lastPathComponent)
            proposals.append(FileMoveProposal(
                sourcePath: url.path,
                destinationPath: destURL.path,
                category: category,
                reason: reason
            ))
        }
        return proposals
    }

    /// Executes approved moves without overwriting collisions and saves undo history.
    @discardableResult
    public func applyProposals(
        _ proposals: [FileMoveProposal],
        approved: Bool,
        auditLog: ControlAuditLog
    ) throws -> [FileMoveProposal] {
        guard approved else { throw FileOrganizerError.approvalRequired }
        let fm = FileManager.default
        var applied: [FileMoveProposal] = []
        var undoEntries: [(URL, URL)] = []

        for prop in proposals {
            if Self.isProtectedPath(prop.sourcePath) || Self.isProtectedPath(prop.destinationPath) {
                throw FileOrganizerError.protectedPath(prop.sourcePath)
            }
            let src = URL(fileURLWithPath: prop.sourcePath)
            guard fm.fileExists(atPath: src.path) else { continue }

            let rawDest = URL(fileURLWithPath: prop.destinationPath)
            try fm.createDirectory(at: rawDest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let finalDest = uniqueDestination(for: rawDest)

            try fm.moveItem(at: src, to: finalDest)
            undoEntries.append((src, finalDest))
            applied.append(FileMoveProposal(
                id: prop.id,
                sourcePath: src.path,
                destinationPath: finalDest.path,
                category: prop.category,
                reason: prop.reason
            ))
            auditLog.record(ControlAuditEntry(
                request: "organize_downloads",
                actionSummary: "Move \(src.lastPathComponent) → \(prop.category)/\(finalDest.lastPathComponent)",
                targetApp: "Finder",
                outcome: "moved"
            ))
        }

        if !undoEntries.isEmpty {
            lock.withLock { lastBatch = undoEntries }
        }
        return applied
    }

    /// Restores files moved in the most recent `applyProposals` call.
    @discardableResult
    public func undoLastBatch(auditLog: ControlAuditLog) -> Int {
        let batch = lock.withLock { () -> [(URL, URL)] in
            let current = lastBatch
            lastBatch = []
            return current
        }
        let fm = FileManager.default
        var restored = 0
        for (original, movedTo) in batch.reversed() {
            guard fm.fileExists(atPath: movedTo.path) else { continue }
            let target = uniqueDestination(for: original)
            if (try? fm.moveItem(at: movedTo, to: target)) != nil {
                restored += 1
                auditLog.record(ControlAuditEntry(
                    request: "undo_organize",
                    actionSummary: "Restore \(movedTo.lastPathComponent)",
                    targetApp: "Finder",
                    outcome: "restored"
                ))
            }
        }
        return restored
    }

    private func classify(url: URL) -> (String, String)? {
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()

        let receiptTerms = ["invoice", "receipt", "bill", "uber", "ola", "lyft", "stripe", "gst", "reimburse", "expense"]
        if receiptTerms.contains(where: { name.contains($0) }) {
            return ("Receipts", "Receipt/invoice keyword")
        }

        let travelTerms = ["ticket", "boarding", "itinerary", "pnr", "flight", "indigo", "vistara", "airindia", "hotel", "airbnb", "booking"]
        if travelTerms.contains(where: { name.contains($0) }) {
            return ("Travel", "Travel/booking keyword")
        }

        if name.contains("screenshot") || name.contains("screen shot") || name.contains("screen recording") {
            return ("Screenshots", "Screenshot file")
        }

        if ["zip", "tar", "gz", "7z", "rar", "dmg", "pkg"].contains(ext) {
            return ("Archives", "Archive/installer extension")
        }

        if ["pdf", "doc", "docx", "pages", "txt", "md", "rtf", "xls", "xlsx", "csv", "ppt", "pptx"].contains(ext) {
            return ("Documents", "Document extension")
        }

        return nil
    }

    private func uniqueDestination(for url: URL) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { return url }
        let dir = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var counter = 2
        while counter < 500 {
            let candidateName = ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            counter += 1
        }
        return dir.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(6)).\(ext)")
    }
}

/// Safe wrapper around macOS Apple Shortcuts (`/usr/bin/shortcuts`). Always requires approval before running.
public final class ShortcutsHand: @unchecked Sendable {
    public init() {}

    public func listShortcuts() -> [String] {
        let binary = "/usr/bin/shortcuts"
        guard FileManager.default.isExecutableFile(atPath: binary) else { return [] }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = ["list"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let deadline = Date().addingTimeInterval(5)
            while proc.isRunning && Date() < deadline { usleep(20_000) }
            if proc.isRunning { proc.terminate(); return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            return text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        } catch {
            return []
        }
    }

    public func runShortcut(
        name: String,
        input: String? = nil,
        approved: Bool,
        secretValues: [String],
        auditLog: ControlAuditLog
    ) -> AgentToolOutput {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            return AgentToolOutput(text: "Error: missing Apple Shortcut name.")
        }
        guard approved else {
            return AgentToolOutput(
                text: "Paused before running Apple Shortcut '\(cleanName)'.",
                requiresApproval: true,
                approvalReason: "Apple Shortcuts can trigger arbitrary automations on your Mac."
            )
        }
        let binary = "/usr/bin/shortcuts"
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            return AgentToolOutput(text: "macOS Shortcuts CLI not available.")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = ["run", cleanName]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        if let input, !input.isEmpty {
            let inPipe = Pipe()
            proc.standardInput = inPipe
            inPipe.fileHandleForWriting.write(Data(input.utf8))
            try? inPipe.fileHandleForWriting.close()
        }

        do {
            try proc.run()
            let deadline = Date().addingTimeInterval(15)
            while proc.isRunning && Date() < deadline { usleep(50_000) }
            if proc.isRunning {
                proc.terminate()
                return AgentToolOutput(text: "Shortcut '\(cleanName)' timed out after 15s.")
            }
            let rawOut = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let rawErr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let combined = (rawOut.isEmpty ? rawErr : rawOut).trimmingCharacters(in: .whitespacesAndNewlines)
            let findings = SecretLeakGuard.scan(combined, customSecrets: secretValues)
            let safe = SecretLeakGuard.redact(combined, findings: findings)
            auditLog.record(ControlAuditEntry(request: "run_shortcut", actionSummary: cleanName, targetApp: "Shortcuts", outcome: proc.terminationStatus == 0 ? "ok" : "exit \(proc.terminationStatus)"))
            return AgentToolOutput(text: safe.isEmpty ? "Ran Apple Shortcut '\(cleanName)'." : safe)
        } catch {
            return AgentToolOutput(text: "Failed to run Shortcut '\(cleanName)': \(error.localizedDescription)")
        }
    }
}
