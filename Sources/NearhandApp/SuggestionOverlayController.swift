import AppKit
import Carbon.HIToolbox
import Foundation
import NearhandCore
import SwiftUI

enum LeakWarningDecision {
    case pasteRedacted
    case pasteOriginal
    case cancel
}

/// Non-activating floating NSPanel anchored near the caret or cursor.
/// Never steals focus from the active app and stays excluded from screen sharing.
@MainActor
final class SuggestionOverlayController {
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var clickOutsideMonitor: Any?
    private var selectedIndex: Int = 0
    private var activeSuggestions: [Suggestion] = []
    private var onPick: ((Suggestion) -> Void)?
    private var currentIntentBadge: String = ""

    func showSuggestions(
        intentBadge: String,
        suggestions: [Suggestion],
        near caretRect: CGRect?,
        onSelect: @escaping (Suggestion) -> Void
    ) {
        dismiss()
        self.currentIntentBadge = intentBadge
        self.activeSuggestions = suggestions
        self.selectedIndex = 0
        self.onPick = onSelect

        let panel = makePanel(size: NSSize(width: 390, height: min(290, 96 + CGFloat(max(1, suggestions.count)) * 58)))
        panel.contentView = NSHostingView(rootView: makeSuggestionsView())
        position(panel, near: caretRect)
        panel.orderFrontRegardless()
        self.panel = panel
        installMonitors()
    }

    func showLeakWarning(
        findings: [LeakFinding],
        originalText: String,
        near caretRect: CGRect?,
        onDecision: @escaping (LeakWarningDecision) -> Void
    ) {
        dismiss()
        let panel = makePanel(size: NSSize(width: 400, height: 190))
        let view = LeakWarningView(
            findings: findings,
            preview: SecretLeakGuard.redact(originalText, findings: findings)
        ) { [weak self] decision in
            self?.dismiss()
            onDecision(decision)
        }
        panel.contentView = NSHostingView(rootView: view)
        position(panel, near: caretRect)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func dismiss() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let clickOutsideMonitor {
            NSEvent.removeMonitor(clickOutsideMonitor)
            self.clickOutsideMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
        activeSuggestions = []
        onPick = nil
    }

    private func makePanel(size: NSSize) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.sharingType = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    private func position(_ panel: NSPanel, near caretRect: CGRect?) {
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let anchor = caretRect.map { NSPoint(x: $0.origin.x, y: $0.origin.y) } ?? NSEvent.mouseLocation
        var x = anchor.x
        var y = anchor.y - panel.frame.height - 8
        if y < frame.minY + 12 {
            y = anchor.y + 24
        }
        x = max(frame.minX + 12, min(x, frame.maxX - panel.frame.width - 12))
        y = max(frame.minY + 12, min(y, frame.maxY - panel.frame.height - 12))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func refreshContent() {
        panel?.contentView = NSHostingView(rootView: makeSuggestionsView())
    }

    private func makeSuggestionsView() -> SuggestionPopupView {
        SuggestionPopupView(
            intentBadge: currentIntentBadge,
            suggestions: activeSuggestions,
            selectedIndex: selectedIndex,
            onSelect: { [weak self] suggestion in
                let callback = self?.onPick
                self?.dismiss()
                callback?(suggestion)
            },
            onClose: { [weak self] in self?.dismiss() }
        )
    }

    private func installMonitors() {
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                self?.handleKey(event)
            }
        }
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let panel = self?.panel else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self?.dismiss()
                }
            }
        }
    }

    private func handleKey(_ event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape:
            dismiss()
        case kVK_DownArrow:
            if !activeSuggestions.isEmpty {
                selectedIndex = (selectedIndex + 1) % activeSuggestions.count
                refreshContent()
            }
        case kVK_UpArrow:
            if !activeSuggestions.isEmpty {
                selectedIndex = (selectedIndex - 1 + activeSuggestions.count) % activeSuggestions.count
                refreshContent()
            }
        case kVK_Return:
            if activeSuggestions.indices.contains(selectedIndex) {
                let pick = activeSuggestions[selectedIndex]
                let callback = onPick
                dismiss()
                callback?(pick)
            }
        case kVK_ANSI_1:
            selectShortcut(index: 0)
        case kVK_ANSI_2:
            selectShortcut(index: 1)
        case kVK_ANSI_3:
            selectShortcut(index: 2)
        default:
            break
        }
    }

    private func selectShortcut(index: Int) {
        guard activeSuggestions.indices.contains(index) else { return }
        let pick = activeSuggestions[index]
        let callback = onPick
        dismiss()
        callback?(pick)
    }
}

private struct SuggestionPopupView: View {
    let intentBadge: String
    let suggestions: [Suggestion]
    let selectedIndex: Int
    let onSelect: (Suggestion) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(intentBadge, systemImage: "sparkle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("1–3 · Enter · Esc")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }

            if suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nothing matched yet")
                        .font(.subheadline.weight(.medium))
                    Text("Add facts to your Vault or drop PDFs into ~/Downloads.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                    Button {
                        onSelect(suggestion)
                    } label: {
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(index == selectedIndex ? Color.accentColor : Color.secondary.opacity(0.18)))
                                .foregroundStyle(index == selectedIndex ? .white : .primary)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(suggestion.displayTitle)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    if suggestion.requiresTouchID {
                                        Image(systemName: "touchid")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                    if suggestion.insertPayload.isFile {
                                        Image(systemName: "paperclip")
                                            .font(.caption2)
                                            .foregroundStyle(.blue)
                                    }
                                }
                                Text(suggestion.displayValue)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(suggestion.reason)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(index == selectedIndex ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .onDrag {
                        if case .fileURL(let url) = suggestion.insertPayload {
                            return NSItemProvider(object: url as NSURL)
                        }
                        return NSItemProvider(object: suggestion.displayValue as NSString)
                    }
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
    }
}

private struct LeakWarningView: View {
    let findings: [LeakFinding]
    let preview: String
    let onDecision: (LeakWarningDecision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Sensitive data spotted before paste", systemImage: "exclamationmark.shield.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)

            Text(findings.map { "\($0.label) (\($0.maskedPreview))" }.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Text(preview)
                .font(.caption.monospaced())
                .lineLimit(2)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))

            HStack {
                Button("Paste Redacted") { onDecision(.pasteRedacted) }
                    .keyboardShortcut(.defaultAction)
                Button("Paste Anyway") { onDecision(.pasteOriginal) }
                Spacer()
                Button("Cancel") { onDecision(.cancel) }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.orange.opacity(0.45), lineWidth: 1)
        )
    }
}
