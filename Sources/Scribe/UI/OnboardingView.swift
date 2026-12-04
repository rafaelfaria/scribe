import AppKit
import SwiftUI

/// First-run setup: welcome → permissions → shortcut → speech model → try it.
struct OnboardingView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var whisper: WhisperEngine
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Prefs.onboardingDone) private var done = false
    @AppStorage(Prefs.shortcut) private var shortcutRaw = Shortcut.fn.rawValue

    enum Step: Int, CaseIterable { case welcome, permissions, shortcut, model, tryIt }
    @State private var step: Step = .welcome

    private var shortcut: Shortcut { Shortcut(rawValue: shortcutRaw) ?? .fn }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    if step != .welcome {
                        Button { go(-1) } label: { Label("Back", systemImage: "chevron.left") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    Spacer()
                    StepDots(current: step.rawValue, total: Step.allCases.count)
                }
                .frame(height: 24)
                .padding(.bottom, 34)

                Group {
                    switch step {
                    case .welcome: WelcomeStep()
                    case .permissions: PermissionsStep()
                    case .shortcut: ShortcutStep()
                    case .model: ModelStep()
                    case .tryIt: TryItStep()
                    }
                }
                .transition(.asymmetric(insertion: .offset(x: 24).combined(with: .opacity), removal: .identity))
                .id(step)

                Spacer(minLength: 20)
                footer
            }
            .padding(40)
            .frame(width: 480)
            .frame(maxHeight: .infinity)

            OnboardingArt(step: step, shortcut: shortcut)
        }
        .frame(width: 960, height: 620)
        .background(Theme.canvas)
    }

    private var footer: some View {
        HStack {
            if step == .permissions && !(state.microphoneGranted && state.accessibilityGranted) {
                Button("Skip for now") { go(1) }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            if step == .tryIt {
                Button("Skip") { finish() }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Spacer()
            Button(primaryTitle) { step == .tryIt ? finish() : go(1) }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(step == .permissions && !state.microphoneGranted)
        }
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: "Get started"
        case .tryIt: "Finish"
        default: "Continue"
        }
    }

    private func go(_ delta: Int) {
        guard let next = Step(rawValue: step.rawValue + delta) else { return }
        withAnimation(.snappy) { step = next }
    }

    private func finish() {
        done = true
        openWindow(id: "main")
        dismissWindow(id: "onboarding")
    }
}

// MARK: - Steps

private struct StepTitle: View {
    let title: String
    let emphasis: String
    let body_: String

    init(_ title: String, _ emphasis: String, _ body: String) {
        self.title = title
        self.emphasis = emphasis
        body_ = body
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            (Text(title).font(Theme.display(40)) + Text(emphasis).font(Theme.display(40).italic()).foregroundColor(Theme.accent))
                .fixedSize(horizontal: false, vertical: true)
            Text(body_).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 26)
    }
}

private struct WelcomeStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle("Speak, and it\n", "writes.",
                      "Scribe turns your voice into clean text in any app on your Mac.")
            VStack(alignment: .leading, spacing: 14) {
                point("bolt.fill", "Faster than typing", "Most people speak around three times faster than they type.")
                point("lock.fill", "Private by default", "Speech is transcribed on this Mac. No account, no cloud.")
                point("sparkles", "Clean, not literal", "Fillers removed, your words and names spelled right.")
            }
        }
    }

    private func point(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).foregroundStyle(.secondary)
            }
        }
    }
}

private struct PermissionsStep: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle("Two quick\n", "permissions.", "Scribe only listens while you hold the shortcut.")
            VStack(spacing: 12) {
                PermissionRow(
                    symbol: "mic.fill", title: "Microphone", detail: "To hear what you say.",
                    granted: state.microphoneGranted, action: state.requestMicrophone)
                PermissionRow(
                    symbol: "accessibility", title: "Accessibility",
                    detail: "To notice your shortcut and put text where your cursor is.",
                    granted: state.accessibilityGranted, action: state.requestAccessibility)
            }
            if !state.accessibilityGranted {
                Text("In System Settings, turn on Scribe under Privacy & Security → Accessibility. This page updates by itself.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 14)
            }
        }
    }
}

