import AVFoundation
import Foundation
import Speech

/// Pure, zero-latency speech text cleaner (strips filler words, applies spoken punctuation, fixes casing).
public enum DictationFormatter {
    public static func clean(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Spoken formatting commands
        let commandReplacements: [(String, String)] = [
            (#"(?i)\bnew paragraph\b"#, "\n\n"),
            (#"(?i)\bnew line\b"#, "\n"),
            (#"(?i)\s+\bperiod\b"#, "."),
            (#"(?i)\s+\bfull stop\b"#, "."),
            (#"(?i)\s+\bcomma\b"#, ","),
            (#"(?i)\s+\bquestion mark\b"#, "?"),
            (#"(?i)\s+\bexclamation mark\b"#, "!"),
            (#"(?i)\s+\bcolon\b"#, ":"),
        ]
        for (pattern, replacement) in commandReplacements {
            text = replacing(text, pattern: pattern, with: replacement)
        }

        // Strip verbal fillers when spoken as standalone words
        let fillerPatterns = [
            #"(?i)\b(?:um+|uh+|erm+|hmm+)\b[,\s]*"#,
            #"(?i)(?:^|,\s*)\byou know\b[,\s]*"#,
            #"(?i)(?:^|,\s*)\bi mean\b[,\s]*"#,
        ]
        for pattern in fillerPatterns {
            text = replacing(text, pattern: pattern, with: " ")
        }

        // Normalize whitespace around punctuation while preserving newlines
        text = replacing(text, pattern: #"[ \t]{2,}"#, with: " ")
        text = replacing(text, pattern: #"[ \t]+([.,?!:])"#, with: "$1")
        text = replacing(text, pattern: #" *\n *"#, with: "\n")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Capitalize first letter of text and after sentence breaks / newlines
        text = capitalizeSentences(text)
        return text
    }

    private static func replacing(_ input: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }

    private static func capitalizeSentences(_ input: String) -> String {
        var chars = Array(input)
        var shouldCap = true
        for idx in chars.indices {
            let c = chars[idx]
            if shouldCap && c.isLetter {
                chars[idx] = Character(String(c).uppercased())
                shouldCap = false
            } else if ".!?\n".contains(c) {
                shouldCap = true
            } else if !c.isWhitespace {
                shouldCap = false
            }
        }
        return String(chars)
    }
}

public enum VoiceDictationError: LocalizedError {
    case recognizerUnavailable
    case onDeviceUnsupported
    case permissionDenied

    public var errorDescription: String? {
        switch self {
        case .recognizerUnavailable:
            return "On-device speech recognition is not available right now."
        case .onDeviceUnsupported:
            return "On-device offline speech recognition is not supported for this locale."
        case .permissionDenied:
            return "Allow Microphone and Speech Recognition in System Settings → Privacy & Security."
        }
    }
}

/// 100% on-device macOS voice dictation engine using AVAudioEngine + Apple Speech (requiresOnDeviceRecognition = true).
public final class LocalVoiceDictation: @unchecked Sendable {
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let recognizer: SFSpeechRecognizer?

    public private(set) var isListening: Bool = false
    public private(set) var latestTranscript: String = ""
    public var onPartialTranscript: ((String) -> Void)?
    public var onFinalTranscript: ((String) -> Void)?
    public var onError: ((String) -> Void)?

    public init(locale: Locale = .current) {
        self.recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    public static var isSpeechAuthorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    public static var isMicrophoneAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public static func requestPermissions() async -> Bool {
        let micGranted = await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
        guard micGranted else { return false }

        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        return speechStatus == .authorized
    }

    public func start() throws {
        stop(emitFinal: false)
        guard let recognizer, recognizer.isAvailable else {
            throw VoiceDictationError.recognizerUnavailable
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw VoiceDictationError.onDeviceUnsupported
        }
        guard Self.isSpeechAuthorized && Self.isMicrophoneAuthorized else {
            throw VoiceDictationError.permissionDenied
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        self.recognitionRequest = request
        self.latestTranscript = ""

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        audioEngine.prepare()
        try audioEngine.start()
        isListening = true

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let raw = result.bestTranscription.formattedString
                self.latestTranscript = raw
                let cleaned = DictationFormatter.clean(raw)
                self.onPartialTranscript?(cleaned)
                if result.isFinal {
                    self.stop(emitFinal: true)
                }
            } else if let error {
                if self.isListening {
                    self.onError?(error.localizedDescription)
                    self.stop(emitFinal: false)
                }
            }
        }
    }

    @discardableResult
    public func stop(emitFinal: Bool = true) -> String {
        let wasListening = isListening
        isListening = false

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil

        let cleaned = DictationFormatter.clean(latestTranscript)
        if emitFinal && wasListening && !cleaned.isEmpty {
            onFinalTranscript?(cleaned)
        }
        return cleaned
    }
}
