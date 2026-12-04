import AppKit
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case home = "Home", dictionary = "Dictionary", style = "Style", settings = "Settings"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .home: "house"
        case .dictionary: "character.book.closed"
        case .style: "paintbrush.pointed"
        case .settings: "gearshape"
        }
    }

    var selectedSymbol: String {
        switch self {
        case .home: "house.fill"
        case .dictionary: "character.book.closed.fill"
        case .style: "paintbrush.pointed.fill"
        case .settings: "gearshape.fill"
        }
    }
}

/// Which page the main window shows; the menu bar can switch it.
@MainActor
final class Navigation: ObservableObject {
    static let shared = Navigation()
    @Published var section: Page? = .home
}

/// Custom shell: translucent sidebar on the left, page on an ambient canvas.
/// The title bar is hidden; the traffic lights sit over the sidebar.
struct MainWindow: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var navigation: Navigation
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage(Prefs.onboardingDone) private var onboardingDone = false

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: 228)
                .background(VisualEffect(material: .sidebar).ignoresSafeArea())
            Rectangle().fill(Theme.hairline).frame(width: 1).ignoresSafeArea()
            ZStack {
                AmbientBackground()
                Group {
                    switch navigation.section ?? .home {
                    case .home: HomeView()
                    case .dictionary: DictionaryView()
                    case .style: StyleView()
                    case .settings: SettingsView()
                    }
                }
                .transition(.opacity)
                .id(navigation.section)
            }
            .animation(.easeOut(duration: 0.18), value: navigation.section)
        }
        .ignoresSafeArea(.container, edges: .top)
        .onAppear {
            state.refreshPermissions()
            if !onboardingDone {
                openWindow(id: "onboarding")
                // Closing in the same pass as appearing is ignored; defer it.
                DispatchQueue.main.async { dismissWindow(id: "main") }
            }
        }
    }
}

private struct Sidebar: View {
    @EnvironmentObject var navigation: Navigation

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                Text("Scribe").font(Theme.display(21))
            }
            .padding(.horizontal, 18)
            .padding(.top, 52)   // clears the traffic lights
            .padding(.bottom, 22)

            VStack(spacing: 2) {
                ForEach(Page.allCases) { page in
                    NavItem(page: page, selected: (navigation.section ?? .home) == page) {
                        navigation.section = page
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            DictateCard().padding(12)
        }
    }
}

private struct NavItem: View {
    let page: Page
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? page.selectedSymbol : page.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? Theme.accent : .secondary)
                    .frame(width: 20)
                Text(page.rawValue)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? .primary : .secondary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Theme.accent.opacity(0.15) : hovering ? Theme.fill : .clear)
            }
            .contentShape(Rectangle())
            .animation(Theme.hover, value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Status, shortcut hint and a record button at the foot of the sidebar.
private struct DictateCard: View {
    @EnvironmentObject var state: AppState
    @AppStorage(Prefs.shortcut) private var shortcutRaw = Shortcut.fn.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                    .shadow(color: statusColor.opacity(0.7), radius: 3)
                Text(statusText).font(.caption.weight(.semibold))
                Spacer()
            }
            HStack(spacing: 5) {
                Text("Hold").font(.caption).foregroundStyle(.secondary)
                KeyCap(label: Shortcut(rawValue: shortcutRaw)?.shortName ?? "Fn")
                Text("anywhere").font(.caption).foregroundStyle(.secondary)
            }
            Button { state.toggleRecording() } label: {
                Label(isRecording ? "Stop" : "Dictate", systemImage: isRecording ? "stop.fill" : "mic.fill")
                    .font(.callout.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle(wide: true))
            .disabled(state.phase == .transcribing)
        }
        .padding(12)
        .background(Theme.card.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline))
    }

    private var isRecording: Bool {
        if case .recording = state.phase { return true }
        return false
    }

    private var statusText: String {
        switch state.phase {
        case .idle: state.accessibilityGranted && state.microphoneGranted ? "Ready" : "Needs permissions"
        case .recording: "Listening"
        case .transcribing: "Transcribing"
        }
    }

    private var statusColor: Color {
        switch state.phase {
        case .idle: state.accessibilityGranted && state.microphoneGranted ? Theme.success : Theme.warning
        case .recording: .red
        case .transcribing: Theme.accent
        }
    }
}
