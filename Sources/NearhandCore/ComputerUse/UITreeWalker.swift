import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Multi-Display Geometry

/// Represents an active display in Quartz global coordinates (top-left origin).
/// Adapted from MIT-licensed Skyfall (Copyright (c) 2026 Kamil Pyć).
public struct DisplayGeometry: Codable, Equatable, Sendable {
    public var id: UInt32
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// 1-based display index (main display is 1).
    public var captureIndex: Int

    public init(id: UInt32, x: Double, y: Double, width: Double, height: Double, captureIndex: Int) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.captureIndex = captureIndex
    }

    public var frame: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    public func contains(x: Double, y: Double) -> Bool {
        x >= self.x && y >= self.y && x < self.x + width && y < self.y + height
    }

    public static func activeDisplays() -> [DisplayGeometry] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let main = CGMainDisplayID()
        let ordered = ids.sorted { a, b in
            if a == main { return true }
            if b == main { return false }
            return a < b
        }
        return ordered.enumerated().map { idx, id in
            let b = CGDisplayBounds(id)
            return DisplayGeometry(id: id, x: b.origin.x, y: b.origin.y, width: b.size.width, height: b.size.height, captureIndex: idx + 1)
        }
    }

    public static func mainDisplay() -> DisplayGeometry {
        if let first = activeDisplays().first { return first }
        let mainID = CGMainDisplayID()
        let b = CGDisplayBounds(mainID)
        return DisplayGeometry(id: mainID, x: b.origin.x, y: b.origin.y, width: max(1, b.size.width), height: max(1, b.size.height), captureIndex: 1)
    }

    public static func frontWindowFrame(pid: pid_t) -> CGRect? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for window in info {
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, owner == pid else { continue }
            let layer = (window[kCGWindowLayer as String] as? Int) ?? 0
            guard layer == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width > 1, frame.height > 1
            else { continue }
            return frame
        }
        return nil
    }

    public static func targetDisplay(pid: pid_t? = nil) -> DisplayGeometry {
        let displays = activeDisplays()
        guard !displays.isEmpty else { return mainDisplay() }
        if let pid, let window = frontWindowFrame(pid: pid) {
            if let match = displays.first(where: { $0.contains(x: window.midX, y: window.midY) }) {
                return match
            }
        }
        let mouse = NSEvent.mouseLocation
        let primaryHeight = displays.first?.height ?? CGDisplayBounds(CGMainDisplayID()).height
        let cgY = primaryHeight - mouse.y
        if let match = displays.first(where: { $0.contains(x: mouse.x, y: cgY) }) {
            return match
        }
        return displays[0]
    }
}

// MARK: - UI Element Tree Models

public final class AXElementHandle: @unchecked Sendable {
    public let element: AXUIElement

    public init(_ element: AXUIElement) {
        self.element = element
    }
}

public struct UIElementNode: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var role: String
    public var subrole: String
    public var label: String
    public var value: String
    public var help: String
    public var frame: CGRect
    public var isEnabled: Bool
    public var isSecure: Bool
    public var isInteractive: Bool
    public var axHandle: AXElementHandle?

    enum CodingKeys: String, CodingKey {
        case id, role, subrole, label, value, help, frame, isEnabled, isSecure, isInteractive
    }

    public init(
        id: String,
        role: String,
        subrole: String = "",
        label: String,
        value: String = "",
        help: String = "",
        frame: CGRect = .zero,
        isEnabled: Bool = true,
        isSecure: Bool = false,
        isInteractive: Bool = true,
        axHandle: AXElementHandle? = nil
    ) {
        self.id = id
        self.role = role
        self.subrole = subrole
        self.label = label
        self.value = value
        self.help = help
        self.frame = frame
        self.isEnabled = isEnabled
        self.isSecure = isSecure
        self.isInteractive = isInteractive
        self.axHandle = axHandle
    }

    public var center: CGPoint {
        CGPoint(x: frame.midX, y: frame.midY)
    }

    public var shortRole: String {
        role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
    }

    public static func == (lhs: UIElementNode, rhs: UIElementNode) -> Bool {
        lhs.id == rhs.id &&
            lhs.role == rhs.role &&
            lhs.subrole == rhs.subrole &&
            lhs.label == rhs.label &&
            lhs.value == rhs.value &&
            lhs.help == rhs.help &&
            lhs.frame == rhs.frame &&
            lhs.isEnabled == rhs.isEnabled &&
            lhs.isSecure == rhs.isSecure &&
            lhs.isInteractive == rhs.isInteractive
    }
}

