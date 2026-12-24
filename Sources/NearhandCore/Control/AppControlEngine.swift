import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

public struct ControlPlan: Equatable, Sendable {
    public var rawRequest: String
    public var action: ControlAction
    public var safety: SafetyDecision

    public init(rawRequest: String, action: ControlAction, safety: SafetyDecision) {
        self.rawRequest = rawRequest
        self.action = action
        self.safety = safety
    }
}

/// Deterministic Tier-0 command router (<1 ms, zero LLM).
public enum AppControlRouter {
    public static func parse(_ raw: String, availableMenus: [ClosedMenuCommand] = []) -> ControlAction {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        // 1. Window tiling
        if ["tile left", "snap left", "left half", "move left"].contains(where: { lower.contains($0) }) {
            return .tileWindow(.leftHalf)
        }
        if ["tile right", "snap right", "right half", "move right"].contains(where: { lower.contains($0) }) {
            return .tileWindow(.rightHalf)
        }
        if ["top half", "tile top"].contains(where: { lower.contains($0) }) {
            return .tileWindow(.topHalf)
        }
        if ["bottom half", "tile bottom"].contains(where: { lower.contains($0) }) {
            return .tileWindow(.bottomHalf)
        }
        if ["maximize", "full screen", "fill screen"].contains(where: { lower == $0 || lower.hasPrefix($0) }) {
            return .tileWindow(.maximize)
        }
        if ["center window", "center"].contains(where: { lower == $0 }) {
            return .tileWindow(.center)
        }

        // 2. Scroll
        if lower == "scroll down" || lower == "page down" {
            return .scroll(.down)
        }
        if lower == "scroll up" || lower == "page up" {
            return .scroll(.up)
        }

        // 3. Common shortcuts
        if lower == "undo" { return .pressShortcut(.undo) }
        if lower == "copy" { return .pressShortcut(.copy) }
        if lower == "paste" { return .pressShortcut(.paste) }
        if lower == "find" || lower == "open find" { return .pressShortcut(.find) }
        if lower == "new tab" { return .pressShortcut(.newTab) }
        if lower == "close tab" { return .pressShortcut(.closeTab) }
        if lower == "quit" || lower == "quit app" { return .pressShortcut(.quitApp) }

        // 4. Open / switch app
        for prefix in ["open ", "launch ", "switch to "] {
            if lower.hasPrefix(prefix) {
                let target = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !target.isEmpty {
                    return .openApp(target)
                }
            }
        }

        // 5. Explicit closed menu command ("menu export as pdf" or exact match in availableMenus)
        let menuQuery: String
        if lower.hasPrefix("menu ") {
            menuQuery = String(trimmed.dropFirst("menu ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            menuQuery = trimmed
        }

        let normalizedQuery = menuQuery.lowercased().replacingOccurrences(of: "…", with: "")
        if let exact = availableMenus.first(where: {
            $0.isEnabled && $0.title.lowercased().replacingOccurrences(of: "…", with: "") == normalizedQuery
        }) {
            return .pressMenuCommand(menuPath: exact.menuPath, title: exact.title)
        }

        if lower.hasPrefix("export as ") || lower.hasPrefix("menu ") {
            return .pressMenuCommand(menuPath: ["Menu"], title: menuQuery)
        }

        return .unknown(trimmed)
    }
}

/// Executes approved macOS control actions safely and writes every outcome to ControlAuditLog.
public final class AppControlEngine {
    public let menuScanner = ClosedMenuScanner()
    public let auditLog: ControlAuditLog

    public init(auditLog: ControlAuditLog = ControlAuditLog()) {
        self.auditLog = auditLog
    }

    public func plan(
        request: String,
        targetBundleID: String = "",
        isSecureField: Bool = false,
        extraBlockedApps: [String] = [],
        availableMenus: [ClosedMenuCommand] = []
    ) -> ControlPlan {
        let action = AppControlRouter.parse(request, availableMenus: availableMenus)
        let safety = ControlSafetyGate.evaluate(
            action: action,
            rawRequest: request,
            targetBundleID: targetBundleID,
            isSecureField: isSecureField,
            extraBlockedApps: extraBlockedApps
        )
        return ControlPlan(rawRequest: request, action: action, safety: safety)
    }

    public func execute(_ plan: ControlPlan, userConfirmed: Bool = false) -> String {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = frontApp?.localizedName ?? "Unknown"
        let pid = frontApp?.processIdentifier ?? 0

        switch plan.safety {
        case .deny(let reason):
            auditLog.record(ControlAuditEntry(request: plan.rawRequest, actionSummary: plan.action.summary, targetApp: appName, outcome: "denied: \(reason)"))
            return "Blocked: \(reason)"
        case .confirm(let reason) where !userConfirmed:
            auditLog.record(ControlAuditEntry(request: plan.rawRequest, actionSummary: plan.action.summary, targetApp: appName, outcome: "awaiting_confirm"))
            return "Needs confirmation: \(reason)"
        default:
            break
        }

        let resultMessage: String
        switch plan.action {
        case .tileWindow(let layout):
            resultMessage = tileFrontmostWindow(layout: layout, pid: pid)
                ? "Tiled \(appName): \(layout.displayName)"
                : "Could not resize \(appName) (check Accessibility permission)."

        case .openApp(let name):
            resultMessage = openApplication(named: name)
                ? "Opened \(name)"
                : "Could not find app '\(name)'."

        case .pressShortcut(let shortcut):
            postShortcut(shortcut)
            resultMessage = "Sent \(shortcut.displayName) to \(appName)"

        case .pressMenuCommand(_, let title):
            if let pressed = menuScanner.pressCommand(named: title, pid: pid) {
                resultMessage = "Ran menu command: \(pressed.displayName)"
            } else {
                resultMessage = "Menu command '\(title)' not found in \(appName)."
            }

        case .scroll(let direction):
            postScroll(direction)
            resultMessage = direction == .down ? "Scrolled down" : "Scrolled up"

        case .unknown(let raw):
            resultMessage = "Unknown command: \(raw)"
        }

        auditLog.record(
            ControlAuditEntry(
                request: plan.rawRequest,
                actionSummary: plan.action.summary,
                targetApp: appName,
                outcome: resultMessage
            )
        )
        return resultMessage
    }

    private func tileFrontmostWindow(layout: WindowTileLayout, pid: pid_t) -> Bool {
        guard pid > 0, AXIsProcessTrusted(), let screen = NSScreen.main else { return false }
        let app = AXUIElementCreateApplication(pid)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let raw = winRef, CFGetTypeID(raw) == AXUIElementGetTypeID()
        else { return false }
        let window = raw as! AXUIElement

        // Convert AppKit visibleFrame to Quartz top-left coordinates for AXPosition.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let visible = screen.visibleFrame
        let quartzVisible = CGRect(
            x: visible.minX,
            y: primaryHeight - visible.maxY,
            width: visible.width,
            height: visible.height
        )
        let target = layout.targetFrame(in: quartzVisible)

        var pos = target.origin
        var size = target.size
        guard let posVal = AXValueCreate(.cgPoint, &pos),
              let sizeVal = AXValueCreate(.cgSize, &size)
        else { return false }

        let pStatus = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        let sStatus = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        return pStatus == .success || sStatus == .success
    }

    private func openApplication(named name: String) -> Bool {
        let candidates = [
            URL(fileURLWithPath: "/Applications/\(name).app"),
            URL(fileURLWithPath: "/System/Applications/\(name).app"),
            URL(fileURLWithPath: "/System/Applications/Utilities/\(name).app"),
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        return false
    }

    private func postShortcut(_ shortcut: ShortcutAction) {
        let keyCode: Int
        let flags: CGEventFlags = .maskCommand
        switch shortcut {
        case .undo: keyCode = kVK_ANSI_Z
        case .copy: keyCode = kVK_ANSI_C
        case .paste: keyCode = kVK_ANSI_V
        case .find: keyCode = kVK_ANSI_F
        case .newTab: keyCode = kVK_ANSI_T
        case .closeTab: keyCode = kVK_ANSI_W
        case .quitApp: keyCode = kVK_ANSI_Q
        }
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keyCode), keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keyCode), keyDown: false)
        else { return }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func postScroll(_ direction: ScrollDirection) {
        let delta: Int32 = direction == .down ? -6 : 6
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)
        else { return }
        event.post(tap: .cghidEventTap)
    }
}
