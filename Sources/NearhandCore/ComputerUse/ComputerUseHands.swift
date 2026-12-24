import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

// MARK: - Acting Policy

public enum ComputerUseActingPolicy: String, Codable, CaseIterable, Sendable {
    case ask
    case showOnly
    case allowRoutine

    public var title: String {
        switch self {
        case .ask: return "Ask per app + confirm risky"
        case .showOnly: return "Preview only — never click/type"
        case .allowRoutine: return "Allow routine actions — still confirm Send/Pay/Delete"
        }
    }
}

// MARK: - Key Combo & Carbon Key Codes

public struct KeyCombo: Codable, Equatable, Sendable {
    public var modifiers: [String]
    public var key: String

    public init(modifiers: [String] = [], key: String) {
        self.modifiers = modifiers.map { $0.lowercased() }.sorted()
        self.key = key.lowercased()
    }

    public var displayName: String {
        var glyphs = ""
        if modifiers.contains("control") { glyphs += "⌃" }
        if modifiers.contains("option") { glyphs += "⌥" }
        if modifiers.contains("shift") { glyphs += "⇧" }
        if modifiers.contains("command") { glyphs += "⌘" }
        return glyphs + key.uppercased()
    }

    /// Parses strings like `"cmd+shift+p"`, `"ctrl+option+tab"`, `"return"`, `"escape"`.
    public static func parse(_ raw: String) -> KeyCombo? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed
            .replacingOccurrences(of: " ", with: "+")
            .split(separator: "+")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let last = parts.last else { return nil }

        var mods: [String] = []
        for token in parts.dropLast() {
            switch token {
            case "cmd", "command", "super", "meta":
                if !mods.contains("command") { mods.append("command") }
            case "ctrl", "control":
                if !mods.contains("control") { mods.append("control") }
            case "opt", "option", "alt":
                if !mods.contains("option") { mods.append("option") }
            case "shift":
                if !mods.contains("shift") { mods.append("shift") }
            default:
                return nil
            }
        }
        guard KeyCodeMap.keyCode(for: last) != nil else { return nil }
        return KeyCombo(modifiers: mods, key: last)
    }
}

