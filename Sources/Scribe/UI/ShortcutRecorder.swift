import AppKit
import SwiftUI

/// Click, then press a lone modifier (release it), a key combination, or an
/// extra mouse button. Escape cancels.
struct ShortcutRecorder: View {
    @AppStorage(Prefs.shortcut) private var raw = Shortcut.fn.rawValue
    @State private var recording = false
    @State private var monitor: Any?
    @State private var pendingModifier: Int64?

    private var shortcut: Shortcut { Shortcut(rawValue: raw) ?? .fn }

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            HStack(spacing: 8) {
                if recording {
                    Image(systemName: "record.circle").foregroundStyle(Theme.danger)
                    Text("Press a key or mouse button…").foregroundStyle(.secondary)
                } else {
                    KeyCap(label: shortcut.displayName)
                    Text("Change").foregroundStyle(Theme.accent)
                }
            }
        }
        .buttonStyle(.plain)
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        pendingModifier = nil
        AppState.shared.shortcutRecorderActive = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .otherMouseDown]) { event in
            handle(event)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        AppState.shared.shortcutRecorderActive = false
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            let code = Int64(event.keyCode)
            guard Shortcut.flag(forModifierKey: code) != nil else { return }
            let anyDown = !event.modifierFlags.intersection([.command, .option, .control, .shift, .function]).isEmpty
            if anyDown {
                pendingModifier = code
            } else if let pending = pendingModifier {
                // Released without pressing another key: a lone-modifier shortcut.
                save(Shortcut(kind: .modifier, code: pending))
            }
        case .keyDown:
            pendingModifier = nil
            if event.keyCode == 53 { stop(); return }
            let flags = CGEventFlags(rawValue: UInt64(event.cgEvent?.flags.rawValue ?? 0))
                .intersection(Shortcut.relevantModifiers)
            let isFunctionKey = (96...122).contains(Int(event.keyCode)) || [64, 79, 80].contains(Int(event.keyCode))
            // A plain letter would make that letter untypeable; require a modifier.
            guard !flags.isEmpty || isFunctionKey else { NSSound.beep(); return }
            save(Shortcut(kind: .combo, code: Int64(event.keyCode), modifiers: flags.rawValue))
        case .otherMouseDown:
            save(Shortcut(kind: .mouse, code: Int64(event.buttonNumber)))
        default:
            break
        }
    }

    private func save(_ shortcut: Shortcut) {
        raw = shortcut.rawValue
        stop()
    }
}

/// Preset keys plus the recorder, used in onboarding and settings.
struct ShortcutPicker: View {
    @AppStorage(Prefs.shortcut) private var raw = Shortcut.fn.rawValue

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Shortcut.presets, id: \.rawValue) { preset in
                Button {
                    raw = preset.rawValue
                } label: {
                    Text(preset.shortName)
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(raw == preset.rawValue ? Theme.accent.opacity(0.16) : Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(raw == preset.rawValue ? Theme.accent : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
            }
            Divider().frame(height: 22)
            ShortcutRecorder()
        }
    }
}
