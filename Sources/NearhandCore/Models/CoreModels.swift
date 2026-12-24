import CoreGraphics
import Darwin
import Foundation

// MARK: - Memory & Index Models

public enum MemoryKind: String, Codable, CaseIterable, Equatable, Sendable {
    case personalFact
    case travelPNR
    case invoice
    case document
    case snippet
    case clipboard
    case contact
    case meetingNote
    case calendarEvent
}

public enum MemorySource: String, Codable, CaseIterable, Equatable, Sendable {
    case vault
    case downloads
    case documents
    case contacts
    case clipboard
    case manual
    case meetings
    case calendar
    case chromeExtension
}

public struct MemoryItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: MemoryKind
    public var title: String
    public var value: String
    public var subtitle: String
    public var filePath: String?
    public var source: MemorySource
    public var sourceLabel: String
    public var tags: [String]
    public var requiresTouchID: Bool
    public var extractedFields: [String: String]
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        kind: MemoryKind,
        title: String,
        value: String,
        subtitle: String = "",
        filePath: String? = nil,
        source: MemorySource,
        sourceLabel: String = "",
        tags: [String] = [],
        requiresTouchID: Bool = false,
        extractedFields: [String: String] = [:],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.filePath = filePath
        self.source = source
        self.sourceLabel = sourceLabel.isEmpty ? source.rawValue.capitalized : sourceLabel
        self.tags = tags
        self.requiresTouchID = requiresTouchID
        self.extractedFields = extractedFields
        self.updatedAt = updatedAt
    }
}

// MARK: - Screen Context & Intent

public struct ScreenContextSnapshot: Codable, Equatable, Sendable {
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    public var urlString: String?
    public var focusedRole: String
    public var focusedLabel: String
    public var focusedPlaceholder: String
    public var focusedValue: String
    public var isSecureField: Bool
    public var isBlockedApp: Bool
    public var isOpenPanelActive: Bool
    public var surroundingTexts: [String]
    public var caretRect: CGRect?
    public var capturedAt: Date

    public init(
        appName: String = "",
        bundleID: String = "",
        windowTitle: String = "",
        urlString: String? = nil,
        focusedRole: String = "",
        focusedLabel: String = "",
        focusedPlaceholder: String = "",
        focusedValue: String = "",
        isSecureField: Bool = false,
        isBlockedApp: Bool = false,
        isOpenPanelActive: Bool = false,
        surroundingTexts: [String] = [],
        caretRect: CGRect? = nil,
        capturedAt: Date = Date()
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.urlString = urlString
        self.focusedRole = focusedRole
        self.focusedLabel = focusedLabel
        self.focusedPlaceholder = focusedPlaceholder
        self.focusedValue = focusedValue
        self.isSecureField = isSecureField
        self.isBlockedApp = isBlockedApp
        self.isOpenPanelActive = isOpenPanelActive
        self.surroundingTexts = surroundingTexts
        self.caretRect = caretRect
        self.capturedAt = capturedAt
    }

    public var combinedTextForIntent: String {
        var parts: [String] = []
        if !windowTitle.isEmpty { parts.append(windowTitle) }
        if let urlString, !urlString.isEmpty { parts.append(urlString) }
        if !focusedLabel.isEmpty { parts.append(focusedLabel) }
        if !focusedPlaceholder.isEmpty { parts.append(focusedPlaceholder) }
        parts.append(contentsOf: surroundingTexts)
        return parts.joined(separator: " \n ")
    }
}

public enum PasteIntent: Equatable, Sendable {
    case flightPNR(airlineHint: String?)
    case address
    case email
    case phone
    case identity(kind: String?)
    case invoice(vendorHint: String?)
    case documentAttachment(topicHint: String?)
    case bankOrPayment
    case genericQuery(terms: [String])

