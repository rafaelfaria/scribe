import AppKit
import Combine
import SwiftUI

/// Floating recording bubble. It never takes focus, so the app being
/// dictated into keeps its cursor; its buttons still accept clicks.
@MainActor
final class BubblePanel {
    private var panel: NSPanel?
    private var cancellables: Set<AnyCancellable> = []
    private var isPlacing = false

    func install(state: AppState) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 72),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: BubbleView().environmentObject(state).environmentObject(state.live))
        host.frame = panel.contentRect(forFrameRect: panel.frame)
        panel.contentView = host
        self.panel = panel

        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel)
            .sink { [weak self] _ in self?.userMoved() }
            .store(in: &cancellables)

        state.$phase.combineLatest(state.$toast)
            .receive(on: RunLoop.main)
            .sink { [weak self] phase, toast in
                self?.setVisible(phase != .idle || toast != nil, appearing: phase != .idle)
            }
            .store(in: &cancellables)
    }

    private func setVisible(_ visible: Bool, appearing: Bool) {
        guard let panel else { return }
        guard visible else { panel.orderOut(nil); return }
        if !panel.isVisible || Prefs.currentBubblePosition == .mouse { place(panel) }
        panel.orderFrontRegardless()
    }

    private func place(_ panel: NSPanel) {
        isPlacing = true
        defer { isPlacing = false }
        let size = panel.frame.size
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        var origin: NSPoint
        switch Prefs.currentBubblePosition {
        case .bottom:
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 18)
        case .top:
            // Just under the menu bar, centred on the notch.
            origin = NSPoint(x: screen.frame.midX - size.width / 2, y: visible.maxY - size.height - 4)
        case .mouse:
            origin = NSPoint(x: mouse.x - size.width / 2, y: mouse.y - size.height - 24)
        case .custom:
            if let saved = UserDefaults.standard.string(forKey: Prefs.bubbleOrigin).map(NSPointFromString),
               NSScreen.screens.contains(where: { $0.frame.contains(saved) }) {
                origin = saved
            } else {
                origin = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 18)
            }
        }
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        panel.setFrameOrigin(origin)
    }

    /// Dragging the bubble switches it to "where I drag it" and remembers the spot.
    private func userMoved() {
        guard !isPlacing, let panel, panel.isVisible else { return }
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: Prefs.bubbleOrigin)
        UserDefaults.standard.set(BubblePosition.custom.rawValue, forKey: Prefs.bubblePosition)
    }
}

private struct BubbleView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveTranscriber
    @AppStorage(Prefs.bubbleButtons) private var showButtons = true

    var body: some View {
        content
            .padding(.horizontal, 14)
            .frame(height: 46)
            .glassEffect(.regular.tint(Color.black.opacity(0.35)), in: .capsule)
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            .animation(.snappy(duration: 0.25), value: state.phase)
            .animation(.easeOut(duration: 0.15), value: live.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        switch state.phase {
        case .recording(let locked):
            HStack(spacing: 12) {
                PulsingDot()
                LevelBars(levels: Array(state.levels.suffix(live.text.isEmpty ? 18 : 8)), color: .white,
                          maxHeight: 24, barWidth: 3)
                if !live.text.isEmpty {
                    // Newest words stay visible; older ones scroll off the left.
                    Text(live.text)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: 330, alignment: .trailing)
                        .transition(.opacity)
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(elapsed(context.date)).font(.system(.callout, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8))
                }
                if locked {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.white.opacity(0.7))
                        .help("Hands-free: press the shortcut again to finish")
                }
                if showButtons {
                    HStack(spacing: 4) {
                        BubbleButton(symbol: "xmark", help: "Cancel (Esc)") { state.cancelFromBubble() }
                        BubbleButton(symbol: "stop.fill", help: "Stop and insert", prominent: true) { state.stopFromBubble() }
                    }
                }
            }
        case .transcribing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(.white)
                Text("Transcribing").font(.callout.weight(.medium)).foregroundStyle(.white)
            }
        case .idle:
            if let toast = state.toast {
                HStack(spacing: 8) {
                    Image(systemName: icon(toast.kind)).foregroundStyle(color(toast.kind))
                    Text(toast.text).font(.callout.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                }
            }
        }
    }

    private func elapsed(_ now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(state.recordingStarted)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func icon(_ kind: AppState.Toast.Kind) -> String {
        switch kind {
        case .info: "info.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        case .success: "checkmark.circle.fill"
        }
    }

    private func color(_ kind: AppState.Toast.Kind) -> Color {
        switch kind {
        case .info: .white.opacity(0.8)
        case .error: .orange
        case .success: .green
        }
    }
}

private struct BubbleButton: View {
    let symbol: String
    let help: String
    var prominent = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(prominent ? .black : .white)
                .frame(width: 26, height: 26)
                .background(prominent ? Color.white.opacity(hovering ? 1 : 0.88) : Color.white.opacity(hovering ? 0.25 : 0.12),
                            in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
    }
}

private struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle().fill(Color.red).frame(width: 9, height: 9)
            .opacity(on ? 1 : 0.35)
            .animation(.easeInOut(duration: 0.7).repeatForever(), value: on)
            .onAppear { on = true }
    }
}