public struct ScreenUIState: Codable, Equatable, Sendable {
    public var appName: String
    public var bundleID: String
    public var pid: Int32
    public var windowTitle: String
    public var urlString: String?
    public var displayFrame: CGRect
    public var elements: [UIElementNode]
    public var isBlockedApp: Bool
    public var isSecureFocused: Bool
    public var capturedAt: Date
    public var stateFingerprint: String

    public init(
        appName: String = "",
        bundleID: String = "",
        pid: Int32 = 0,
        windowTitle: String = "",
        urlString: String? = nil,
        displayFrame: CGRect = .zero,
        elements: [UIElementNode] = [],
        isBlockedApp: Bool = false,
        isSecureFocused: Bool = false,
        capturedAt: Date = Date()
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.pid = pid
        self.windowTitle = windowTitle
        self.urlString = urlString
        self.displayFrame = displayFrame
        self.elements = elements
        self.isBlockedApp = isBlockedApp
        self.isSecureFocused = isSecureFocused
        self.capturedAt = capturedAt
        self.stateFingerprint = Self.computeFingerprint(windowTitle: windowTitle, urlString: urlString, elements: elements)
    }

    public static func computeFingerprint(windowTitle: String, urlString: String?, elements: [UIElementNode]) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        func mix(_ str: String) {
            for b in str.utf8 {
                hash ^= UInt64(b)
                hash &*= 1_099_511_628_211
            }
            hash ^= 0xFF
            hash &*= 1_099_511_628_211
        }
        mix(windowTitle)
        mix(urlString ?? "")
        for el in elements.prefix(80) {
            mix(el.role)
            mix(el.label)
            mix(el.isSecure ? "secure" : String(el.value.prefix(32)))
            mix("\(Int(el.frame.origin.x))x\(Int(el.frame.origin.y))")
        }
        return String(format: "%016llx", hash)
    }

    public func compactDescription(maxElements: Int = 50) -> String {
        if isBlockedApp || isSecureFocused {
            return "[BLOCKED_PROTECTED_CONTEXT]"
        }
        var lines: [String] = [
            "App: \(appName) (\(bundleID))",
            "Window: \(windowTitle)",
        ]
        if let urlString, !urlString.isEmpty {
            lines.append("URL: \(urlString)")
        }
        let shown = elements.prefix(max(1, maxElements))
        if shown.isEmpty {
            lines.append("Elements: (none readable — enable Accessibility or Screen Vision)")
        } else {
            lines.append("Elements (\(elements.count) total, showing \(shown.count)):")
            for el in shown {
                let state = el.isEnabled ? "" : " [disabled]"
                let secure = el.isSecure ? " [secure]" : ""
                let coords = el.frame.width > 0 ? " @(\(Int(el.center.x)),\(Int(el.center.y)))" : ""
                lines.append("  [\(el.id)] \(el.shortRole) \"\(el.label)\"\(state)\(secure)\(coords)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Batched AX UI Tree Walker & Cursor Hit-Testing

public final class UITreeWalker: @unchecked Sendable {
    private static let walkAttributes = [
        "AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXPlaceholderValue",
        "AXValue", "AXHelp", "AXEnabled", "AXPosition", "AXSize",
    ]

    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
        "AXComboBox", "AXCheckBox", "AXRadioButton", "AXSwitch", "AXToggle",
        "AXTab", "AXRadioGroup", "AXTextField", "AXTextArea", "AXSearchField",
        "AXSlider", "AXIncrementor", "AXColorWell", "AXDisclosureTriangle",
        "AXRow", "AXCell", "AXSecureTextField",
    ]

    private let maxDepth: Int
    private let maxElements: Int
    private let timeBudgetSeconds: TimeInterval

    public init(maxDepth: Int = 14, maxElements: Int = 200, timeBudgetSeconds: TimeInterval = 0.35) {
        self.maxDepth = maxDepth
        self.maxElements = maxElements
        self.timeBudgetSeconds = timeBudgetSeconds
    }

    public func captureFrontmost(extraBlockedApps: [String] = []) -> ScreenUIState {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return ScreenUIState()
        }
        let bundleID = app.bundleIdentifier ?? ""
        let appName = app.localizedName ?? ""
        let pid = app.processIdentifier

        if PrivacyPolicy.isBlockedApp(bundleID, extraBlocked: extraBlockedApps) {
            return ScreenUIState(appName: appName, bundleID: bundleID, pid: pid, isBlockedApp: true)
        }

        let display = DisplayGeometry.targetDisplay(pid: pid)
        guard AXIsProcessTrusted() else {
            return ScreenUIState(appName: appName, bundleID: bundleID, pid: pid, displayFrame: display.frame)
        }

        // Wake Chromium / Electron inner web page trees lazily.
        if WebAccessibilityWaker.shared.wakeIfNeeded(pid: pid) {
            usleep(180_000)
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.08)

        let window = copyElement(axApp, attribute: kAXFocusedWindowAttribute as String)
        let windowTitle = window.flatMap { copyString($0, attribute: kAXTitleAttribute as String) } ?? ""
        let urlString = window.flatMap { copyURL($0) }

        var isSecureFocused = false
        if let focused = copyElement(axApp, attribute: kAXFocusedUIElementAttribute as String) {
            let role = copyString(focused, attribute: kAXRoleAttribute as String) ?? ""
            let subrole = copyString(focused, attribute: kAXSubroleAttribute as String) ?? ""
            if role == "AXSecureTextField" || subrole == "AXSecureTextField" || subrole == "AXProtectedContent" {
                isSecureFocused = true
            }
        }

        guard let root = window else {
            return ScreenUIState(
                appName: appName,
                bundleID: bundleID,
                pid: pid,
                windowTitle: windowTitle,
                urlString: urlString,
                displayFrame: display.frame,
                isSecureFocused: isSecureFocused
            )
        }

        var nodes: [UIElementNode] = []
        let deadline = CFAbsoluteTimeGetCurrent() + timeBudgetSeconds
        walk(element: root, depth: 0, deadline: deadline, out: &nodes)

        return ScreenUIState(
            appName: appName,
            bundleID: bundleID,
            pid: pid,
            windowTitle: windowTitle,
            urlString: urlString,
            displayFrame: display.frame,
            elements: nodes,
            isBlockedApp: false,
            isSecureFocused: isSecureFocused
        )
    }

    /// Hit-tests the control currently under the mouse cursor without requiring a screenshot.
    public func elementUnderMouse(extraBlockedApps: [String] = []) -> UIElementNode? {
        guard AXIsProcessTrusted() else { return nil }
        let loc = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        let quartzX = Float(loc.x)
        let quartzY = Float(primaryHeight - loc.y)

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.08)
        var hit: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(systemWide, quartzX, quartzY, &hit)
        guard err == .success, let element = hit else { return nil }

        var pid: pid_t = 0
        if AXUIElementGetPid(element, &pid) == .success,
           let app = NSRunningApplication(processIdentifier: pid),
           PrivacyPolicy.isBlockedApp(app.bundleIdentifier ?? "", extraBlocked: extraBlockedApps)
        {
            return nil
        }

        let attrs = copyMultipleAttributes(element, names: Self.walkAttributes)
        let role = cfToString(attrs["AXRole"]) ?? ""
        let subrole = cfToString(attrs["AXSubrole"]) ?? ""
        let isSecure = role == "AXSecureTextField" || subrole == "AXSecureTextField" || subrole == "AXProtectedContent"
        let label = resolveLabel(attrs: attrs, role: role, isSecure: isSecure)
        let value = isSecure ? "" : String((cfToString(attrs["AXValue"]) ?? "").prefix(120))
        let help = String((cfToString(attrs["AXHelp"]) ?? "").prefix(120))
        let enabled = cfToBool(attrs["AXEnabled"]) ?? true
        let frame = frameFrom(attrs: attrs)

        return UIElementNode(
            id: "cursor",
            role: role,
            subrole: subrole,
            label: label.isEmpty ? (role.isEmpty ? "Unknown control" : role) : label,
            value: value,
            help: help,
            frame: frame,
            isEnabled: enabled,
            isSecure: isSecure,
            isInteractive: Self.interactiveRoles.contains(role),
            axHandle: AXElementHandle(element)
        )
    }

    private func walk(element: AXUIElement, depth: Int, deadline: CFAbsoluteTime, out: inout [UIElementNode]) {
        guard depth <= maxDepth, out.count < maxElements, CFAbsoluteTimeGetCurrent() < deadline else { return }

        let attrs = copyMultipleAttributes(element, names: Self.walkAttributes)
        let role = cfToString(attrs["AXRole"]) ?? ""
        let subrole = cfToString(attrs["AXSubrole"]) ?? ""
        let isSecure = role == "AXSecureTextField" || subrole == "AXSecureTextField" || subrole == "AXProtectedContent"
        let isInteractive = Self.interactiveRoles.contains(role)
        let label = resolveLabel(attrs: attrs, role: role, isSecure: isSecure)
        let value = isSecure ? "" : String((cfToString(attrs["AXValue"]) ?? "").prefix(120))
        let help = String((cfToString(attrs["AXHelp"]) ?? "").prefix(120))
        let enabled = cfToBool(attrs["AXEnabled"]) ?? true
        let frame = frameFrom(attrs: attrs)

        let keepText = (role == "AXStaticText" || role == "AXHeading") && !label.isEmpty
        if (isInteractive && (!label.isEmpty || frame.width > 4 || isSecure)) || keepText {
            let id = "e\(out.count + 1)"
            out.append(UIElementNode(
                id: id,
                role: role,
                subrole: subrole,
                label: label.isEmpty ? (isSecure ? "Password Field" : role) : String(label.prefix(120)),
                value: value,
                help: help,
                frame: frame,
                isEnabled: enabled,
                isSecure: isSecure,
                isInteractive: isInteractive,
                axHandle: isSecure ? nil : AXElementHandle(element)
            ))
        }

        guard !isSecure else { return }
        for child in copyElements(element, attribute: kAXChildrenAttribute as String).prefix(48) {
            walk(element: child, depth: depth + 1, deadline: deadline, out: &out)
        }
    }

    private func resolveLabel(attrs: [String: CFTypeRef], role: String, isSecure: Bool) -> String {
        var candidates: [String?] = [
            cfToString(attrs["AXTitle"]),
            cfToString(attrs["AXDescription"]),
            cfToString(attrs["AXPlaceholderValue"]),
            cfToString(attrs["AXHelp"]),
        ]
        if !isSecure && (role == "AXStaticText" || role == "AXHeading" || role == "AXTextField" || role == "AXTextArea") {
            candidates.append(cfToString(attrs["AXValue"]))
        }
        for c in candidates {
            if let s = c?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
        }
        return ""
    }

    private func frameFrom(attrs: [String: CFTypeRef]) -> CGRect {
        guard let pos = cfToPoint(attrs["AXPosition"]),
              let size = cfToSize(attrs["AXSize"]),
              size.width >= 0, size.height >= 0
        else { return .zero }
        return CGRect(origin: pos, size: size)
    }

    private func copyMultipleAttributes(_ element: AXUIElement, names: [String]) -> [String: CFTypeRef] {
        var out: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &out)
        if status == .success, let values = out as? [CFTypeRef], values.count == names.count {
            var dict: [String: CFTypeRef] = [:]
            for (name, val) in zip(names, values) {
                if CFGetTypeID(val) == AXValueGetTypeID(), AXValueGetType(val as! AXValue) == .axError {
                    continue
                }
                if CFGetTypeID(val) == CFNullGetTypeID() { continue }
                dict[name] = val
            }
            return dict
        }
        var fallback: [String: CFTypeRef] = [:]
        for name in names {
            var val: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, name as CFString, &val) == .success, let val {
                fallback[name] = val
            }
        }
        return fallback
    }

    private func copyCF(_ element: AXUIElement, attribute: String) -> CFTypeRef? {
        var val: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &val) == .success ? val : nil
    }

    private func copyElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        guard let raw = copyCF(element, attribute: attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private func copyElements(_ element: AXUIElement, attribute: String) -> [AXUIElement] {
        guard let raw = copyCF(element, attribute: attribute) as? [Any] else { return [] }
        return raw.compactMap { item in
            let ref = item as CFTypeRef
            return CFGetTypeID(ref) == AXUIElementGetTypeID() ? (ref as! AXUIElement) : nil
        }
    }

    private func copyString(_ element: AXUIElement, attribute: String) -> String? {
        cfToString(copyCF(element, attribute: attribute))
    }

    private func copyURL(_ window: AXUIElement) -> String? {
        if let doc = copyString(window, attribute: "AXDocument"), !doc.isEmpty { return doc }
        if let raw = copyCF(window, attribute: "AXURL") {
            if let url = raw as? URL { return url.absoluteString }
            if let s = raw as? String, !s.isEmpty { return s }
        }
        return nil
    }

    private func cfToString(_ val: CFTypeRef?) -> String? {
        guard let val, CFGetTypeID(val) == CFStringGetTypeID() else { return nil }
        return (val as! CFString) as String
    }

    private func cfToBool(_ val: CFTypeRef?) -> Bool? {
        guard let val else { return nil }
        return (val as? NSNumber)?.boolValue
    }

    private func cfToPoint(_ val: CFTypeRef?) -> CGPoint? {
        guard let val, CFGetTypeID(val) == AXValueGetTypeID(), AXValueGetType(val as! AXValue) == .cgPoint else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(val as! AXValue, .cgPoint, &p) ? p : nil
    }

    private func cfToSize(_ val: CFTypeRef?) -> CGSize? {
        guard let val, CFGetTypeID(val) == AXValueGetTypeID(), AXValueGetType(val as! AXValue) == .cgSize else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(val as! AXValue, .cgSize, &s) ? s : nil
    }
}