    public var displayBadge: String {
        switch self {
        case .flightPNR(let airline):
            if let airline, !airline.isEmpty { return "\(airline) check-in · PNR" }
            return "Flight check-in · PNR"
        case .address:
            return "Address requested"
        case .email:
            return "Email requested"
        case .phone:
            return "Phone number requested"
        case .identity(let kind):
            if let kind, !kind.isEmpty { return "\(kind.uppercased()) / ID requested" }
            return "ID details requested"
        case .invoice(let vendor):
            if let vendor, !vendor.isEmpty { return "\(vendor) invoice / receipt" }
            return "Invoice / reimbursement"
        case .documentAttachment(let topic):
            if let topic, !topic.isEmpty { return "Document · \(topic)" }
            return "Document attachment"
        case .bankOrPayment:
            return "Bank / UPI details"
        case .genericQuery:
            return "Smart Paste"
        }
    }
}

// MARK: - Suggestions & Insertion

public enum InsertPayload: Equatable, Sendable {
    case text(String)
    case fileURL(URL)

    public var isFile: Bool {
        if case .fileURL = self { return true }
        return false
    }
}

public struct Suggestion: Equatable, Identifiable, Sendable {
    public var id: String
    public var item: MemoryItem
    public var displayTitle: String
    public var displayValue: String
    public var insertPayload: InsertPayload
    public var reason: String
    public var score: Double
    public var requiresTouchID: Bool

    public init(
        id: String = UUID().uuidString,
        item: MemoryItem,
        displayTitle: String,
        displayValue: String,
        insertPayload: InsertPayload,
        reason: String,
        score: Double,
        requiresTouchID: Bool
    ) {
        self.id = id
        self.item = item
        self.displayTitle = displayTitle
        self.displayValue = displayValue
        self.insertPayload = insertPayload
        self.reason = reason
        self.score = score
        self.requiresTouchID = requiresTouchID
    }
}

// MARK: - Privacy & Secret-Leak Guard Models

public enum SecretKind: String, Codable, CaseIterable, Equatable, Sendable {
    case apiKey
    case privateKey
    case jwt
    case creditCard
    case pan
    case aadhaar
    case ssn
    case bankAccount
    case passwordAssignment
    case vaultSecret

    public var displayName: String {
        switch self {
        case .apiKey: return "API Key"
        case .privateKey: return "Private Key"
        case .jwt: return "JWT Token"
        case .creditCard: return "Credit Card"
        case .pan: return "PAN Number"
        case .aadhaar: return "Aadhaar Number"
        case .ssn: return "SSN"
        case .bankAccount: return "Bank Account"
        case .passwordAssignment: return "Password / Secret"
        case .vaultSecret: return "Vault Secret"
        }
    }

    public var placeholder: String {
        switch self {
        case .apiKey: return "[REDACTED_API_KEY]"
        case .privateKey: return "[REDACTED_PRIVATE_KEY]"
        case .jwt: return "[REDACTED_JWT]"
        case .creditCard: return "[REDACTED_CARD]"
        case .pan: return "[REDACTED_PAN]"
        case .aadhaar: return "[REDACTED_AADHAAR]"
        case .ssn: return "[REDACTED_SSN]"
        case .bankAccount: return "[REDACTED_BANK]"
        case .passwordAssignment: return "[REDACTED_SECRET]"
        case .vaultSecret: return "[REDACTED_VAULT_SECRET]"
        }
    }
}

public struct LeakFinding: Equatable, Sendable {
    public var kind: SecretKind
    public var label: String
    public var maskedPreview: String
    public var redactedPlaceholder: String
    public var range: Range<String.Index>

    public init(
        kind: SecretKind,
        label: String,
        maskedPreview: String,
        redactedPlaceholder: String,
        range: Range<String.Index>
    ) {
        self.kind = kind
        self.label = label
        self.maskedPreview = maskedPreview
        self.redactedPlaceholder = redactedPlaceholder
        self.range = range
    }
}

// MARK: - Modules & Configuration