public enum KeyCodeMap {
    private static let table: [String: CGKeyCode] = [
        "a": CGKeyCode(kVK_ANSI_A), "b": CGKeyCode(kVK_ANSI_B), "c": CGKeyCode(kVK_ANSI_C),
        "d": CGKeyCode(kVK_ANSI_D), "e": CGKeyCode(kVK_ANSI_E), "f": CGKeyCode(kVK_ANSI_F),
        "g": CGKeyCode(kVK_ANSI_G), "h": CGKeyCode(kVK_ANSI_H), "i": CGKeyCode(kVK_ANSI_I),
        "j": CGKeyCode(kVK_ANSI_J), "k": CGKeyCode(kVK_ANSI_K), "l": CGKeyCode(kVK_ANSI_L),
        "m": CGKeyCode(kVK_ANSI_M), "n": CGKeyCode(kVK_ANSI_N), "o": CGKeyCode(kVK_ANSI_O),
        "p": CGKeyCode(kVK_ANSI_P), "q": CGKeyCode(kVK_ANSI_Q), "r": CGKeyCode(kVK_ANSI_R),
        "s": CGKeyCode(kVK_ANSI_S), "t": CGKeyCode(kVK_ANSI_T), "u": CGKeyCode(kVK_ANSI_U),
        "v": CGKeyCode(kVK_ANSI_V), "w": CGKeyCode(kVK_ANSI_W), "x": CGKeyCode(kVK_ANSI_X),
        "y": CGKeyCode(kVK_ANSI_Y), "z": CGKeyCode(kVK_ANSI_Z),
        "0": CGKeyCode(kVK_ANSI_0), "1": CGKeyCode(kVK_ANSI_1), "2": CGKeyCode(kVK_ANSI_2),
        "3": CGKeyCode(kVK_ANSI_3), "4": CGKeyCode(kVK_ANSI_4), "5": CGKeyCode(kVK_ANSI_5),
        "6": CGKeyCode(kVK_ANSI_6), "7": CGKeyCode(kVK_ANSI_7), "8": CGKeyCode(kVK_ANSI_8),
        "9": CGKeyCode(kVK_ANSI_9),
        "return": CGKeyCode(kVK_Return), "enter": CGKeyCode(kVK_Return),
        "tab": CGKeyCode(kVK_Tab),
        "space": CGKeyCode(kVK_Space),
        "escape": CGKeyCode(kVK_Escape), "esc": CGKeyCode(kVK_Escape),
        "delete": CGKeyCode(kVK_Delete), "backspace": CGKeyCode(kVK_Delete),
        "up": CGKeyCode(kVK_UpArrow), "down": CGKeyCode(kVK_DownArrow),
        "left": CGKeyCode(kVK_LeftArrow), "right": CGKeyCode(kVK_RightArrow),
        "f1": CGKeyCode(kVK_F1), "f2": CGKeyCode(kVK_F2), "f3": CGKeyCode(kVK_F3),
        "f4": CGKeyCode(kVK_F4), "f5": CGKeyCode(kVK_F5), "f6": CGKeyCode(kVK_F6),
        "f7": CGKeyCode(kVK_F7), "f8": CGKeyCode(kVK_F8), "f9": CGKeyCode(kVK_F9),
        "f10": CGKeyCode(kVK_F10), "f11": CGKeyCode(kVK_F11), "f12": CGKeyCode(kVK_F12),
        "-": CGKeyCode(kVK_ANSI_Minus), "=": CGKeyCode(kVK_ANSI_Equal),
        "[": CGKeyCode(kVK_ANSI_LeftBracket), "]": CGKeyCode(kVK_ANSI_RightBracket),
        "/": CGKeyCode(kVK_ANSI_Slash), ".": CGKeyCode(kVK_ANSI_Period),
        ",": CGKeyCode(kVK_ANSI_Comma), ";": CGKeyCode(kVK_ANSI_Semicolon),
        "'": CGKeyCode(kVK_ANSI_Quote),
    ]

    public static func keyCode(for key: String) -> CGKeyCode? {
        table[key.lowercased()]
    }

    public static func flags(for combo: KeyCombo) -> CGEventFlags {
        var flags: CGEventFlags = []
        if combo.modifiers.contains("command") { flags.insert(.maskCommand) }
        if combo.modifiers.contains("option") { flags.insert(.maskAlternate) }
        if combo.modifiers.contains("shift") { flags.insert(.maskShift) }
        if combo.modifiers.contains("control") { flags.insert(.maskControl) }
        return flags
    }
}

// MARK: - Computer Use Actions & Deterministic Safety Gate

public enum ComputerAction: Equatable, Sendable {
    case clickElement(elementID: String?, label: String, doubleClick: Bool, rightClick: Bool)
    case clickPoint(x: Double, y: Double, label: String, doubleClick: Bool, rightClick: Bool)
    case clickUnderMouse
    case typeText(text: String, targetElementID: String?, pressReturn: Bool)
    case pressKeyCombo(KeyCombo)
    case openURL(String)
}

public enum ComputerUseSafety {
    private static let destructiveTerms = [
        "rm -rf", "sudo ", "mkfs", "dd if=", "format drive", "erase disk",
        "empty trash", "git push --force", "git reset --hard", "drop table",
    ]

    private static let sensitiveTargetLabels = [
        "send", "submit", "pay", "purchase", "checkout", "buy", "delete", "remove",
        "trash", "publish", "post", "merge", "approve", "transfer", "erase", "wipe",
        "sign out", "log out", "quit", "revoke", "place order", "confirm payment",
    ]