private struct PermissionRow: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        Card(padding: 14) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(Theme.accent).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.semibold)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if granted {
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success).fontWeight(.medium)
                } else {
                    Button("Allow", action: action).buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .animation(.snappy, value: granted)
    }
}

private struct ShortcutStep: View {
    @AppStorage(Prefs.recordMode) private var recordMode = RecordMode.holdOrTap.rawValue
    @AppStorage(Prefs.shortcut) private var shortcutRaw = Shortcut.fn.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle("Pick your\n", "shortcut.", "Hold it to talk, let go to insert. Tap it to keep going hands-free.")
            VStack(alignment: .leading, spacing: 18) {
                ShortcutPicker()
                Picker("", selection: $recordMode) {
                    ForEach(RecordMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.radioGroup).labelsHidden()
                if Shortcut(rawValue: shortcutRaw)?.code == 63 {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("If Fn opens the emoji picker, set System Settings → Keyboard → “Press 🌐 key to” → “Do Nothing”.")
                                .font(.callout).foregroundStyle(.secondary)
                            Button("Open Keyboard Settings") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
            }
        }
    }
}

private struct ModelStep: View {
    @EnvironmentObject var state: AppState
    @AppStorage(Prefs.engine) private var engine = EngineKind.whisper.rawValue
    @AppStorage(Prefs.whisperModel) private var model = WhisperModel.turbo.id

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle("Choose how it\n", "listens.", "You can switch any time in Settings.")
            VStack(spacing: 10) {
                option(title: "Parakeet Ultra", detail: "Fastest and very accurate. English + 24 European languages. ~600 MB.",
                       badge: "Recommended", selected: engine == "parakeet") {
                    engine = EngineKind.parakeet.rawValue
                    UserDefaults.standard.set("ultra", forKey: Prefs.parakeetModel)
                    state.prepareEngine()
                }
                option(title: "Whisper Large v3 Turbo", detail: "Strong with accents and ~100 languages. 632 MB, slower to load.",
                       badge: nil, selected: engine == "whisper" && model == WhisperModel.turbo.id) {
                    choose(.whisper, WhisperModel.turbo)
                }
                option(title: "Apple Speech", detail: "Built into macOS. Nothing to download.",
                       badge: nil, selected: engine == "apple") {
                    engine = EngineKind.apple.rawValue
                }
            }
            DownloadStatus().padding(.top, 14)
        }
        .onAppear { state.prepareEngine() }
    }

    private func choose(_ kind: EngineKind, _ whisperModel: WhisperModel) {
        engine = kind.rawValue
        model = whisperModel.id
        state.prepareEngine()
    }

    private func option(title: String, detail: String, badge: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.title3).foregroundStyle(selected ? Theme.accent : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(title).fontWeight(.semibold)
                        if let badge { Badge(text: badge, color: Theme.accent) }
                    }
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
            .background(selected ? Theme.accent.opacity(0.08) : Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Theme.accent : Theme.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct DownloadStatus: View {
    @EnvironmentObject var whisper: WhisperEngine
    @EnvironmentObject var parakeet: ParakeetEngine
    @AppStorage(Prefs.engine) private var engine = EngineKind.whisper.rawValue

    var body: some View {
        switch EngineKind(rawValue: engine) ?? .whisper {
        case .whisper: view(for: whisperStatus)
        case .parakeet: view(for: parakeet.selected.status)
        default: EmptyView()
        }
    }

    private var whisperStatus: ModelStatus {
        switch whisper.status {
        case .idle: .idle
        case .downloading(let f): .downloading(f)
        case .loading: .loading
        case .ready: .ready
        case .failed(let r): .failed(r)
        }
    }

    @ViewBuilder private func view(for status: ModelStatus) -> some View {
        switch status {
        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: fraction)
                Text("Downloading \(Int(fraction * 100))% — you can continue; Apple Speech fills in until it's ready.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .loading:
            Label("Optimising the model for this Mac. The first time can take a few minutes.", systemImage: "hourglass")
                .font(.callout).foregroundStyle(.secondary)
        case .ready:
            Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
        case .idle:
            EmptyView()
        }
    }
}

private struct TryItStep: View {
    @EnvironmentObject var state: AppState
    @AppStorage(Prefs.shortcut) private var shortcutRaw = Shortcut.fn.rawValue
    @State private var text = ""
    @State private var succeeded = false
    @State private var startID: UUID?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepTitle(succeeded ? "That's " : "Give it a\n", succeeded ? "it." : "try.",
                      succeeded ? "Scribe works in every app. Your dictations show up on the Home page."
                                : "Click in the box, hold \(Shortcut(rawValue: shortcutRaw)?.shortName ?? "Fn") and say something, then let go.")
            TextEditor(text: $text)
                .font(.title3)
                .focused($focused)
                .scrollContentBackground(.hidden)
                .padding(12)
                .frame(height: 150)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(succeeded ? Theme.success : Theme.accent.opacity(0.5),
                                                                          lineWidth: 1.5))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Try: “Hi team, I'll send the notes after lunch.”")
                            .font(.title3).foregroundStyle(.tertiary).padding(18).allowsHitTesting(false)
                    }
                }
            if case .recording = state.phase {
                Label("Listening…", systemImage: "waveform").foregroundStyle(Theme.accent).padding(.top, 10)
            } else if state.phase == .transcribing {
                Label("Transcribing…", systemImage: "ellipsis").foregroundStyle(.secondary).padding(.top, 10)
            }
        }
        .onAppear {
            startID = state.lastInsertedID
            focused = true
        }
        .onChange(of: state.lastInsertedID) { _, id in
            guard id != startID else { return }
            withAnimation(.spring) { succeeded = true }
            // If the box didn't have focus the paste went nowhere; show the text anyway.
            let dictated = state.store.history.first { $0.id == id }?.text ?? ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if !text.contains(dictated) { text += (text.isEmpty ? "" : " ") + dictated }
            }
        }
    }
}

