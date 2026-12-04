import AppKit
import CoreGraphics

/// Watches the dictation shortcut system-wide through a CGEventTap (needs
/// Accessibility). Supports lone modifiers, key combos and extra mouse buttons.
final class HotkeyMonitor {
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    /// Return true to swallow the key (it was used to cancel/lock a dictation).
    var onEscape: (() -> Bool)?
    var onSpace: (() -> Bool)?
    /// Another key was pressed while a lone-modifier trigger was held,
    /// i.e. the user was typing a normal shortcut such as Fn+F5.
    var onChord: (() -> Void)?

    /// Set while the shortcut recorder is open, so pressing keys doesn't dictate.
    var paused = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var isDown = false

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp, .otherMouseDown, .otherMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
            return monitor.handle(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }

        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // The system disables slow taps; turn ours back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if paused { return pass }

        let shortcut = Prefs.currentShortcut
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        switch (type, shortcut.kind) {
        case (.flagsChanged, .modifier):
            guard keyCode == shortcut.code, let flag = Shortcut.flag(forModifierKey: keyCode) else { break }
            setDown(event.flags.contains(flag))

        case (.keyDown, .combo) where keyCode == shortcut.code:
            let mods = event.flags.intersection(Shortcut.relevantModifiers).rawValue
            if isDown { return nil }  // autorepeat
            if mods == shortcut.modifiers {
                setDown(true)
                return nil
            }

        case (.keyUp, .combo) where keyCode == shortcut.code && isDown:
            setDown(false)
            return nil

        case (.otherMouseDown, .mouse), (.otherMouseUp, .mouse):
            guard event.getIntegerValueField(.mouseEventButtonNumber) == shortcut.code else { break }
            setDown(type == .otherMouseDown)
            return nil

        default:
            break
        }

        if type == .keyDown {
            if keyCode == 53, onEscape?() == true { return nil }
            if keyCode == 49, onSpace?() == true { return nil }
            if isDown, shortcut.kind == .modifier, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                onChord?()
            }
        }
        return pass
    }

    private func setDown(_ down: Bool) {
        guard down != isDown else { return }
        isDown = down
        down ? onDown?() : onUp?()
    }

    var isHeld: Bool { isDown }
}