public enum NearhandModule: String, Codable, CaseIterable, Identifiable, Sendable {
    case smartPaste
    case privacyGuard
    case voiceDictation
    case askBar
    case meetingNotes
    case formFiller
    case appControl

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .smartPaste: return "Smart Paste & File Attach"
        case .privacyGuard: return "Secret-Leak Guard"
        case .voiceDictation: return "Local Voice Dictation"
        case .askBar: return "Ask Your Mac Bar"
        case .meetingNotes: return "Offline Call & Meeting Notes"
        case .formFiller: return "Multi-Field Form Filler"
        case .appControl: return "Approved App Control"
        }
    }

    public var phaseLabel: String {
        switch self {
        case .smartPaste, .privacyGuard: return "Phase 1 · Active"
        case .voiceDictation, .askBar: return "Phase 2 · Active"
        case .meetingNotes, .formFiller: return "Phase 3 · Active"
        case .appControl: return "Phase 4 · Active"
        }
    }

    public var summary: String {
        switch self {
        case .smartPaste:
            return "Press ⌃⇧V anywhere to pull the exact PNR, address, invoice, or document from your Mac without copying."
        case .privacyGuard:
            return "Catches API keys, cards, PAN/SSN, and Vault secrets before they get pasted into chats or browsers."
        case .voiceDictation:
            return "Press ⌥D to dictate offline on-device with automatic filler cleanup and smart punctuation."
        case .askBar:
            return "Press ⌥Space anywhere to search everything on your Mac or trigger reminders, forms, and safe commands."
        case .meetingNotes:
            return "Offline meeting capture, structured briefs (summary, decisions, tasks, events), and export to Apple Reminders & Calendar."
        case .formFiller:
            return "Reads visible form fields locally, matches your Vault/Downloads, lets you review, and fills without ever clicking Submit."
        case .appControl:
            return "Window tiling, closed menu-bar commands, and safe app control guarded by a deterministic Safety Gate and local audit log."
        }
    }

    public var isAvailableInCurrentPhase: Bool {
        true
    }
}

public struct HotkeyConfig: Codable, Equatable, Sendable {
    /// Carbon virtual key code (e.g. 9 = ANSI V, 49 = Space, 2 = ANSI D).
    public var keyCode: UInt16
    /// Raw CGEventFlags mask (control = 0x40000, shift = 0x20000, command = 0x100000, option = 0x80000).
    public var modifiers: UInt64
    public var displayLabel: String

    public static let controlMask: UInt64 = 0x0004_0000
    public static let shiftMask: UInt64 = 0x0002_0000
    public static let optionMask: UInt64 = 0x0008_0000
    public static let commandMask: UInt64 = 0x0010_0000

    public static let defaultSmartPaste = HotkeyConfig(
        keyCode: 9,
        modifiers: controlMask | shiftMask,
        displayLabel: "⌃⇧V"
    )

    public static let commandShiftV = HotkeyConfig(
        keyCode: 9,
        modifiers: commandMask | shiftMask,
        displayLabel: "⌘⇧V"
    )

    public static let defaultAskBar = HotkeyConfig(
        keyCode: 49,
        modifiers: optionMask,
        displayLabel: "⌥Space"
    )

    public static let defaultDictation = HotkeyConfig(
        keyCode: 2,
        modifiers: optionMask,
        displayLabel: "⌥D"
    )

    public init(keyCode: UInt16, modifiers: UInt64, displayLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayLabel = displayLabel
    }
}

public enum PrivacyPolicy {
    public static let blockedBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "com.dashlane.Dashlane",
        "org.keepassxc.keepassxc",
        "com.apple.SecurityAgent",
        "com.apple.loginwindow",
        "com.apple.systempreferences",
    ]

    public static let defaultGuardTargetBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.apple.Safari",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "org.mozilla.firefox",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
        "net.whatsapp.WhatsApp",
        "com.openai.chat",
        "com.anthropic.claudefordesktop",
        "com.apple.mail",
        "com.microsoft.teams2",
    ]

    public static let concealedPasteboardTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType",
    ]

    public static func isBlockedApp(_ bundleID: String, extraBlocked: [String] = []) -> Bool {
        let lower = bundleID.lowercased()
        if blockedBundleIDs.contains(where: { $0.lowercased() == lower }) {
            return true
        }
        return extraBlocked.contains(where: { $0.lowercased() == lower })
    }
}