// MARK: - Pure UI Element Matching & Vision OCR Coordinate Conversion

public enum UITreeMatcher {
    public static func findBest(query: String, in elements: [UIElementNode]) -> UIElementNode? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowerQuery = trimmed.lowercased()
        let queryTokens = tokenize(lowerQuery)

        var bestNode: UIElementNode?
        var bestScore: Double = 0

        for node in elements where node.isEnabled && !node.isSecure {
            let labelLower = node.label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !labelLower.isEmpty else { continue }

            var score: Double = 0
            if labelLower == lowerQuery {
                score = 100
            } else if labelLower.hasPrefix(lowerQuery) || lowerQuery.hasPrefix(labelLower) {
                score = 80
            } else if labelLower.contains(lowerQuery) {
                score = 68
            } else if !queryTokens.isEmpty {
                let targetTokens = tokenize(labelLower + " " + node.help.lowercased())
                let overlap = queryTokens.intersection(targetTokens).count
                if overlap > 0 {
                    score = 60.0 * (Double(overlap) / Double(queryTokens.count))
                }
            }

            guard score > 0 else { continue }

            if ["AXButton", "AXLink", "AXTab", "AXTextField", "AXTextArea", "AXCheckBox", "AXPopUpButton", "AXMenuItem"].contains(node.role) {
                score += 12
            } else if node.isInteractive {
                score += 6
            }
            if node.isEnabled {
                score += 10
            }

            if score > bestScore {
                bestScore = score
                bestNode = node
            }
        }
        return bestScore >= 30 ? bestNode : nil
    }

    /// Converts a matching Apple Vision OCR region (bottom-left normalized coords) to Quartz display coordinates.
    public static func matchOCR(query: String, regions: [OCRRegion], displayFrame: CGRect) -> CGPoint? {
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }

        let match = regions.first { $0.text.lowercased() == lower }
            ?? regions.first { $0.text.lowercased().contains(lower) }
        guard let hit = match else { return nil }

        let cx = displayFrame.origin.x + hit.normalizedBounds.midX * displayFrame.width
        let cy = displayFrame.origin.y + (1.0 - hit.normalizedBounds.midY) * displayFrame.height
        return CGPoint(x: cx, y: cy)
    }

    private static func tokenize(_ text: String) -> Set<String> {
        Set(
            text.components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 2 }
        )
    }
}

