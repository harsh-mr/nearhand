import AppKit
import Carbon.HIToolbox
import Foundation
import NearhandCore
import SwiftUI

/// Floating Spotlight-style ⌥Space Quick Bar.
/// Searches local files & saved info, triggers actions, or sends any free-form request to Nearhand.
@MainActor
final class AskBarController {
    private var panel: NSPanel?
    private var localKeyMonitor: Any?
    private var globalClickMonitor: Any?
    private let viewModel = AskBarViewModel()

    func toggle(
        engine: AskEngine,
        onSelectResult: @escaping (AskResult) -> Void,
        onRunAgentGoal: ((String) -> Void)? = nil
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
        viewModel.onRunGoal = { [weak self] goal in
            self?.dismiss()
            onRunAgentGoal?(goal)
        }
        viewModel.onClose = { [weak self] in
            self?.dismiss()
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 390),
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
            let x = screen.midX - 300
            let y = screen.maxY - 460
            panel.setFrameOrigin(NSPoint(x: x, y: max(screen.minY + 40, y)))
        }

        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installMonitors()
    }

    func dismiss() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
    }

    private func installMonitors() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isVisible == true else { return event }
            switch Int(event.keyCode) {
            case kVK_DownArrow:
                self.viewModel.moveSelection(by: 1)
                return nil
            case kVK_UpArrow:
                self.viewModel.moveSelection(by: -1)
                return nil
            case kVK_Escape:
                self.dismiss()
                return nil
            default:
                return event
            }
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let panel = self?.panel else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self?.dismiss()
                }
            }
        }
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
    var onRunGoal: ((String) -> Void)?
    var onClose: (() -> Void)?

    private var totalRows: Int {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return results.count + (trimmed.isEmpty ? 0 : 1)
    }

    func refresh() {
        results = engine?.search(query: query, limit: 7) ?? []
        selectedIndex = 0
    }

    func moveSelection(by delta: Int) {
        let count = totalRows
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    func triggerSelected() {
        if results.indices.contains(selectedIndex) {
            onSelect?(results[selectedIndex])
            return
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            onRunGoal?(trimmed)
        }
    }
}

private struct AskBarView: View {
    @ObservedObject var vm: AskBarViewModel

    private var trimmedQuery: String {
        vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                TextField("Search your files & info, or tell Nearhand what to do…", text: $vm.query)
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
                    if vm.results.isEmpty && trimmedQuery.isEmpty {
                        Text("Try searching a receipt, flight PNR, or typing 'fill form', 'tile left', or 'remind me…'.")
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

                        if !trimmedQuery.isEmpty {
                            let agentRowIndex = vm.results.count
                            Button {
                                vm.onRunGoal?(trimmedQuery)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "sparkles")
                                        .foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Ask Nearhand: \"\(trimmedQuery)\"")
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text("Run as a smart step-by-step task and show the result on Home")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text("Enter")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(agentRowIndex == vm.selectedIndex ? Color.accentColor.opacity(0.14) : Color.clear)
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
