import Foundation
import Speech

// MARK: - Meeting Models

public struct MeetingSegment: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var speaker: String
    public var text: String
    public var timestampSeconds: Double

    public init(id: String = UUID().uuidString, speaker: String = "You", text: String, timestampSeconds: Double = 0) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.timestampSeconds = timestampSeconds
    }
}

public struct MeetingActionItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var text: String
    public var owner: String?
    public var duePhrase: String?
    public var completed: Bool

    public init(
        id: String = UUID().uuidString,
        text: String,
        owner: String? = nil,
        duePhrase: String? = nil,
        completed: Bool = false
    ) {
        self.id = id
        self.text = text
        self.owner = owner
        self.duePhrase = duePhrase
        self.completed = completed
    }
}

public struct MeetingScheduledEvent: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var whenPhrase: String
    public var resolvedStart: Date?
    public var resolvedEnd: Date?
    public var isAllDay: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        whenPhrase: String,
        resolvedStart: Date? = nil,
        resolvedEnd: Date? = nil,
        isAllDay: Bool = false
    ) {
        self.id = id
        self.title = title
        self.whenPhrase = whenPhrase
        self.resolvedStart = resolvedStart
        self.resolvedEnd = resolvedEnd
        self.isAllDay = isAllDay
    }
}

public struct MeetingBrief: Codable, Equatable, Sendable {
    public var summary: String
    public var decisions: [String]
    public var openQuestions: [String]
    public var actionItems: [MeetingActionItem]
    public var scheduledEvents: [MeetingScheduledEvent]

    public init(
        summary: String = "",
        decisions: [String] = [],
        openQuestions: [String] = [],
        actionItems: [MeetingActionItem] = [],
        scheduledEvents: [MeetingScheduledEvent] = []
    ) {
        self.summary = summary
        self.decisions = decisions
        self.openQuestions = openQuestions
        self.actionItems = actionItems
        self.scheduledEvents = scheduledEvents
    }

    public var isEmpty: Bool {
        summary.isEmpty && decisions.isEmpty && openQuestions.isEmpty && actionItems.isEmpty && scheduledEvents.isEmpty
    }
}

public struct MeetingSession: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var createdAt: Date
    public var durationSeconds: Double
    public var segments: [MeetingSegment]
    public var brief: MeetingBrief?

    public init(
        id: String = UUID().uuidString,
        title: String,
        createdAt: Date = Date(),
        durationSeconds: Double = 0,
        segments: [MeetingSegment] = [],
        brief: MeetingBrief? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.segments = segments
        self.brief = brief
    }

    public var fullTranscript: String {
        segments.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
    }
}

// MARK: - Brief Extractor (Pure, Offline, Zero-Cloud)

public enum MeetingBriefEngine {
    public static func generate(
        from transcript: String,
        meetingDate: Date = Date(),
        calendar: Calendar = .current
    ) -> MeetingBrief {
        let lines = transcript
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else { return MeetingBrief() }

        var sentences: [(speaker: String?, text: String)] = []
        for line in lines {
            let (speaker, body) = splitSpeakerPrefix(line)
            let parts = splitSentences(body)
            for part in parts where part.count >= 6 {
                sentences.append((speaker, part))
            }
        }

        var decisions: [String] = []
        var openQuestions: [String] = []
        var actions: [MeetingActionItem] = []
        var events: [MeetingScheduledEvent] = []
        var summarySentences: [String] = []

        for entry in sentences {
            let text = entry.text
            let lower = text.lowercased()

            // 1. Open questions
            if text.hasSuffix("?") && openQuestions.count < 8 {
                appendUnique(text, to: &openQuestions)
                continue
            }

            // 2. Scheduled follow-up events (contains scheduling cue + parseable date)
            if isSchedulingSentence(lower),
               let resolved = MeetingExporter.resolveDate(text, referenceDate: meetingDate, now: meetingDate, calendar: calendar),
               events.count < 6
            {
                let start = resolved.hasTime ? resolved.date : calendar.startOfDay(for: resolved.date)
                let duration = resolved.duration > 0 ? resolved.duration : 30 * 60
                let end = resolved.hasTime
                    ? start.addingTimeInterval(duration)
                    : (calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400))
                let event = MeetingScheduledEvent(
                    id: DocumentExtractor.stableID(prefix: "evt", path: text),
                    title: cleanEventTitle(text),
                    whenPhrase: resolved.matchedPhrase,
                    resolvedStart: start,
                    resolvedEnd: end,
                    isAllDay: !resolved.hasTime
                )
                if !events.contains(where: { $0.id == event.id }) {
                    events.append(event)
                }
                continue
            }

            // 3. Action items
            if isActionSentence(lower), actions.count < 12 {
                let owner = extractOwner(from: text, fallbackSpeaker: entry.speaker)
                let due = MeetingExporter.resolveDate(text, referenceDate: meetingDate, now: meetingDate, calendar: calendar)?.matchedPhrase
                let item = MeetingActionItem(
                    id: DocumentExtractor.stableID(prefix: "act", path: text),
                    text: text,
                    owner: owner,
                    duePhrase: due,
                    completed: false
                )
                if !actions.contains(where: { $0.id == item.id }) {
                    actions.append(item)
                }
                continue
            }

            // 4. Decisions
            if isDecisionSentence(lower), decisions.count < 8 {
                appendUnique(text, to: &decisions)
                continue
            }

            if summarySentences.count < 3 {
                summarySentences.append(text)
            }
        }