public struct NearhandConfig: Codable, Equatable, Sendable {
    public var hotkey: HotkeyConfig
    public var askHotkey: HotkeyConfig
    public var dictationHotkey: HotkeyConfig
    public var watchedFolders: [String]
    public var enableContacts: Bool
    public var enableCalendarRead: Bool
    public var enableClipboardHistory: Bool
    public var enablePrivacyGuard: Bool
    public var enableVoiceDictation: Bool
    public var enableSystemAudioCapture: Bool
    public var enableScreenVisionFallback: Bool
    public var enableAppControl: Bool
    public var enableLocalBridge: Bool
    public var localBridgePort: UInt16
    public var localBridgeToken: String
    public var localBrainEndpoint: String?
    public var localBrainModel: String
    public var enabledModules: [NearhandModule]
    public var blockedApps: [String]
    public var guardTargetApps: [String]

    public static var configDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nearhand", isDirectory: true)
    }

    public static var configFileURL: URL {
        configDirectory.appendingPathComponent("config.json")
    }

    public static var appSupportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Nearhand", isDirectory: true)
    }

    public static var defaultDatabaseURL: URL {
        appSupportDirectory.appendingPathComponent("memory.sqlite")
    }

    public static var defaultVaultURL: URL {
        appSupportDirectory.appendingPathComponent("vault.enc")
    }

    public static var defaultMeetingsDirectory: URL {
        appSupportDirectory.appendingPathComponent("meetings", isDirectory: true)
    }

    public static var defaultAuditLogURL: URL {
        appSupportDirectory.appendingPathComponent("action-log.jsonl")
    }

    public static func `default`() -> NearhandConfig {
        let downloads = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads").path
        return NearhandConfig(
            hotkey: .defaultSmartPaste,
            askHotkey: .defaultAskBar,
            dictationHotkey: .defaultDictation,
            watchedFolders: [downloads],
            enableContacts: false,
            enableCalendarRead: false,
            enableClipboardHistory: true,
            enablePrivacyGuard: true,
            enableVoiceDictation: true,
            enableSystemAudioCapture: false,
            enableScreenVisionFallback: false,
            enableAppControl: true,
            enableLocalBridge: false,
            localBridgePort: 47821,
            localBridgeToken: UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24).lowercased(),
            localBrainEndpoint: nil,
            localBrainModel: "gemma4:e2b",
            enabledModules: NearhandModule.allCases,
            blockedApps: [],
            guardTargetApps: Array(PrivacyPolicy.defaultGuardTargetBundleIDs).sorted()
        )
    }

    public init(
        hotkey: HotkeyConfig,
        askHotkey: HotkeyConfig = .defaultAskBar,
        dictationHotkey: HotkeyConfig = .defaultDictation,
        watchedFolders: [String],
        enableContacts: Bool,
        enableCalendarRead: Bool = false,
        enableClipboardHistory: Bool,
        enablePrivacyGuard: Bool,
        enableVoiceDictation: Bool = true,
        enableSystemAudioCapture: Bool = false,
        enableScreenVisionFallback: Bool = false,
        enableAppControl: Bool = true,
        enableLocalBridge: Bool = false,
        localBridgePort: UInt16 = 47821,
        localBridgeToken: String = "",
        localBrainEndpoint: String?,
        localBrainModel: String,
        enabledModules: [NearhandModule],
        blockedApps: [String],
        guardTargetApps: [String]
    ) {
        self.hotkey = hotkey
        self.askHotkey = askHotkey
        self.dictationHotkey = dictationHotkey
        self.watchedFolders = watchedFolders
        self.enableContacts = enableContacts
        self.enableCalendarRead = enableCalendarRead
        self.enableClipboardHistory = enableClipboardHistory
        self.enablePrivacyGuard = enablePrivacyGuard
        self.enableVoiceDictation = enableVoiceDictation
        self.enableSystemAudioCapture = enableSystemAudioCapture
        self.enableScreenVisionFallback = enableScreenVisionFallback
        self.enableAppControl = enableAppControl
        self.enableLocalBridge = enableLocalBridge
        self.localBridgePort = localBridgePort
        self.localBridgeToken = localBridgeToken.isEmpty
            ? String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24)).lowercased()
            : localBridgeToken
        self.localBrainEndpoint = localBrainEndpoint
        self.localBrainModel = localBrainModel
        self.enabledModules = enabledModules
        self.blockedApps = blockedApps
        self.guardTargetApps = guardTargetApps
    }

    public init(from decoder: Decoder) throws {
        let defaults = NearhandConfig.default()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hotkey = (try? c.decode(HotkeyConfig.self, forKey: .hotkey)) ?? defaults.hotkey
        askHotkey = (try? c.decode(HotkeyConfig.self, forKey: .askHotkey)) ?? defaults.askHotkey
        dictationHotkey = (try? c.decode(HotkeyConfig.self, forKey: .dictationHotkey)) ?? defaults.dictationHotkey
        watchedFolders = (try? c.decode([String].self, forKey: .watchedFolders)) ?? defaults.watchedFolders
        enableContacts = (try? c.decode(Bool.self, forKey: .enableContacts)) ?? defaults.enableContacts
        enableCalendarRead = (try? c.decode(Bool.self, forKey: .enableCalendarRead)) ?? defaults.enableCalendarRead
        enableClipboardHistory = (try? c.decode(Bool.self, forKey: .enableClipboardHistory)) ?? defaults.enableClipboardHistory
        enablePrivacyGuard = (try? c.decode(Bool.self, forKey: .enablePrivacyGuard)) ?? defaults.enablePrivacyGuard
        enableVoiceDictation = (try? c.decode(Bool.self, forKey: .enableVoiceDictation)) ?? defaults.enableVoiceDictation
        enableSystemAudioCapture = (try? c.decode(Bool.self, forKey: .enableSystemAudioCapture)) ?? defaults.enableSystemAudioCapture
        enableScreenVisionFallback = (try? c.decode(Bool.self, forKey: .enableScreenVisionFallback)) ?? defaults.enableScreenVisionFallback
        enableAppControl = (try? c.decode(Bool.self, forKey: .enableAppControl)) ?? defaults.enableAppControl
        enableLocalBridge = (try? c.decode(Bool.self, forKey: .enableLocalBridge)) ?? defaults.enableLocalBridge
        localBridgePort = (try? c.decode(UInt16.self, forKey: .localBridgePort)) ?? defaults.localBridgePort
        let token = (try? c.decode(String.self, forKey: .localBridgeToken)) ?? ""
        localBridgeToken = token.isEmpty ? defaults.localBridgeToken : token
        localBrainEndpoint = try? c.decodeIfPresent(String.self, forKey: .localBrainEndpoint)
        localBrainModel = (try? c.decode(String.self, forKey: .localBrainModel)) ?? defaults.localBrainModel
        enabledModules = (try? c.decode([NearhandModule].self, forKey: .enabledModules)) ?? defaults.enabledModules
        blockedApps = (try? c.decode([String].self, forKey: .blockedApps)) ?? defaults.blockedApps
        guardTargetApps = (try? c.decode([String].self, forKey: .guardTargetApps)) ?? defaults.guardTargetApps
    }

    public static func load(from url: URL = configFileURL) -> NearhandConfig {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(NearhandConfig.self, from: data)
        else {
            return .default()
        }
        return decoded
    }

    public func save(to url: URL = configFileURL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try NearhandFileIO.writeAtomically(data, to: url, mode: 0o600)
    }
}

public enum NearhandFileIO {
    public static func ensureDirectory(_ dir: URL, mode: mode_t = 0o700) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, mode)
    }

    public static func writeAtomically(_ data: Data, to url: URL, mode: mode_t = 0o600) throws {
        try ensureDirectory(url.deletingLastPathComponent())
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: .atomic)
        chmod(tmp.path, mode)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
        chmod(url.path, mode)
    }

    public static func appendLine(_ line: String, to url: URL, mode: mode_t = 0o600) throws {
        try ensureDirectory(url.deletingLastPathComponent())
        let payload = Data((line + "\n").utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: payload)
        } else {
            try writeAtomically(payload, to: url, mode: mode)
        }
        chmod(url.path, mode)
    }
}
