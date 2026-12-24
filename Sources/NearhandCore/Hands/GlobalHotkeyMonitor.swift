import ApplicationServices
import CoreGraphics
import Foundation

public struct HotkeyBinding: Sendable {
    public var id: String
    public var config: HotkeyConfig
    public var onTrigger: @Sendable () -> Void

    public init(id: String, config: HotkeyConfig, onTrigger: @escaping @Sendable () -> Void) {
        self.id = id
        self.config = config
        self.onTrigger = onTrigger
    }
}

/// Single global CGEventTap supporting multiple shortcuts (Smart Paste, Ask Bar, Voice Dictation)
/// without swallowing regular typing.
public final class GlobalHotkeyMonitor: @unchecked Sendable {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let lock = NSLock()
    private var bindings: [HotkeyBinding]

    public var isRunning: Bool {
        eventTap != nil
    }

    public init(config: HotkeyConfig, onTrigger: @escaping @Sendable () -> Void) {
        self.bindings = [HotkeyBinding(id: "primary", config: config, onTrigger: onTrigger)]
    }

    public init(bindings: [HotkeyBinding]) {
        self.bindings = bindings
    }

    deinit {
        stop()
    }

    public func updateConfig(_ newConfig: HotkeyConfig, id: String = "primary") {
        lock.lock()
        defer { lock.unlock() }
        if let idx = bindings.firstIndex(where: { $0.id == id }) {
            bindings[idx].config = newConfig
        }
    }

    public func setBindings(_ newBindings: [HotkeyBinding]) {
        lock.lock()
        bindings = newBindings
        lock.unlock()
    }

    @discardableResult
    public func start() -> Bool {
        stop()
        let mask = (1 << CGEventType.keyDown.rawValue)
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = monitor.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                if type == .keyDown, let handler = monitor.matchingHandler(for: event) {
                    DispatchQueue.main.async {
                        handler()
                    }
                    return nil
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: selfPointer
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.eventTap = tap
        self.runLoopSource = source
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    public func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
    }

    private func matchingHandler(for event: CGEvent) -> (@Sendable () -> Void)? {
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let relevantMask: UInt64 =
            HotkeyConfig.controlMask | HotkeyConfig.shiftMask
            | HotkeyConfig.optionMask | HotkeyConfig.commandMask
        let eventMods = event.flags.rawValue & relevantMask

        lock.lock()
        let snapshot = bindings
        lock.unlock()

        for binding in snapshot {
            if binding.config.keyCode == keyCode && (binding.config.modifiers & relevantMask) == eventMods {
                return binding.onTrigger
            }
        }
        return nil
    }
}
