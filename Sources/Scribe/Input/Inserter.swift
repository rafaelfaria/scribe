import AppKit
import ApplicationServices

/// Puts text into whichever app has focus, by pasting or by typing it.
enum Inserter {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func promptForAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    static func openMicrophoneSettings() {
        NSWorkspace.shared.open(URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    /// Returns false when nothing could be sent (the text is left on the clipboard).
    @MainActor
    @discardableResult
    static func insert(_ text: String, mode: InsertMode) -> Bool {
        switch mode {
        case .paste: return paste(text)
        case .type: return type(text)
        }
    }

    /// Clipboard + ⌘V, then restores what was on the clipboard before.
    @MainActor
    @discardableResult
    static func paste(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        let saved = snapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        if NSWorkspace.shared.frontmostApplication == NSRunningApplication.current {
            // Dictating into Scribe's own window: a synthetic ⌘V to ourselves
            // is unreliable, so hand the paste straight to the focused field.
            NSApp.sendAction(Selector(("paste:")), to: nil, from: nil)
        } else {
            guard isTrusted else { return false }
            postKey(9, flags: .maskCommand)
        }

        // Give the target app time to read the clipboard before restoring it.
        let changeCount = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard pasteboard.changeCount == changeCount else { return }
            restore(saved, to: pasteboard)
        }
        return true
    }

    /// Synthesises keystrokes. Slower than pasting but works in terminals,
    /// games and fields that block paste.
    @MainActor
    static func type(_ text: String) -> Bool {
        if NSWorkspace.shared.frontmostApplication == NSRunningApplication.current { return paste(text) }
        guard isTrusted, let source = CGEventSource(stateID: .combinedSessionState) else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            return false
        }
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 { postKey(36, flags: .maskShift, source: source) }  // Shift+Return: new line, not send
            let units = Array(line.utf16)
            var start = 0
            while start < units.count {
                let chunk = Array(units[start..<min(start + 16, units.count)])
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                    event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    event.post(tap: .cghidEventTap)
                }
                start += 16
                usleep(4_000)
            }
        }
        return true
    }

    static func pressReturn() { postKey(36, flags: []) }

    private static func postKey(_ key: CGKeyCode, flags: CGEventFlags, source: CGEventSource? = nil) {
        let source = source ?? CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { entry[type] = data }
            }
            return entry
        }
    }

    private static func restore(_ saved: [[NSPasteboard.PasteboardType: Data]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let items = saved.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}
