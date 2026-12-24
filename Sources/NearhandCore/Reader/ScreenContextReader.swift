import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Reads minimal active-field and window context via macOS Accessibility within a 35 ms budget.
/// Hard-skips password fields, protected content, and blocked password-manager apps.
public final class ScreenContextReader {
    private let timeBudgetSeconds: TimeInterval = 0.035
    private let maxNearbyElements = 25

    public init() {}

    public static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    public static func promptForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    public func capture(extraBlockedApps: [String] = []) -> ScreenContextSnapshot {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return ScreenContextSnapshot()
        }
        let bundleID = app.bundleIdentifier ?? ""
        let appName = app.localizedName ?? ""

        if PrivacyPolicy.isBlockedApp(bundleID, extraBlocked: extraBlockedApps) {
            return ScreenContextSnapshot(
                appName: appName,
                bundleID: bundleID,
                isBlockedApp: true
            )
        }

        let mouseCaret = fallbackMouseRect()
        guard AXIsProcessTrusted() else {
            return ScreenContextSnapshot(
                appName: appName,
                bundleID: bundleID,
                caretRect: mouseCaret
            )
        }

        let start = CFAbsoluteTimeGetCurrent()
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.03)

        let window = copyElement(axApp, attribute: kAXFocusedWindowAttribute as String)
        let windowTitle = window.flatMap { copyString($0, attribute: kAXTitleAttribute as String) } ?? ""
        let windowSubrole = window.flatMap { copyString($0, attribute: kAXSubroleAttribute as String) } ?? ""
        let isOpenPanel = detectOpenPanel(window: window, windowTitle: windowTitle, windowSubrole: windowSubrole)

        var urlString: String?
        if let window {
            urlString = extractURL(from: window)
        }

        guard let focused = copyElement(axApp, attribute: kAXFocusedUIElementAttribute as String) else {
            return ScreenContextSnapshot(
                appName: appName,
                bundleID: bundleID,
                windowTitle: windowTitle,
                urlString: urlString,
                isOpenPanelActive: isOpenPanel,
                caretRect: mouseCaret
            )
        }

        let role = copyString(focused, attribute: kAXRoleAttribute as String) ?? ""
        let subrole = copyString(focused, attribute: kAXSubroleAttribute as String) ?? ""
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" || subrole == "AXProtectedContent" {
            return ScreenContextSnapshot(
                appName: appName,
                bundleID: bundleID,
                windowTitle: windowTitle,
                urlString: urlString,
                focusedRole: role,
                isSecureField: true,
                caretRect: caretRect(for: focused) ?? mouseCaret
            )
        }

        let label = firstNonEmpty([
            copyString(focused, attribute: kAXTitleAttribute as String),
            copyString(focused, attribute: kAXDescriptionAttribute as String),
            linkedLabelText(for: focused),
        ])
        let placeholder = copyString(focused, attribute: "AXPlaceholderValue") ?? ""
        let focusedValue = String((copyString(focused, attribute: kAXValueAttribute as String) ?? "").prefix(240))

        var surrounding: [String] = []
        collectNearbyText(
            from: focused,
            deadline: start + timeBudgetSeconds,
            into: &surrounding
        )

        return ScreenContextSnapshot(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            urlString: urlString,
            focusedRole: role,
            focusedLabel: label,
            focusedPlaceholder: placeholder,
            focusedValue: focusedValue,
            isSecureField: false,
            isBlockedApp: false,
            isOpenPanelActive: isOpenPanel,
            surroundingTexts: Array(surrounding.prefix(8)),
            caretRect: caretRect(for: focused) ?? mouseCaret
        )
    }

    private func detectOpenPanel(window: AXUIElement?, windowTitle: String, windowSubrole: String) -> Bool {
        let lowerTitle = windowTitle.lowercased()
        if lowerTitle == "open" || lowerTitle == "choose file" || lowerTitle == "attach file" {
            return true
        }
        guard let window else { return false }
        if windowSubrole == "AXDialog" {
            let children = copyElements(window, attribute: kAXChildrenAttribute as String)
            return children.contains { child in
                let desc = (copyString(child, attribute: kAXTitleAttribute as String) ?? "").lowercased()
                return desc == "open" || desc == "upload" || desc == "choose"
            }
        }
        return false
    }

    private func extractURL(from window: AXUIElement) -> String? {
        if let doc = copyString(window, attribute: "AXDocument"), !doc.isEmpty {
            return doc
        }
        if let urlAttr = copyURLString(window, attribute: "AXURL"), !urlAttr.isEmpty {
            return urlAttr
        }
        return nil
    }

    private func linkedLabelText(for element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, "AXTitleUIElement" as CFString, &value)
        guard err == .success, let raw = value, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            return nil
        }
        let labelElement = raw as! AXUIElement
        return firstNonEmpty([
            copyString(labelElement, attribute: kAXValueAttribute as String),
            copyString(labelElement, attribute: kAXTitleAttribute as String),
        ])
    }

    private func collectNearbyText(from focused: AXUIElement, deadline: CFAbsoluteTime, into results: inout [String]) {
        var seen = Set<String>()
        var current: AXUIElement? = focused
        var visited = 0

        for _ in 0..<2 {
            guard CFAbsoluteTimeGetCurrent() < deadline, visited < maxNearbyElements,
                  let parent = current.flatMap({ copyElement($0, attribute: kAXParentAttribute as String) })
            else { break }

            let siblings = copyElements(parent, attribute: kAXChildrenAttribute as String)
            for sibling in siblings.prefix(maxNearbyElements) {
                guard CFAbsoluteTimeGetCurrent() < deadline, visited < maxNearbyElements else { break }
                visited += 1
                let role = copyString(sibling, attribute: kAXRoleAttribute as String) ?? ""
                let subrole = copyString(sibling, attribute: kAXSubroleAttribute as String) ?? ""
                if role == "AXSecureTextField" || subrole == "AXSecureTextField" || subrole == "AXProtectedContent" {
                    continue
                }
                if role == "AXStaticText" || role == "AXHeading" || role == "AXButton" || role == "AXLink" {
                    let text = firstNonEmpty([
                        copyString(sibling, attribute: kAXValueAttribute as String),
                        copyString(sibling, attribute: kAXTitleAttribute as String),
                        copyString(sibling, attribute: kAXDescriptionAttribute as String),
                    ])
                    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if cleaned.count >= 2 && cleaned.count <= 240 && seen.insert(cleaned).inserted {
                        results.append(cleaned)
                    }
                }
            }
            current = parent
        }
    }

    private func caretRect(for element: AXUIElement) -> CGRect? {
        if let rangeValue = copyCFType(element, attribute: kAXSelectedTextRangeAttribute as String) {
            var boundsValue: CFTypeRef?
            let err = AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXBoundsForRangeParameterizedAttribute as CFString,
                rangeValue,
                &boundsValue
            )
            if err == .success, let rect = cgRect(from: boundsValue), rect.width >= 0, rect.height > 0 {
                return quartzToAppKit(rect)
            }
        }
        if let pos = cgPoint(from: copyCFType(element, attribute: kAXPositionAttribute as String)),
           let size = cgSize(from: copyCFType(element, attribute: kAXSizeAttribute as String)),
           size.width > 0, size.height > 0
        {
            return quartzToAppKit(CGRect(origin: pos, size: size))
        }
        return nil
    }

    private func fallbackMouseRect() -> CGRect {
        let loc = NSEvent.mouseLocation
        return CGRect(x: loc.x, y: loc.y, width: 2, height: 18)
    }

    private func quartzToAppKit(_ quartz: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        let y = primaryHeight - quartz.origin.y - quartz.size.height
        return CGRect(x: quartz.origin.x, y: y, width: quartz.size.width, height: quartz.size.height)
    }

    // MARK: - AX Helpers

    private func copyCFType(_ element: AXUIElement, attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return err == .success ? value : nil
    }

    private func copyElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        guard let raw = copyCFType(element, attribute: attribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID()
        else { return nil }
        return (raw as! AXUIElement)
    }

    private func copyElements(_ element: AXUIElement, attribute: String) -> [AXUIElement] {
        guard let raw = copyCFType(element, attribute: attribute) as? [Any] else { return [] }
        return raw.compactMap { item in
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return (ref as! AXUIElement)
        }
    }

    private func copyString(_ element: AXUIElement, attribute: String) -> String? {
        copyCFType(element, attribute: attribute) as? String
    }

    private func copyURLString(_ element: AXUIElement, attribute: String) -> String? {
        guard let raw = copyCFType(element, attribute: attribute) else { return nil }
        if let url = raw as? URL { return url.absoluteString }
        return raw as? String
    }

    private func cgRect(from value: CFTypeRef?) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
    }

    private func cgPoint(from value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    private func cgSize(from value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    private func firstNonEmpty(_ candidates: [String?]) -> String {
        for candidate in candidates {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return ""
    }
}