// MARK: - Pointing Intent ("click this", "what am I pointing at?")

public enum PointingIntent: Equatable, Sendable {
    case click
    case describe
}

/// Recognizes cursor-relative commands adapted from MIT-licensed Skyfall `Pointing.swift`.
public enum PointingIntentParser {
    private static let clickVerbs: Set<String> = ["click", "press", "tap", "hit", "push", "select", "choose", "pick"]
    private static let controlNouns: Set<String> = [
        "button", "icon", "link", "item", "thing", "control", "tab", "row",
        "checkbox", "box", "switch", "toggle", "menu", "option", "field", "one",
    ]

    public static func parse(_ raw: String) -> PointingIntent? {
        let cleaned = raw.lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "?.!")))
        var tokens = cleaned.split(separator: " ").map(String.init)
        if let first = tokens.first, ["please", "hey", "can", "could"].contains(first) {
            tokens = Array(tokens.drop(while: { ["please", "hey", "can", "could", "you"].contains($0) }))
        }
        guard let first = tokens.first else { return nil }

        func isUnderMouse(_ slice: ArraySlice<String>) -> Bool {
            var rest = Array(slice)
            if rest == ["this"] || rest == ["here"] || rest == ["right", "here"] { return true }
            if rest.count == 2 && rest[0] == "this" && controlNouns.contains(rest[1]) { return true }
            if rest == ["under", "the", "mouse"] || rest == ["under", "my", "mouse"]
                || rest == ["under", "the", "cursor"] || rest == ["under", "my", "cursor"]
                || rest == ["under", "the", "pointer"] || rest == ["under", "my", "pointer"]
            {
                return true
            }
            if let underIdx = rest.firstIndex(of: "under"), rest.count == underIdx + 3,
               ["the", "my"].contains(rest[underIdx + 1]),
               ["mouse", "cursor", "pointer"].contains(rest[underIdx + 2])
            {
                let prefix = Array(rest[..<underIdx])
                return prefix.isEmpty || prefix == ["what", "is"] || prefix == ["the", "control"] || prefix == ["the", "button"]
            }
            return false
        }

        if clickVerbs.contains(first) {
            var rest = Array(tokens.dropFirst())
            if rest.first == "on" { rest.removeFirst() }
            return isUnderMouse(rest[...]) ? .click : nil
        }

        if first == "explain" {
            return isUnderMouse(tokens.dropFirst()) ? .describe : nil
        }

        if ["what am i pointing at", "what am i hovering over", "what am i hovering on", "what is this", "whats this", "what's this"].contains(cleaned) {
            return .describe
        }

        if first == "what" || first == "whats" || first == "what's" {
            let normalized = first == "what" ? Array(tokens.dropFirst(2)) : Array(tokens.dropFirst())
            if isUnderMouse(normalized[...]) {
                return .describe
            }
        }
        return nil
    }
}
