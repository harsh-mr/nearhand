import AppKit
import ApplicationServices
import Foundation

public struct ClosedMenuCommand: Equatable, Identifiable, Sendable {
    public var id: String { (menuPath + [title]).joined(separator: ">") }
    public var menuPath: [String]
    public var title: String
    public var isEnabled: Bool

    public init(menuPath: [String], title: String, isEnabled: Bool = true) {
        self.menuPath = menuPath
        self.title = title
        self.isEnabled = isEnabled
    }

    public var displayName: String {
        (menuPath + [title]).joined(separator: " › ")
    }
}

/// Reads and presses closed menu-bar items of the frontmost app via Accessibility without opening menus visually.
/// Skips the Apple menu and caps long user lists (History/Bookmarks) at 60 items within a 250 ms budget.
public final class ClosedMenuScanner {
    private let maxMenuItems = 60
    private let budgetSeconds: TimeInterval = 0.25

    public init() {}

    public func listCommands(pid: pid_t) -> [ClosedMenuCommand] {
        guard pid > 0, AXIsProcessTrusted() else { return [] }
        let deadline = CFAbsoluteTimeGetCurrent() + budgetSeconds
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)

        guard let menuBar = copyElement(app, kAXMenuBarAttribute as String) else { return [] }
        let topMenus = copyElements(menuBar, kAXChildrenAttribute as String)
        var results: [ClosedMenuCommand] = []

        for (index, topItem) in topMenus.enumerated() {
            guard CFAbsoluteTimeGetCurrent() < deadline else { break }
            // Index 0 is the Apple menu — belongs to macOS.
            if index == 0 { continue }
            let menuTitle = copyString(topItem, kAXTitleAttribute as String) ?? ""
            guard !menuTitle.isEmpty else { continue }
            let submenus = copyElements(topItem, kAXChildrenAttribute as String)
            for submenu in submenus {
                walkMenu(submenu, path: [menuTitle], depth: 0, deadline: deadline, out: &results)
            }
        }
        return results
    }

    @discardableResult
    public func pressCommand(named query: String, pid: pid_t) -> ClosedMenuCommand? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let normalizedTarget = normalize(query)
        guard !normalizedTarget.isEmpty else { return nil }

        let deadline = CFAbsoluteTimeGetCurrent() + budgetSeconds
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        guard let menuBar = copyElement(app, kAXMenuBarAttribute as String) else { return nil }

        let topMenus = copyElements(menuBar, kAXChildrenAttribute as String)
        for (index, topItem) in topMenus.enumerated() {
            guard CFAbsoluteTimeGetCurrent() < deadline else { break }
            if index == 0 { continue }
            let menuTitle = copyString(topItem, kAXTitleAttribute as String) ?? ""
            guard !menuTitle.isEmpty else { continue }
            for submenu in copyElements(topItem, kAXChildrenAttribute as String) {
                if let hit = findAndPress(
                    in: submenu,
                    path: [menuTitle],
                    target: normalizedTarget,
                    depth: 0,
                    deadline: deadline
                ) {
                    return hit
                }
            }
        }
        return nil
    }

    private func walkMenu(
        _ menu: AXUIElement,
        path: [String],
        depth: Int,
        deadline: CFAbsoluteTime,
        out: inout [ClosedMenuCommand]
    ) {
        guard depth <= 2, CFAbsoluteTimeGetCurrent() < deadline else { return }
        let items = copyElements(menu, kAXChildrenAttribute as String)
        guard items.count <= maxMenuItems else { return }

        for item in items {
            guard CFAbsoluteTimeGetCurrent() < deadline else { break }
            let title = (copyString(item, kAXTitleAttribute as String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let enabled = copyBool(item, kAXEnabledAttribute as String) ?? true
            let submenus = copyElements(item, kAXChildrenAttribute as String)
            if submenus.isEmpty {
                out.append(ClosedMenuCommand(menuPath: path, title: title, isEnabled: enabled))
            } else {
                for sub in submenus {
                    walkMenu(sub, path: path + [title], depth: depth + 1, deadline: deadline, out: &out)
                }
            }
        }
    }

    private func findAndPress(
        in menu: AXUIElement,
        path: [String],
        target: String,
        depth: Int,
        deadline: CFAbsoluteTime
    ) -> ClosedMenuCommand? {
        guard depth <= 2, CFAbsoluteTimeGetCurrent() < deadline else { return nil }
        let items = copyElements(menu, kAXChildrenAttribute as String)
        guard items.count <= maxMenuItems else { return nil }

        for item in items {
            guard CFAbsoluteTimeGetCurrent() < deadline else { break }
            let title = (copyString(item, kAXTitleAttribute as String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let enabled = copyBool(item, kAXEnabledAttribute as String) ?? true
            let submenus = copyElements(item, kAXChildrenAttribute as String)
            if submenus.isEmpty {
                if enabled && normalize(title) == target {
                    if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                        return ClosedMenuCommand(menuPath: path, title: title, isEnabled: true)
                    }
                }
            } else {
                for sub in submenus {
                    if let hit = findAndPress(in: sub, path: path + [title], target: target, depth: depth + 1, deadline: deadline) {
                        return hit
                    }
                }
            }
        }
        return nil
    }

    private func normalize(_ text: String) -> String {
        text
            .lowercased()
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func copyCF(_ element: AXUIElement, _ attr: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success ? value : nil
    }

    private func copyString(_ element: AXUIElement, _ attr: String) -> String? {
        copyCF(element, attr) as? String
    }

    private func copyBool(_ element: AXUIElement, _ attr: String) -> Bool? {
        copyCF(element, attr) as? Bool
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
}