    public static func evaluate(
        action: ComputerAction,
        targetBundleID: String,
        isSecureField: Bool = false,
        policy: ComputerUseActingPolicy = .ask,
        approvedBundleIDs: Set<String> = [],
        extraBlockedApps: [String] = [],
        vaultSecrets: [String] = []
    ) -> SafetyDecision {
        // 1. Hard-deny protected apps & password fields
        if !targetBundleID.isEmpty && PrivacyPolicy.isBlockedApp(targetBundleID, extraBlocked: extraBlockedApps) {
            return .deny(reason: "Blocked protected app (\(targetBundleID)).")
        }
        if isSecureField {
            return .deny(reason: "Blocked inside a password or protected field.")
        }
        if policy == .showOnly {
            return .deny(reason: "Computer Use is in Preview Only mode.")
        }

        switch action {
        case .openURL(let urlString):
            guard let url = URL(string: urlString),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else {
                return .deny(reason: "Only http/https URLs are permitted.")
            }
            return .confirm(reason: "Opening URL '\(url.host ?? urlString)' requires approval.")

        case .typeText(let text, _, let pressReturn):
            let lower = text.lowercased()
            if let hit = destructiveTerms.first(where: { lower.contains($0) }) {
                return .deny(reason: "Blocked destructive text ('\(hit)').")
            }
            let findings = SecretLeakGuard.scan(text, customSecrets: vaultSecrets)
            if !findings.isEmpty {
                return .confirm(reason: "Text contains sensitive data (\(findings.map(\.label).joined(separator: ", "))). Confirm before typing.")
            }
            if pressReturn {
                return .confirm(reason: "Typing text and pressing Return submits input — confirm first.")
            }
            if policy == .ask && !isAppApproved(targetBundleID, in: approvedBundleIDs) {
                return .confirm(reason: "Allow Nearhand to type in \(targetBundleID.isEmpty ? "this app" : targetBundleID)?")
            }
            return .allow

        case .clickElement(_, let label, _, _):
            if let hit = sensitiveLabelHit(in: label) {
                return .confirm(reason: "Sensitive button ('\(hit)') requires explicit approval.")
            }
            if policy == .ask && !isAppApproved(targetBundleID, in: approvedBundleIDs) {
                return .confirm(reason: "Allow Nearhand to click in \(targetBundleID.isEmpty ? "this app" : targetBundleID)?")
            }
            return .allow

        case .clickPoint(_, _, let label, _, _):
            if label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .confirm(reason: "Unlabeled coordinate click requires approval.")
            }
            if let hit = sensitiveLabelHit(in: label) {
                return .confirm(reason: "Sensitive target ('\(hit)') requires explicit approval.")
            }
            if policy == .ask && !isAppApproved(targetBundleID, in: approvedBundleIDs) {
                return .confirm(reason: "Allow Nearhand to click in \(targetBundleID.isEmpty ? "this app" : targetBundleID)?")
            }
            return .allow

        case .clickUnderMouse:
            if policy == .ask && !isAppApproved(targetBundleID, in: approvedBundleIDs) {
                return .confirm(reason: "Allow Nearhand to click the control under your cursor?")
            }
            return .allow

        case .pressKeyCombo(let combo):
            if combo.modifiers.contains("command") && combo.key == "q" {
                return .confirm(reason: "Quitting an app (⌘Q) requires explicit approval.")
            }
            if combo.modifiers.contains("command") && combo.key == "w" {
                return .confirm(reason: "Closing a window/tab (⌘W) requires explicit approval.")
            }
            if combo.modifiers.contains("command") && (combo.key == "return" || combo.key == "enter") {
                return .confirm(reason: "Shortcut ⌘Return often submits or sends — confirm first.")
            }
            if policy == .ask && !isAppApproved(targetBundleID, in: approvedBundleIDs) {
                return .confirm(reason: "Allow Nearhand to press \(combo.displayName) in \(targetBundleID.isEmpty ? "this app" : targetBundleID)?")
            }
            return .allow
        }
    }

    private static func sensitiveLabelHit(in label: String) -> String? {
        let lower = label.lowercased()
        return sensitiveTargetLabels.first { lower.contains($0) }
    }

    private static func isAppApproved(_ bundleID: String, in approved: Set<String>) -> Bool {
        guard !bundleID.isEmpty else { return false }
        let lower = bundleID.lowercased()
        return approved.contains { $0.lowercased() == lower }
    }
}

