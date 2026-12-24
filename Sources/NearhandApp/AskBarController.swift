import AppKit
import Foundation
import NearhandCore
import SwiftUI

/// Floating Spotlight-style ⌥Space "Ask Your Mac" bar.
/// Searches all local memory and triggers approved actions without uploading anything to the cloud.
@MainActor
final class AskBarController {
    private var panel: NSPanel?
    private let viewModel = AskBarViewModel()

    func toggle(
        engine: AskEngine,
        onSelectResult: @escaping (AskResult) -> Void
    ) {
        if let panel, panel.isVisible {
            dismiss()
            return
        }
        viewModel.engine = engine
        viewModel.query = ""
        viewModel.refresh()
        viewModel.onSelect = { [weak self] result in
            self?.dismiss()
            onSelectResult(result)
        }
        viewModel.onClose = { [weak self] in
            self?.dismiss()
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 360),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.sharingType = .none
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: AskBarView(vm: viewModel))

        if let screen = NSScreen.main?.visibleFrame {
            let x = screen.midX - 290
            let y = screen.maxY - 440
            panel.setFrameOrigin(NSPoint(x: x, y: max(screen.minY + 40, y)))
        }

        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel = nil
    }
}

@MainActor
final class AskBarViewModel: ObservableObject {
    @Published var query: String = "" {
        didSet { refresh() }
    }
    @Published var results: [AskResult] = []
    @Published var selectedIndex: Int = 0

    var engine: AskEngine?
    var onSelect: ((AskResult) -> Void)?
    var onClose: (() -> Void)?

    func refresh() {
        results = engine?.search(query: query, limit: 8) ?? []
        selectedIndex = 0
    }

    func triggerSelected() {
        guard results.indices.contains(selectedIndex) else { return }
        onSelect?(results[selectedIndex])
    }
}

private struct AskBarView: View {
    @ObservedObject var vm: AskBarViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                TextField("Ask your Mac, search Vault/Downloads, or run a command…", text: $vm.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .onSubmit { vm.triggerSelected() }
                Button("Esc") { vm.onClose?() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if vm.results.isEmpty {
                        Text("No local matches. Try typing a document name, 'remind me …', 'fill form', or 'tile left'.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(14)
                    } else {
                        ForEach(Array(vm.results.enumerated()), id: \.element.id) { idx, result in
                            Button {
                                vm.onSelect?(result)
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(result.title)
                                                .font(.subheadline.weight(.medium))
                                                .lineLimit(1)
                                            if result.requiresTouchID {
                                                Image(systemName: "touchid")
                                                    .font(.caption2)
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Text(result.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(result.badge)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.secondary.opacity(0.16)))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(idx == vm.selectedIndex ? Color.accentColor.opacity(0.14) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(8)
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
    }
}
