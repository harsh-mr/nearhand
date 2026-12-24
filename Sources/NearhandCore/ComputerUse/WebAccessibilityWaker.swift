import AppKit
import ApplicationServices
import Foundation

/// Wakes Chromium browsers (`AXEnhancedUserInterface`) and Electron apps (`AXManualAccessibility`)
/// so their inner web page UI trees become readable via macOS Accessibility.
/// Leaves apps alone if VoiceOver/another tool already enabled the flag, and restores them on exit.
///
/// Adapted from MIT-licensed Skyfall (Copyright (c) 2026 Kamil Pyć).
public final class WebAccessibilityWaker: @unchecked Sendable {
    public static let shared = WebAccessibilityWaker()

    static let messagingTimeout: Float = 0.15

    static let chromiumBundlePrefixes: [String] = [
        "com.google.chrome",
        "org.chromium.chromium",
        "com.microsoft.edgemac",
        "com.brave.browser",
        "company.thebrowser.browser",
        "com.vivaldi.vivaldi",
        "com.operasoftware.opera",
    ]

    private struct LaunchKey: Hashable {
        var pid: pid_t
        var launchDate: Date?
    }

    private let lock = NSLock()
    private var woken: [LaunchKey: String] = [:]
    private var nonWakeable: Set<LaunchKey> = []
    private var didRegisterExitHook = false

    public init() {}

    /// Determines which AX wake-up flag an app requires, or `nil` for native AppKit/SwiftUI apps.
    public static func wakeFlag(bundleID: String?, bundleURL: URL?) -> String? {
        if let id = bundleID?.lowercased(),
           chromiumBundlePrefixes.contains(where: { id == $0 || id.hasPrefix($0 + ".") })
        {
            return "AXEnhancedUserInterface"
        }
        if let electron = bundleURL?.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"),
           FileManager.default.fileExists(atPath: electron.path)
        {
            return "AXManualAccessibility"
        }
        return nil
    }

    /// Wakes `pid` if it is a Chromium or Electron app that hasn't been woken yet.
    /// Returns `true` when the flag was newly turned on for this process launch.
    @discardableResult
    public func wakeIfNeeded(pid: pid_t) -> Bool {
        guard pid > 0,
              AXIsProcessTrusted(),
              let app = NSRunningApplication(processIdentifier: pid)
        else { return false }

        let key = LaunchKey(pid: pid, launchDate: app.launchDate)

        lock.lock()
        if woken[key] != nil || nonWakeable.contains(key) {
            lock.unlock()
            return false
        }
        lock.unlock()

        guard let flag = Self.wakeFlag(bundleID: app.bundleIdentifier, bundleURL: app.bundleURL) else {
            lock.lock()
            nonWakeable.insert(key)
            lock.unlock()
            return false
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, Self.messagingTimeout)

        // Do not claim ownership if VoiceOver or another assistive tool already enabled it.
        if Self.isFlagEnabled(flag, on: axApp) {
            lock.lock()
            nonWakeable.insert(key)
            lock.unlock()
            return false
        }

        let status = AXUIElementSetAttributeValue(axApp, flag as CFString, kCFBooleanTrue)
        guard status == .success || Self.isFlagEnabled(flag, on: axApp) else {
            return false
        }

        var shouldRegisterExit = false
        lock.lock()
        if !didRegisterExitHook {
            didRegisterExitHook = true
            shouldRegisterExit = true
        }
        woken[key] = flag
        lock.unlock()

        if shouldRegisterExit {
            atexit {
                WebAccessibilityWaker.shared.restoreAll()
            }
        }
        return true
    }

    /// Restores every app woken by Nearhand back to its original Accessibility state.
    public func restoreAll() {
        lock.lock()
        let snapshot = woken
        woken.removeAll()
        lock.unlock()

        for (key, flag) in snapshot {
            guard let app = NSRunningApplication(processIdentifier: key.pid),
                  app.launchDate == key.launchDate
            else { continue }
            let axApp = AXUIElementCreateApplication(key.pid)
            AXUIElementSetMessagingTimeout(axApp, Self.messagingTimeout)
            _ = AXUIElementSetAttributeValue(axApp, flag as CFString, kCFBooleanFalse)
        }
    }

    private static func isFlagEnabled(_ flag: String, on element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, flag as CFString, &value) == .success else {
            return false
        }
        return (value as? Bool) == true
    }
}