// MARK: - Decoration

private struct StepDots: View {
    let current: Int
    let total: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<total, id: \.self) { i in
                Capsule().fill(i == current ? Theme.accent : Color.primary.opacity(0.15))
                    .frame(width: i == current ? 18 : 6, height: 6)
            }
        }
        .animation(.snappy, value: current)
    }
}

/// Right-hand panel: an animated waveform field with a visual for the step.
private struct OnboardingArt: View {
    let step: OnboardingView.Step
    let shortcut: Shortcut

    var body: some View {
        ZStack {
            Theme.accentGradient
            WaveField().opacity(0.55)
            visual.transition(.scale.combined(with: .opacity)).id(step)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(14)
        .animation(.snappy, value: step)
    }

    @ViewBuilder private var visual: some View {
        switch step {
        case .welcome:
            Image(systemName: "waveform").font(.system(size: 110, weight: .medium)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.2), radius: 20)
        case .permissions:
            HStack(spacing: 24) {
                glassIcon("mic.fill")
                glassIcon("accessibility")
            }
        case .shortcut, .tryIt:
            VStack(spacing: 18) {
                KeyCap(label: shortcut.shortName, large: true).environment(\.colorScheme, .light)
                Text(step == .shortcut ? "Hold to talk" : "Hold, speak, release")
                    .font(.title3.weight(.medium)).foregroundStyle(.white.opacity(0.9))
            }
        case .model:
            glassIcon("cpu")
        }
    }

    private func glassIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 48, weight: .medium)).foregroundStyle(.white)
            .frame(width: 120, height: 120)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    }
}