        if summarySentences.isEmpty {
            summarySentences = Array(sentences.prefix(2).map(\.text))
        }
        let summary = summarySentences.joined(separator: " ")

        return MeetingBrief(
            summary: String(summary.prefix(500)),
            decisions: decisions,
            openQuestions: openQuestions,
            actionItems: actions,
            scheduledEvents: events
        )
    }

    /// Enhances meeting briefs with the active local AI brain (Apple FoundationModels or loopback LLM),
    /// falling back cleanly to the deterministic extractor when unavailable or empty.
    public static func generateWithBrain(
        from transcript: String,
        brain: LocalBrainProvider,
        meetingDate: Date = Date(),
        calendar: Calendar = .current
    ) async -> MeetingBrief {
        let deterministic = generate(from: transcript, meetingDate: meetingDate, calendar: calendar)
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard brain.isLLMBacked, !trimmed.isEmpty else {
            return deterministic
        }

        let prompt = """
        Extract a crisp factual meeting brief using EXACTLY these section headers (omit empty items):
        SUMMARY: <1-2 concise sentences>
        DECISIONS:
        - <decision>
        QUESTIONS:
        - <open question>
        ACTIONS:
        - <owner or You> | <task> | <due phrase or empty>
        EVENTS:
        - <event title> | <when phrase>

        Transcript:
        \(String(trimmed.prefix(6000)))
        """
        guard let raw = try? await brain.complete(
            system: "Extract factual meeting briefs strictly from the transcript. Never invent details.",
            prompt: prompt,
            maxTokens: 600
        ) else {
            return deterministic
        }
        let parsed = parseBrainBrief(raw, meetingDate: meetingDate, calendar: calendar, fallback: deterministic)
        return parsed.isEmpty ? deterministic : parsed
    }

    public static func parseBrainBrief(
        _ raw: String,
        meetingDate: Date = Date(),
        calendar: Calendar = .current,
        fallback: MeetingBrief = MeetingBrief()
    ) -> MeetingBrief {
        enum Section { case none, summary, decisions, questions, actions, events }
        var section: Section = .none
        var summaryParts: [String] = []
        var decisions: [String] = []
        var questions: [String] = []
        var actions: [MeetingActionItem] = []
        var events: [MeetingScheduledEvent] = []

        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("SUMMARY:") {
                section = .summary
                let rest = String(line.dropFirst("SUMMARY:".count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { summaryParts.append(rest) }
                continue
            } else if upper.hasPrefix("DECISIONS:") {
                section = .decisions
                continue
            } else if upper.hasPrefix("QUESTIONS:") || upper.hasPrefix("OPEN QUESTIONS:") {
                section = .questions
                continue
            } else if upper.hasPrefix("ACTIONS:") || upper.hasPrefix("ACTION ITEMS:") {
                section = .actions
                continue
            } else if upper.hasPrefix("EVENTS:") || upper.hasPrefix("SCHEDULED EVENTS:") {
                section = .events
                continue
            }

            let bullet = line
                .replacingOccurrences(of: #"^[-*•]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard !bullet.isEmpty else { continue }

            switch section {
            case .summary:
                summaryParts.append(bullet)
            case .decisions where decisions.count < 8:
                appendUnique(bullet, to: &decisions)
            case .questions where questions.count < 8:
                appendUnique(bullet, to: &questions)
            case .actions where actions.count < 12:
                let parts = bullet.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                let owner = parts.count >= 2 && !parts[0].isEmpty ? parts[0] : nil
                let text = parts.count >= 2 ? parts[1] : bullet
                let due = parts.count >= 3 && !parts[2].isEmpty
                    ? parts[2]
                    : MeetingExporter.resolveDate(text, referenceDate: meetingDate, now: meetingDate, calendar: calendar)?.matchedPhrase
                if !text.isEmpty {
                    let item = MeetingActionItem(
                        id: DocumentExtractor.stableID(prefix: "act", path: text),
                        text: text,
                        owner: owner,
                        duePhrase: due
                    )
                    if !actions.contains(where: { $0.id == item.id }) { actions.append(item) }
                }
            case .events where events.count < 6:
                let parts = bullet.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                let title = parts.first ?? bullet
                let whenHint = parts.count >= 2 ? parts[1] : bullet
                if let resolved = MeetingExporter.resolveDate(whenHint, referenceDate: meetingDate, now: meetingDate, calendar: calendar) {
                    let start = resolved.hasTime ? resolved.date : calendar.startOfDay(for: resolved.date)
                    let duration = resolved.duration > 0 ? resolved.duration : 30 * 60
                    let end = resolved.hasTime
                        ? start.addingTimeInterval(duration)
                        : (calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400))
                    let event = MeetingScheduledEvent(
                        id: DocumentExtractor.stableID(prefix: "evt", path: title),
                        title: cleanEventTitle(title),
                        whenPhrase: resolved.matchedPhrase,
                        resolvedStart: start,
                        resolvedEnd: end,
                        isAllDay: !resolved.hasTime
                    )
                    if !events.contains(where: { $0.id == event.id }) { events.append(event) }
                }
            default:
                break
            }
        }

        let summary = summaryParts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return MeetingBrief(
            summary: summary.isEmpty ? fallback.summary : String(summary.prefix(500)),
            decisions: decisions.isEmpty ? fallback.decisions : decisions,
            openQuestions: questions.isEmpty ? fallback.openQuestions : questions,
            actionItems: actions.isEmpty ? fallback.actionItems : actions,
            scheduledEvents: events.isEmpty ? fallback.scheduledEvents : events
        )
    }

    private static func splitSpeakerPrefix(_ line: String) -> (String?, String) {
        guard let colon = line.firstIndex(of: ":") else { return (nil, line) }
        let prefix = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        let body = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty, prefix.count <= 24, !prefix.contains("http"), !body.isEmpty else {
            return (nil, line)
        }
        return (prefix, body)
    }

    private static func splitSentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if ".?!".contains(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { result.append(tail) }
        return result
    }

    private static func isDecisionSentence(_ lower: String) -> Bool {
        let cues = [
            "we decided", "decided to", "agreed to", "we agreed", "let's go with",
            "finalized", "approved", "we will use", "going with", "decision:",
            "confirmed that", "settled on",
        ]
        return cues.contains { lower.contains($0) }
    }

    private static func isActionSentence(_ lower: String) -> Bool {
        let cues = [
            "i will ", "i'll ", "action item", "todo", "to-do", "follow up",
            "will send", "will share", "will update", "will prepare", "will review",
            "please send", "need to ", "needs to ", "make sure to ", "by friday",
            "by monday", "by tomorrow", "by end of day", "by eod",
        ]
        return cues.contains { lower.contains($0) }
    }

    private static func isSchedulingSentence(_ lower: String) -> Bool {
        let cues = [
            "let's meet", "schedule ", "scheduled ", "sync on ", "call on ",
            "demo on ", "review on ", "follow-up on ", "follow up on ", "meeting on ",
            "catch up ", "book a ",
        ]
        return cues.contains { lower.contains($0) }
    }

    private static func extractOwner(from text: String, fallbackSpeaker: String?) -> String? {
        let pattern = #"^([A-Z][a-z]+)\s+(?:will|needs to|to|should)\b"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           match.numberOfRanges > 1,
           let r = Range(match.range(at: 1), in: text)
        {
            let candidate = String(text[r])
            if !["We", "They", "This", "That", "Please"].contains(candidate) {
                return candidate
            }
        }
        let lower = text.lowercased()
        if lower.hasPrefix("i will") || lower.hasPrefix("i'll") {
            return fallbackSpeaker ?? "You"
        }
        return fallbackSpeaker
    }

    private static func cleanEventTitle(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        return String(trimmed.prefix(120))
    }

    private static func appendUnique(_ value: String, to list: inout [String]) {
        let key = value.lowercased()
        if !list.contains(where: { $0.lowercased() == key }) {
            list.append(value)
        }
    }
}

