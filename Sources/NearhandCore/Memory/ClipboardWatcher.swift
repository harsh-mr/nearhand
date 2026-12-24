import AppKit
import Foundation

/// Lightweight clipboard watcher that skips password managers and concealed/transient items.
public final class ClipboardWatcher: @unchecked Sendable {
    private let store: SQLiteStore
    private var timer: Timer?
    private var lastChangeCount: Int
    private let maxEntries = 40
    private let maxSnippetLength = 4000

    public var isEnabled: Bool = true
    public var extraBlockedApps: [String] = []
    public var onTextCopied: ((String, String) -> Void)?

    public init(store: SQLiteStore) {
        self.store = store
        self.lastChangeCount = NSPasteboard.general.changeCount
    }

    public func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    public func markInternalChange() {
        lastChangeCount = NSPasteboard.general.changeCount
    }

    private func poll() {
        let pasteboard = NSPasteboard.general
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        guard isEnabled else { return }

        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if PrivacyPolicy.isBlockedApp(frontBundle, extraBlocked: extraBlockedApps) {
            return
        }

        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        if !types.isDisjoint(with: PrivacyPolicy.concealedPasteboardTypes) {
            return
        }

        guard let text = pasteboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              text.count >= 2, text.count <= maxSnippetLength
        else { return }

        let appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Clipboard"
        let snippet = String(text.prefix(80)).replacingOccurrences(of: "\n", with: " ")
        let item = MemoryItem(
            id: "clip-\(Int64(Date().timeIntervalSince1970 * 1000))",
            kind: .clipboard,
            title: snippet,
            value: text,
            subtitle: "Copied from \(appName)",
            source: .clipboard,
            sourceLabel: "Clipboard · \(appName)",
            tags: ["clipboard", "recent"]
        )
        try? store.upsert(item, searchableBody: text)
        trimOldClipboardItems()
        onTextCopied?(text, frontBundle)
    }

    private func trimOldClipboardItems() {
        guard let existing = try? store.list(kinds: [.clipboard], limit: maxEntries + 20),
              existing.count > maxEntries
        else { return }
        for item in existing.dropFirst(maxEntries) {
            try? store.delete(id: item.id)
        }
    }
}