// MARK: - Event Posting Abstraction & Live CGEvent Implementation

public protocol InputPosting: Sendable {
    func click(at point: CGPoint, doubleClick: Bool, rightClick: Bool)
    func pressKeyCombo(_ combo: KeyCombo)
    func typeText(_ text: String)
    func scroll(direction: ScrollDirection, lines: Int32)
}

public let nearhandEventTag: Int64 = 0x4E48_414E // "NHAN"

public final class LiveCGEventPoster: InputPosting, @unchecked Sendable {
    private let source: CGEventSource?

    public init() {
        self.source = CGEventSource(stateID: .privateState)
    }

    private func tag(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: nearhandEventTag)
    }

    public func click(at point: CGPoint, doubleClick: Bool = false, rightClick: Bool = false) {
        let downType: CGEventType = rightClick ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = rightClick ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = rightClick ? .right : .left
        let clicks = doubleClick ? 2 : 1

        for i in 1...clicks {
            let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: button)
            let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: button)
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            tag(down)
            tag(up)
            down?.post(tap: .cghidEventTap)
            usleep(20_000)
            up?.post(tap: .cghidEventTap)
            if i < clicks { usleep(35_000) }
        }
    }

    public func pressKeyCombo(_ combo: KeyCombo) {
        guard let code = KeyCodeMap.keyCode(for: combo.key) else { return }
        let flags = KeyCodeMap.flags(for: combo)
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        tag(down)
        tag(up)
        down?.post(tap: .cghidEventTap)
        usleep(12_000)
        up?.post(tap: .cghidEventTap)
    }

    public func typeText(_ text: String) {
        let utf16 = Array(text.utf16)
        let chunkSize = 16
        var offset = 0
        while offset < utf16.count {
            let end = min(offset + chunkSize, utf16.count)
            var slice = Array(utf16[offset..<end])
            let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            down?.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
            up?.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
            tag(down)
            tag(up)
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
            offset = end
            usleep(10_000)
        }
    }

    public func scroll(direction: ScrollDirection, lines: Int32 = 6) {
        let delta: Int32 = direction == .down ? -abs(lines) : abs(lines)
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return }
        tag(event)
        event.post(tap: .cghidEventTap)
    }
}

// MARK: - Computer Use Hands (AXPress-first + CGEvent fallback + Verify)

public final class ComputerUseHands: @unchecked Sendable {
    public let poster: InputPosting
    public let auditLog: ControlAuditLog

    public init(poster: InputPosting = LiveCGEventPoster(), auditLog: ControlAuditLog = ControlAuditLog()) {
        self.poster = poster
        self.auditLog = auditLog
    }

    /// Presses `node` via AXPress when safe and supported, otherwise falls back to CGEvent click.
    @discardableResult
    public func click(node: UIElementNode, doubleClick: Bool = false, rightClick: Bool = false) -> String {
        if !doubleClick && !rightClick, let handle = node.axHandle, performAXPress(handle.element) {
            auditLog.record(ControlAuditEntry(request: "click_ui", actionSummary: "AXPress \(node.label)", targetApp: node.shortRole, outcome: "pressed"))
            return "Pressed '\(node.label)' via Accessibility."
        }
        guard node.frame.width > 0 || node.frame.height > 0 else {
            return "Could not click '\(node.label)' (no screen coordinates)."
        }
        poster.click(at: node.center, doubleClick: doubleClick, rightClick: rightClick)
        let verb = doubleClick ? "Double-clicked" : (rightClick ? "Right-clicked" : "Clicked")
        auditLog.record(ControlAuditEntry(request: "click_ui", actionSummary: "\(verb) \(node.label)", targetApp: node.shortRole, outcome: "clicked"))
        return "\(verb) '\(node.label)' at (\(Int(node.center.x)), \(Int(node.center.y)))."
    }