// MARK: - Local Persistence & Memory Indexing

public final class MeetingSessionStore: @unchecked Sendable {
    private let rootDirectory: URL

    public init(rootDirectory: URL = NearhandConfig.defaultMeetingsDirectory) {
        self.rootDirectory = rootDirectory
    }

    public func save(_ session: MeetingSession, indexInto store: SQLiteStore? = nil) throws {
        try NearhandFileIO.ensureDirectory(rootDirectory)
        let fileURL = rootDirectory.appendingPathComponent("\(session.id).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(session)
        try NearhandFileIO.writeAtomically(data, to: fileURL, mode: 0o600)

        if let store, let brief = session.brief {
            let body = [
                session.title,
                brief.summary,
                brief.decisions.joined(separator: "\n"),
                brief.openQuestions.joined(separator: "\n"),
                brief.actionItems.map(\.text).joined(separator: "\n"),
                session.fullTranscript,
            ].joined(separator: "\n")

            let item = MemoryItem(
                id: "meeting-\(session.id)",
                kind: .meetingNote,
                title: session.title,
                value: brief.summary.isEmpty ? String(session.fullTranscript.prefix(240)) : brief.summary,
                subtitle: "\(brief.decisions.count) decisions · \(brief.actionItems.count) tasks",
                filePath: fileURL.path,
                source: .meetings,
                sourceLabel: "Meeting · \(session.title)",
                tags: ["meeting", "notes", "brief", "decisions", "tasks"],
                requiresTouchID: false,
                updatedAt: session.createdAt
            )
            try store.upsert(item, searchableBody: body)
        }
    }

    public func loadAll() -> [MeetingSession] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> MeetingSession? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(MeetingSession.self, from: data)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func delete(id: String, from store: SQLiteStore? = nil) throws {
        let fileURL = rootDirectory.appendingPathComponent("\(id).json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        try store?.delete(id: "meeting-\(id)")
    }
}

// MARK: - Live On-Device Meeting Recorder

public final class MeetingRecorder: @unchecked Sendable {
    private let dictation = LocalVoiceDictation()
    private let systemAudioTap = SystemAudioTap()
    private let remoteRecognizer: SFSpeechRecognizer?
    private var remoteRequest: SFSpeechAudioBufferRecognitionRequest?
    private var remoteTask: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var startedAt: Date?
    private var segments: [MeetingSegment] = []
    private var lastCapturedText: String = ""
    private var lastRemoteText: String = ""

    public private(set) var isRecording: Bool = false
    public private(set) var isCapturingSystemAudio: Bool = false
    public private(set) var systemAudioWarning: String?
    public var onTranscriptUpdated: ((String) -> Void)?
    public var onWarning: ((String) -> Void)?

    public init(locale: Locale = .current) {
        self.remoteRecognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    public func start(captureSystemAudio: Bool = false) throws {
        lock.withLock {
            segments = []
            lastCapturedText = ""
            lastRemoteText = ""
            systemAudioWarning = nil
            isCapturingSystemAudio = false
        }
        startedAt = Date()

        dictation.onPartialTranscript = { [weak self] text in
            guard let self else { return }
            self.lock.withLock { self.lastCapturedText = text }
            self.emitCombinedTranscript()
        }
        dictation.onFinalTranscript = { [weak self] text in
            guard let self else { return }
            self.lock.withLock { self.lastCapturedText = text }
        }
        try dictation.start()
        isRecording = true

        if captureSystemAudio {
            startSystemAudioStream()
        }
    }

    private func startSystemAudioStream() {
        guard let remoteRecognizer,
              remoteRecognizer.isAvailable,
              remoteRecognizer.supportsOnDeviceRecognition,
              SFSpeechRecognizer.authorizationStatus() == .authorized
        else {
            let msg = "System audio speech recognition unavailable on this Mac; continuing with microphone only."
            lock.withLock { systemAudioWarning = msg }
            onWarning?(msg)
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        self.remoteRequest = request

        systemAudioTap.onPermissionHint = { [weak self] hint in
            guard let self else { return }
            self.lock.withLock { self.systemAudioWarning = hint }
            self.onWarning?(hint)
        }
        systemAudioTap.onBuffer = { [weak request] buffer in
            request?.append(buffer)
        }

        do {
            try systemAudioTap.start()
            lock.withLock { isCapturingSystemAudio = true }
            remoteTask = remoteRecognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self else { return }
                if let result {
                    let text = DictationFormatter.clean(result.bestTranscription.formattedString)
                    self.lock.withLock { self.lastRemoteText = text }
                    self.emitCombinedTranscript()
                } else if let error, self.isRecording {
                    let msg = "Remote audio note: \(error.localizedDescription)"
                    self.lock.withLock { self.systemAudioWarning = msg }
                    self.onWarning?(msg)
                }
            }
        } catch {
            let msg = "\(error.localizedDescription) Continuing with microphone only."
            lock.withLock {
                systemAudioWarning = msg
                isCapturingSystemAudio = false
            }
            onWarning?(msg)
            stopSystemAudioStream()
        }
    }

    private func stopSystemAudioStream() {
        systemAudioTap.stop()
        remoteRequest?.endAudio()
        remoteTask?.cancel()
        remoteRequest = nil
        remoteTask = nil
        lock.withLock { isCapturingSystemAudio = false }
    }

    private func emitCombinedTranscript() {
        let (local, remote) = lock.withLock { (lastCapturedText, lastRemoteText) }
        var combined: [String] = []
        if !local.isEmpty { combined.append("You: \(local)") }
        if !remote.isEmpty { combined.append("Remote: \(remote)") }
        onTranscriptUpdated?(combined.joined(separator: "\n"))
    }

    public func stopAndCreateSession(title: String? = nil) -> MeetingSession {
        let finalText = dictation.stop(emitFinal: false)
        stopSystemAudioStream()
        isRecording = false
        let duration = startedAt.map { max(1, Date().timeIntervalSince($0)) } ?? 0
        let (capturedLocal, capturedRemote) = lock.withLock { (lastCapturedText, lastRemoteText) }
        let chosenLocal = finalText.isEmpty ? capturedLocal : finalText

        var rebuiltSegments: [MeetingSegment] = []
        let localLines = chosenLocal
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for (idx, line) in localLines.enumerated() {
            rebuiltSegments.append(MeetingSegment(speaker: "You", text: line, timestampSeconds: Double(idx) * 5))
        }

        let remoteLines = capturedRemote
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for (idx, line) in remoteLines.enumerated() {
            rebuiltSegments.append(MeetingSegment(speaker: "Remote", text: line, timestampSeconds: Double(idx) * 5 + 0.5))
        }
        segments = rebuiltSegments.sorted { $0.timestampSeconds < $1.timestampSeconds }

        let combinedTranscript = segments.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let sessionTitle = (title?.isEmpty == false) ? title! : "Meeting · \(formatter.string(from: startedAt ?? Date()))"
        let brief = MeetingBriefEngine.generate(from: combinedTranscript.isEmpty ? chosenLocal : combinedTranscript, meetingDate: startedAt ?? Date())

        return MeetingSession(
            title: sessionTitle,
            createdAt: startedAt ?? Date(),
            durationSeconds: duration,
            segments: segments,
            brief: brief
        )
    }
}
