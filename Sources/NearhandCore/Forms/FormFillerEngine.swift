import AppKit
import ApplicationServices
import Foundation

public struct DiscoveredFormField: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var placeholder: String
    public var role: String
    public var isSecure: Bool
    public var currentValue: String

    public init(
        id: String = UUID().uuidString,
        label: String,
        placeholder: String = "",
        role: String = "AXTextField",
        isSecure: Bool = false,
        currentValue: String = ""
    ) {
        self.id = id
        self.label = label
        self.placeholder = placeholder
        self.role = role
        self.isSecure = isSecure
        self.currentValue = currentValue
    }
}

public struct FormFieldMatch: Equatable, Identifiable, Sendable {
    public var id: String { field.id }
    public var field: DiscoveredFormField
    public var suggestion: Suggestion
    public var isEnabled: Bool

    public init(field: DiscoveredFormField, suggestion: Suggestion, isEnabled: Bool = true) {
        self.field = field
        self.suggestion = suggestion
        self.isEnabled = isEnabled
    }
}

public struct FormFillPlan: Equatable, Sendable {
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    public var urlString: String?
    public var matches: [FormFieldMatch]
    public var skippedSecureCount: Int
    /// Safety invariant: Nearhand NEVER clicks Submit, Pay, or Confirm automatically.
    public let neverAutoSubmits: Bool = true

    public init(
        appName: String,
        bundleID: String,
        windowTitle: String,
        urlString: String? = nil,
        matches: [FormFieldMatch],
        skippedSecureCount: Int = 0
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.urlString = urlString
        self.matches = matches
        self.skippedSecureCount = skippedSecureCount
    }

    public var requiresTouchID: Bool {
        matches.contains { $0.isEnabled && $0.suggestion.requiresTouchID }
    }
}

/// Pure, unit-testable form planner matching multiple discovered fields against local Vault + SQLiteStore.
public enum FormPlanBuilder {
    public static func buildPlan(
        appName: String,
        bundleID: String,
        windowTitle: String,
        urlString: String? = nil,
        fields: [DiscoveredFormField],
        ranker: SuggestionRanker
    ) -> FormFillPlan {
        if PrivacyPolicy.isBlockedApp(bundleID) {
            return FormFillPlan(
                appName: appName,
                bundleID: bundleID,
                windowTitle: windowTitle,
                urlString: urlString,
                matches: [],
                skippedSecureCount: fields.count
            )
        }

        var matches: [FormFieldMatch] = []
        var skippedSecure = 0

        for field in fields {
            if field.isSecure || field.role == "AXSecureTextField" {
                skippedSecure += 1
                continue
            }
            let lower = "\(field.label) \(field.placeholder)".lowercased()
            if lower.contains("password") || lower.contains("passcode") || lower.contains("cvv") || lower.contains("otp") {
                skippedSecure += 1
                continue
            }
            let snapshot = ScreenContextSnapshot(
                appName: appName,
                bundleID: bundleID,
                windowTitle: windowTitle,
                urlString: urlString,
                focusedRole: field.role,
                focusedLabel: field.label,
                focusedPlaceholder: field.placeholder
            )
            let (_, suggestions) = ranker.suggest(for: snapshot, limit: 1)
            if let best = suggestions.first, best.score >= 45, !best.insertPayload.isFile {
                matches.append(FormFieldMatch(field: field, suggestion: best, isEnabled: true))
            }
        }

        return FormFillPlan(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            urlString: urlString,
            matches: matches,
            skippedSecureCount: skippedSecure
        )
    }
}

/// Live macOS Accessibility form inspector & executor. Always stops after filling fields — never clicks Submit.
public final class LiveFormFiller {
    private var liveElementMap: [String: AXUIElement] = [:]

    public init() {}

    public func inspectFrontmostForm(ranker: SuggestionRanker) -> FormFillPlan? {
        liveElementMap.removeAll()
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication
        else { return nil }

        let bundleID = app.bundleIdentifier ?? ""
        let appName = app.localizedName ?? ""
        guard !PrivacyPolicy.isBlockedApp(bundleID) else { return nil }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.05)

        guard let window = copyElement(axApp, kAXFocusedWindowAttribute as String) else { return nil }
        let windowTitle = copyString(window, kAXTitleAttribute as String) ?? ""
        let urlString = copyString(window, "AXDocument")

        var discovered: [DiscoveredFormField] = []
        let deadline = CFAbsoluteTimeGetCurrent() + 0.15
        walkFields(element: window, depth: 0, deadline: deadline, out: &discovered)

        return FormPlanBuilder.buildPlan(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            urlString: urlString,
            fields: discovered,
            ranker: ranker
        )
    }

    @discardableResult
    public func executeApprovedPlan(_ plan: FormFillPlan, ranker: SuggestionRanker) -> Int {
        var filled = 0
        for match in plan.matches where match.isEnabled {
            guard let element = liveElementMap[match.field.id],
                  let payload = ranker.resolveApprovedPayload(for: match.suggestion),
                  case .text(let value) = payload,
                  !value.isEmpty
            else { continue }

            let status = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFTypeRef)
            if status == .success {
                filled += 1
            }
        }
        return filled
    }

    private func walkFields(
        element: AXUIElement,
        depth: Int,
        deadline: CFAbsoluteTime,
        out: inout [DiscoveredFormField]
    ) {
        guard depth <= 8, out.count < 30, CFAbsoluteTimeGetCurrent() < deadline else { return }

        let role = copyString(element, kAXRoleAttribute as String) ?? ""
        let subrole = copyString(element, kAXSubroleAttribute as String) ?? ""

        if role == "AXSecureTextField" || subrole == "AXSecureTextField" {
            out.append(DiscoveredFormField(label: "Secure Field", role: role, isSecure: true))
            return
        }

        if role == "AXTextField" || role == "AXTextArea" || role == "AXComboBox" {
            let label = firstNonEmpty([
                copyString(element, kAXTitleAttribute as String),
                copyString(element, kAXDescriptionAttribute as String),
            ])
            let placeholder = copyString(element, "AXPlaceholderValue") ?? ""
            let current = copyString(element, kAXValueAttribute as String) ?? ""
            if !label.isEmpty || !placeholder.isEmpty {
                let id = "ax-field-\(out.count)"
                liveElementMap[id] = element
                out.append(
                    DiscoveredFormField(
                        id: id,
                        label: label.isEmpty ? placeholder : label,
                        placeholder: placeholder,
                        role: role,
                        isSecure: false,
                        currentValue: current
                    )
                )
            }
            return
        }

        for child in copyElements(element, kAXChildrenAttribute as String).prefix(40) {
            walkFields(element: child, depth: depth + 1, deadline: deadline, out: &out)
        }
    }

    private func copyCF(_ element: AXUIElement, _ attr: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success ? value : nil
    }

    private func copyString(_ element: AXUIElement, _ attr: String) -> String? {
        copyCF(element, attr) as? String
    }

    private func copyElement(_ element: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let raw = copyCF(element, attr), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private func copyElements(_ element: AXUIElement, _ attr: String) -> [AXUIElement] {
        guard let raw = copyCF(element, attr) as? [Any] else { return [] }
        return raw.compactMap { item in
            let ref = item as CFTypeRef
            return CFGetTypeID(ref) == AXUIElementGetTypeID() ? (ref as! AXUIElement) : nil
        }
    }

    private func firstNonEmpty(_ values: [String?]) -> String {
        for v in values {
            if let s = v?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        }
        return ""
    }
}