    @discardableResult
    public func click(point: CGPoint, label: String = "", doubleClick: Bool = false, rightClick: Bool = false) -> String {
        poster.click(at: point, doubleClick: doubleClick, rightClick: rightClick)
        let verb = doubleClick ? "Double-clicked" : (rightClick ? "Right-clicked" : "Clicked")
        let target = label.isEmpty ? "(\(Int(point.x)), \(Int(point.y)))" : "'\(label)' at (\(Int(point.x)), \(Int(point.y)))"
        auditLog.record(ControlAuditEntry(request: "click_point", actionSummary: "\(verb) \(target)", targetApp: "Screen", outcome: "clicked"))
        return "\(verb) \(target)."
    }

    /// Inserts `text` via `AXSelectedText` first (verifying read-back), falling back to click + Unicode keystrokes.
    @discardableResult
    public func type(text: String, into node: UIElementNode? = nil, pressReturn: Bool = false) -> String {
        if let node, let handle = node.axHandle {
            if insertViaAX(text, into: handle.element) {
                if pressReturn { poster.pressKeyCombo(KeyCombo(key: "return")) }
                auditLog.record(ControlAuditEntry(request: "type_ui", actionSummary: "Typed into \(node.label)", targetApp: node.shortRole, outcome: "ax_typed"))
                return "Typed into '\(node.label)' via Accessibility."
            }
            if node.frame.width > 0 {
                poster.click(at: node.center, doubleClick: false, rightClick: false)
                usleep(40_000)
            }
        }
        poster.typeText(text)
        if pressReturn {
            poster.pressKeyCombo(KeyCombo(key: "return"))
        }
        auditLog.record(ControlAuditEntry(request: "type_ui", actionSummary: "Typed \(text.count) chars", targetApp: node?.label ?? "Focused Field", outcome: "typed"))
        return pressReturn ? "Typed text and pressed Return." : "Typed text into focused field."
    }

    @discardableResult
    public func pressKeyCombo(_ combo: KeyCombo) -> String {
        poster.pressKeyCombo(combo)
        auditLog.record(ControlAuditEntry(request: "press_keys", actionSummary: combo.displayName, targetApp: "Active App", outcome: "pressed"))
        return "Pressed \(combo.displayName)."
    }

    /// Verifies that the active UI actually changed after an action.
    public func verifyChange(before: ScreenUIState, after: ScreenUIState) -> Bool {
        before.stateFingerprint != after.stateFingerprint ||
            before.windowTitle != after.windowTitle ||
            before.urlString != after.urlString
    }

    private func performAXPress(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.15)
        var actions: CFArray?
        guard AXUIElementCopyActionNames(element, &actions) == .success,
              let names = actions as? [String],
              names.contains(kAXPressAction as String)
        else { return false }
        let status = AXUIElementPerformAction(element, kAXPressAction as CFString)
        // `.cannotComplete` often means the app opened a modal sheet before replying — do not double-click.
        return status == .success || status == .cannotComplete
    }

    private func insertViaAX(_ text: String, into element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.15)
        _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let inserted = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFTypeRef) == .success
        if inserted && readBackContains(text, in: element) { return true }
        let setValue = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFTypeRef) == .success
        return setValue && readBackContains(text, in: element)
    }

    private func readBackContains(_ text: String, in element: AXUIElement) -> Bool {
        for attempt in 0..<4 {
            if attempt > 0 { usleep(35_000) }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
                  let current = value as? String
            else { return true }
            if current.contains(text) { return true }
        }
        return false
    }
}
