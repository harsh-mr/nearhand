import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Inserts approved text or file attachments into the active app and restores the user's previous clipboard.
public final class UniversalInserter {
    public var onInternalClipboardWrite: (() -> Void)?

    public init() {}

    public func insert(_ payload: InsertPayload, context: ScreenContextSnapshot) {
        switch payload {
        case .text(let string):
            insertText(string)
        case .fileURL(let url):
            if context.isOpenPanelActive {
                insertIntoOpenPanel(fileURL: url)
            } else {
                insertFileURL(url)
            }
        }
    }

    public func insertText(_ text: String) {
        let pasteboard = NSPasteboard.general
        let saved = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setString("1", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        onInternalClipboardWrite?()

        postKeyChord(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            self?.restorePasteboard(saved, to: pasteboard)
        }
    }

    public func insertFileURL(_ url: URL) {
        let pasteboard = NSPasteboard.general
        let saved = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        pasteboard.setString("1", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        onInternalClipboardWrite?()

        postKeyChord(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.restorePasteboard(saved, to: pasteboard)
        }
    }

    private func insertIntoOpenPanel(fileURL: URL) {
        postKeyChord(keyCode: CGKeyCode(kVK_ANSI_G), flags: [.maskCommand, .maskShift])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            self?.insertText(fileURL.path)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.postKeyChord(keyCode: CGKeyCode(kVK_Return), flags: [])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                    self?.postKeyChord(keyCode: CGKeyCode(kVK_Return), flags: [])
                }
            }
        }
    }

    private func postKeyChord(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private struct SavedPasteboardItem {
        let entries: [(NSPasteboard.PasteboardType, Data)]
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [SavedPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let entries: [(NSPasteboard.PasteboardType, Data)] = item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return SavedPasteboardItem(entries: entries)
        }
    }

    private func restorePasteboard(_ saved: [SavedPasteboardItem], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !saved.isEmpty else {
            onInternalClipboardWrite?()
            return
        }
        let objects: [NSPasteboardItem] = saved.map { savedItem in
            let item = NSPasteboardItem()
            for (type, data) in savedItem.entries {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(objects)
        onInternalClipboardWrite?()
    }
}
