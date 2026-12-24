import ApplicationServices
import CoreGraphics
import Foundation

/// Global event tap listening for the user's Smart Paste hotkey (default ⌃⇧V)
/// without swallowing regular typing.
public final class GlobalHotkeyMonitor: @unchecked Sendable {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var config: HotkeyConfig
    private let onTrigger: @Sendable () -> Void

    public init(config: HotkeyConfig, onTrigger: @escaping @Sendable () -> Void) {
        self.config = config
        self.onTrigger = onTrigger
    }

    deinit {
        stop()
    }

    public func updateConfig(_ newConfig: HotkeyConfig) {
        self.config = newConfig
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
                if type == .keyDown && monitor.matches(event) {
                    DispatchQueue.main.async {
                        monitor.onTrigger()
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

    private func matches(_ event: CGEvent) -> Bool {
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == config.keyCode else { return false }
        let relevantMask: UInt64 =
            HotkeyConfig.controlMask | HotkeyConfig.shiftMask
            | HotkeyConfig.optionMask | HotkeyConfig.commandMask
        let eventMods = event.flags.rawValue & relevantMask
        return eventMods == (config.modifiers & relevantMask)
    }
}
