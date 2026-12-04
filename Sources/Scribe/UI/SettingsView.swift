import AppKit
import CoreAudio
import ServiceManagement
import SwiftUI

/// Settings split into tabs; each tab is a column of grouped card rows.
struct SettingsView: View {
    enum Tab: String, CaseIterable {
        case dictation = "Dictation", microphone = "Microphone", transcription = "Transcription"
        case text = "Text & AI", general = "General"
    }

    @State private var tab: Tab = .dictation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: "Settings", subtitle: "Tune how Scribe listens, writes and behaves.")
                PillTabs(options: Tab.allCases, selection: $tab, label: \.rawValue)
                Group {
                    switch tab {
                    case .dictation: DictationTab()
                    case .microphone: MicrophoneTab()
                    case .transcription: TranscriptionTab()
                    case .text: TextTab()
                    case .general: GeneralTab()
                    }
                }
                .transition(.opacity)
                .id(tab)
            }
            .padding(.horizontal, 32)
            .padding(.top, 40)
            .padding(.bottom, 32)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
            .animation(.easeOut(duration: 0.15), value: tab)
        }
    }
}

// MARK: - Dictation

private struct DictationTab: View {
    @AppStorage(Prefs.recordMode) private var recordMode = RecordMode.holdOrTap.rawValue
    @AppStorage(Prefs.spaceLocks) private var spaceLocks = true
    @AppStorage(Prefs.shortcut) private var shortcutRaw = Shortcut.fn.rawValue
    @AppStorage(Prefs.bubblePosition) private var bubblePosition = BubblePosition.bottom.rawValue
    @AppStorage(Prefs.bubbleButtons) private var bubbleButtons = true

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SettingsGroup(title: "Shortcut") {
                SettingsBlock {
                    HStack(spacing: 14) {
                        IconTile(symbol: "keyboard")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Dictation key").fontWeight(.medium)
                            Text("A single key, a combination or an extra mouse button.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ShortcutPicker().padding(.leading, 42)
                }
                SettingsRow(symbol: "hand.tap", title: "How it works") {
                    Picker("", selection: $recordMode) {
                        ForEach(RecordMode.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .labelsHidden().fixedSize()
                }
                SettingsRow(symbol: "lock", title: "Space locks hands-free",
                            subtitle: "While holding the shortcut, press Space to keep recording after you let go.") {
                    Toggle("", isOn: $spaceLocks).labelsHidden().toggleStyle(.switch)
                }
                SettingsRow(symbol: "escape", color: .secondary, title: "Cancel", subtitle: "Press Esc while recording.") {
                    EmptyView()
                }
            }

            if Shortcut(rawValue: shortcutRaw)?.code == 63 {
                Card(padding: 14) {
                    HStack(spacing: 12) {
                        IconTile(symbol: "globe", color: Theme.warning)
                        Text("Set System Settings → Keyboard → “Press 🌐 key to” → “Do Nothing” so Fn doesn't open the emoji picker.")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Open") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }

            StopPhraseSettings()

            SettingsGroup(title: "Recording bubble", footer: "Drag the bubble while it's showing to put it anywhere.") {
                SettingsRow(symbol: "capsule", title: "Position") {
                    Picker("", selection: $bubblePosition) {
                        ForEach(BubblePosition.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .labelsHidden().fixedSize()
                }
                SettingsRow(symbol: "stop.circle", title: "Stop and Cancel buttons") {
                    Toggle("", isOn: $bubbleButtons).labelsHidden().toggleStyle(.switch)
                }
            }
        }
    }
}

// MARK: - Microphone

private struct MicrophoneTab: View {
    @AppStorage(Prefs.inputDevice) private var deviceUID = ""
    @AppStorage(Prefs.boostQuiet) private var boostQuiet = true
    @AppStorage(Prefs.duckVolume) private var duckVolume = false
    @StateObject private var meter = MicMeter()
    @State private var devices = AudioDevices.inputs

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SettingsGroup(title: "Input") {
                SettingsRow(symbol: "mic", title: "Microphone") {
                    Picker("", selection: $deviceUID) {
                        Text("System default").tag("")
                        ForEach(devices) { Text($0.name).tag($0.uid) }
                    }
                    .labelsHidden().frame(maxWidth: 260)
                }
                SettingsRow(symbol: "waveform", title: "Level",
                            subtitle: meter.isQuiet ? "Quiet — speak closer or raise the volume." : "Speak to test.") {
                    LevelBars(levels: meter.levels, color: meter.isQuiet ? Theme.warning : Theme.accent,
                              maxHeight: 22, barWidth: 4)
                }
                if let volume = Binding($meter.volume) {
                    SettingsRow(symbol: "speaker.wave.2", title: "Input volume") {
                        Slider(value: volume, in: 0...1) { _ in meter.applyVolume() }.frame(width: 220)
                    }
                }
                SettingsRow(symbol: "dial.high", title: "Boost quiet recordings",
                            subtitle: "Lifts very quiet audio before transcribing.") {
                    Toggle("", isOn: $boostQuiet).labelsHidden().toggleStyle(.switch)
                }
            }
            SettingsGroup(title: "While dictating") {
                SettingsRow(symbol: "speaker.slash", color: .orange, title: "Lower other audio",
                            subtitle: "Turns the system volume down until you finish.") {
                    Toggle("", isOn: $duckVolume).labelsHidden().toggleStyle(.switch)
                }
            }
        }
        .onChange(of: deviceUID) { _, _ in meter.restart(deviceUID) }
        .onAppear {
            devices = AudioDevices.inputs
            meter.restart(deviceUID)
        }
        .onDisappear { meter.stop() }
    }
}

@MainActor
final class MicMeter: ObservableObject {
    @Published var levels: [Float] = Array(repeating: 0, count: 28)
    @Published var volume: Float?
    @Published var isQuiet = false
    private let recorder = Recorder()
    private var peak: Float = 0
    private var samplesSeen = 0
    private var deviceID: AudioDeviceID?

    func restart(_ uid: String) {
        stop()
        deviceID = uid.isEmpty ? AudioDevices.defaultInput : AudioDevices.device(uid: uid)?.id
        volume = deviceID.flatMap(AudioDevices.inputVolume)
        guard AppState.shared.microphoneGranted else { return }
        recorder.onLevel = { [weak self] level in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.push(level) }
            }
        }
        try? recorder.start(deviceUID: uid.isEmpty ? nil : uid, keepSamples: false)
    }

    func stop() {
        if recorder.isRunning { _ = recorder.stop() }
    }

    func applyVolume() {
        guard let deviceID, let volume else { return }
        AudioDevices.setInputVolume(deviceID, volume)
    }

    private func push(_ level: Float) {
        levels.removeFirst()
        levels.append(min(1, sqrt(level) * 3.2))
        peak = max(peak * 0.995, level)
        samplesSeen += 1
        // Judge loudness only after a few seconds of signal.
        if samplesSeen > 150 { isQuiet = peak < 0.004 }
    }
}

// MARK: - Transcription

private struct TranscriptionTab: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var senseVoice: SenseVoiceEngine
    @EnvironmentObject var parakeet: ParakeetEngine
    @AppStorage(Prefs.engine) private var engine = EngineKind.whisper.rawValue
    @AppStorage(Prefs.language) private var language = "auto"

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow("Engine").padding(.leading, 4)
                EnginePicker(selection: $engine).onChange(of: engine) { _, _ in state.prepareEngine() }
            }
            if engine == EngineKind.whisper.rawValue {
                SettingsGroup(title: "Whisper models", footer: "Models run on this Mac. Only the selected one is kept in memory.") {
                    WhisperModels()
                }
            }
            if engine == EngineKind.parakeet.rawValue {
                SettingsGroup(title: "Parakeet models", footer: "Runs on the Neural Engine. Only the selected one is kept in memory.") {
                    ParakeetModels()
                }
                SettingsGroup(title: "Your vocabulary",
                              footer: "Uses the Words and Corrections in your Dictionary. Downloads automatically the first time you dictate with Dictionary words.") {
                    ModelRow(model: parakeet.vocabularyHelper, selected: true) { parakeet.vocabularyHelper.prepare() }
                }
            }
            if engine == EngineKind.senseVoice.rawValue {
                SettingsGroup(title: "SenseVoice model") {
                    ModelRow(model: senseVoice.model, selected: true) { senseVoice.prepare() }
                }
            }
            LiveTextSettings()
            if engine == EngineKind.remote.rawValue { RemoteSettings() }
            SettingsGroup(title: "Language") {
                SettingsRow(symbol: "globe", title: "Spoken language",
                            subtitle: "Automatic detection works with Whisper and remote servers.") {
                    Picker("", selection: $language) {
                        Text("Detect automatically").tag("auto")
                        Divider()
                        ForEach(Languages.all, id: \.code) { Text($0.name).tag($0.code) }
                        if !Languages.all.contains(where: { $0.code == language }) && language != "auto" {
                            Text(Locale.current.localizedString(forIdentifier: language) ?? language).tag(language)
                        }
                    }
                    .labelsHidden().fixedSize()
                }
            }
        }
    }
}

struct EnginePicker: View {
    @Binding var selection: String

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            ForEach(EngineKind.allCases) { kind in
                let selected = selection == kind.rawValue
                Button { withAnimation(Theme.spring) { selection = kind.rawValue } } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            IconTile(symbol: kind.symbol, size: 32)
                            Spacer()
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.title3).foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.5))
                        }
                        Text(kind.label).font(.headline)
                        Text(kind.detail).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
                    .overlay(alignment: .topTrailing) {
                        if kind == .parakeet {
                            Badge(text: "Fastest", color: Theme.accent).padding(.top, 52).padding(.trailing, 12)
                        }
                    }
                    .background(selected ? Theme.accent.opacity(0.10) : Theme.card,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(selected ? Theme.accent : Theme.hairline, lineWidth: selected ? 1.5 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

struct WhisperModels: View {
    @EnvironmentObject var whisper: WhisperEngine
    @AppStorage(Prefs.whisperModel) private var selected = WhisperModel.turbo.id

    var body: some View {
        ForEach(WhisperModel.all) { model in
            HStack(spacing: 14) {
                Image(systemName: selected == model.id ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected == model.id ? Theme.accent : .secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Whisper \(model.name)").fontWeight(.medium)
                        Text(model.size).font(.caption).foregroundStyle(.secondary)
                        if model == .turbo { Badge(text: "Recommended", color: Theme.accent) }
                    }
                    Text(model.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                status(for: model)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .contentShape(Rectangle())
            .onTapGesture { use(model) }
        }
    }

    @ViewBuilder private func status(for model: WhisperModel) -> some View {
        let active = whisper.activeModel == model.id
        if active, case .downloading(let fraction) = whisper.status {
            ProgressView(value: fraction).frame(width: 110).tint(Theme.accent)
        } else if active, whisper.status == .loading {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Preparing…").font(.caption) }
        } else if whisper.loadedModel == model.id, whisper.isReady {
            Badge(text: "Ready", color: Theme.success, symbol: "checkmark")
        } else if whisper.downloaded.contains(model.id) {
            HStack(spacing: 4) {
                Button("Use") { use(model) }.buttonStyle(SecondaryButtonStyle())
                HoverIconButton(symbol: "trash", help: "Delete download", tint: Theme.danger) {
                    whisper.delete(model: model.id)
                }
            }
        } else {
            Button { use(model) } label: { Label("Download", systemImage: "arrow.down.circle") }
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    private func use(_ model: WhisperModel) {
        selected = model.id
        whisper.prepare(model: model.id)
    }
}

private struct RemoteSettings: View {
    @AppStorage(Prefs.remoteURL) private var url = ""
    @AppStorage(Prefs.remoteModel) private var model = ""
    @AppStorage(Prefs.remoteFallback) private var fallback = true
    @State private var key = Keychain.get(RemoteEngine.keychainAccount)
    @State private var testResult: String?
    @State private var models: [String] = []
    @State private var testing = false

    var body: some View {
        SettingsGroup(title: "Remote server", footer: "Audio is sent to this server when you dictate.") {
            SettingsRow(symbol: "sparkles.rectangle.stack", title: "Preset") {
                Menu("Fill in…") {
                    ForEach(RemoteEngine.presets) { preset in
                        Button(preset.name) { url = preset.url; model = preset.model }
                    }
                }
                .fixedSize()
            }
            SettingsRow(symbol: "link", title: "Server address") {
                TextField("", text: $url, prompt: Text("https://api.groq.com/openai/v1"))
                    .textFieldStyle(.roundedBorder).frame(width: 300)
            }
            SettingsRow(symbol: "key", title: "API key", subtitle: "Kept in your keychain.") {
                SecureField("", text: $key).textFieldStyle(.roundedBorder).frame(width: 300)
                    .onChange(of: key) { _, value in Keychain.set(value, for: RemoteEngine.keychainAccount) }
            }
            SettingsRow(symbol: "cpu", title: "Model") {
                if models.isEmpty {
                    TextField("", text: $model).textFieldStyle(.roundedBorder).frame(width: 300)
                } else {
                    Picker("", selection: $model) {
                        ForEach(models, id: \.self) { Text($0).tag($0) }
                        if !models.contains(model) { Text(model).tag(model) }
                    }
                    .labelsHidden().frame(width: 300)
                }
            }
            SettingsRow(symbol: "checkmark.shield", title: "Connection", subtitle: testResult) {
                Button(testing ? "Testing…" : "Test") { test() }.buttonStyle(SecondaryButtonStyle()).disabled(testing)
            }
            SettingsRow(symbol: "arrow.uturn.backward", title: "Fall back to this Mac",
                        subtitle: "If the server fails, use a local model so nothing is lost.") {
                Toggle("", isOn: $fallback).labelsHidden().toggleStyle(.switch)
            }
        }
    }

    private func test() {
        testing = true
        Task {
            do {
                models = try await RemoteEngine.listModels(base: url, key: key)
                testResult = "Connected · \(models.count) models"
            } catch {
                testResult = error.localizedDescription
            }
            testing = false
        }
    }
}

struct ParakeetModels: View {
    @EnvironmentObject var parakeet: ParakeetEngine
    @AppStorage(Prefs.parakeetModel) private var selected = "ultra"

    var body: some View {
        ForEach(parakeet.models) { model in
            ModelRow(model: model, selected: selected == model.id, recommended: model.id == "ultra") {
                selected = model.id
                parakeet.prepare()
            }
        }
    }
}

/// A downloadable FluidAudio model: select, download progress, ready, delete.
struct ModelRow<Handle>: View {
    @ObservedObject var model: ManagedModel<Handle>
    let selected: Bool
    var recommended = false
    let use: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .font(.title3)
                .foregroundStyle(selected ? Theme.accent : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.name).fontWeight(.medium)
                    Text(model.size).font(.caption).foregroundStyle(.secondary)
                    if recommended { Badge(text: "Recommended", color: Theme.accent) }
                }
                Text(model.detail).font(.caption).foregroundStyle(.secondary)
                if case .failed(let reason) = model.status {
                    Text(reason).font(.caption).foregroundStyle(Theme.danger).lineLimit(2)
                }
            }
            Spacer()
            status
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture(perform: use)
    }

    @ViewBuilder private var status: some View {
        switch model.status {
        case .downloading(let fraction):
            ProgressView(value: fraction).frame(width: 110).tint(Theme.accent)
        case .loading:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Preparing…").font(.caption) }
        case .ready:
            Badge(text: "Ready", color: Theme.success, symbol: "checkmark")
        case .idle, .failed:
            if model.isDownloaded {
                HStack(spacing: 4) {
                    Button("Use", action: use).buttonStyle(SecondaryButtonStyle())
                    HoverIconButton(symbol: "trash", help: "Delete download", tint: Theme.danger) { model.delete() }
                }
            } else {
                Button(action: use) { Label("Download", systemImage: "arrow.down.circle") }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }
}

private struct StopPhraseSettings: View {
    @EnvironmentObject var live: LiveTranscriber
    @AppStorage(Prefs.stopPhraseEnabled) private var enabled = false
    @AppStorage(Prefs.stopPhrase) private var phrase = "over and out"
    @AppStorage(Prefs.returnAfterStopPhrase) private var pressReturn = false

    var body: some View {
        SettingsGroup(title: "Stop phrase",
                      footer: "Say the phrase at the end of a hands-free dictation to finish it; it's removed from your text. English only — Scribe listens for it with the live preview model.") {
            SettingsRow(symbol: "hand.raised", title: "Finish with a phrase") {
                Toggle("", isOn: $enabled).labelsHidden().toggleStyle(.switch)
                    .onChange(of: enabled) { _, on in if on { live.prepare() } }
            }
            if enabled {
                SettingsRow(symbol: "quote.bubble", title: "Phrase") {
                    TextField("", text: $phrase, prompt: Text("over and out"))
                        .textFieldStyle(.roundedBorder).frame(width: 220)
                }
                SettingsRow(symbol: "return", title: "Then press Return", subtitle: "Sends the message in chat apps.") {
                    Toggle("", isOn: $pressReturn).labelsHidden().toggleStyle(.switch)
                }
                if !live.isReady {
                    ModelRow(model: live.model, selected: true) { live.prepare() }
                }
            }
        }
    }
}

private struct LiveTextSettings: View {
    @EnvironmentObject var live: LiveTranscriber
    @AppStorage(Prefs.liveText) private var enabled = false

    var body: some View {
        SettingsGroup(title: "Live preview",
                      footer: "English only. The preview uses a small streaming model; the text that gets inserted still comes from the engine above.") {
            SettingsRow(symbol: "text.bubble", title: "Show words as you speak",
                        subtitle: "Words appear in the recording bubble while you talk.") {
                Toggle("", isOn: $enabled).labelsHidden().toggleStyle(.switch)
                    .onChange(of: enabled) { _, on in
                        if on { live.prepare() } else { live.model.unload() }
                    }
            }
            if enabled {
                ModelRow(model: live.model, selected: true) { live.prepare() }
            }
        }
    }
}

// MARK: - Text & AI

private struct TextTab: View {
    @AppStorage(Prefs.removeFillers) private var removeFillers = true
    @AppStorage(Prefs.spokenCommands) private var spokenCommands = true
    @AppStorage(Prefs.addTrailingSpace) private var trailingSpace = true

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SettingsGroup(title: "Cleanup") {
                SettingsRow(symbol: "scissors", title: "Remove filler words", subtitle: "um, uh, ah, er…") {
                    Toggle("", isOn: $removeFillers).labelsHidden().toggleStyle(.switch)
                }
                SettingsRow(symbol: "return", title: "Spoken commands",
                            subtitle: "“new line”, “new paragraph” — edit them in the Dictionary.") {
                    Toggle("", isOn: $spokenCommands).labelsHidden().toggleStyle(.switch)
                }
                SettingsRow(symbol: "space", title: "Space after each dictation") {
                    Toggle("", isOn: $trailingSpace).labelsHidden().toggleStyle(.switch)
                }
            }
            AISettings()
        }
    }
}

private struct AISettings: View {
    @ObservedObject private var llm = LocalLLM.shared
    @AppStorage(Prefs.aiProvider) private var provider = AIProvider.off.rawValue
    @AppStorage(Prefs.aiURL) private var url = ""
    @AppStorage(Prefs.aiModel) private var model = ""
    @AppStorage(Prefs.aiInstructions) private var instructions = Prefs.defaultInstructions
    @State private var key = Keychain.get(AIFormatter.keychainAccount)
    @State private var testOutput: String?
    @State private var testing = false

    var body: some View {
        SettingsGroup(title: "AI formatting",
                      footer: "If the model fails or rewrites too much, Scribe inserts what you said unchanged.") {
            SettingsRow(symbol: "sparkles", title: "Format with AI",
                        subtitle: provider == AIProvider.apple.rawValue && !AIFormatter.appleAvailable
                            ? "Apple Intelligence isn't turned on for this Mac." : "Tidies punctuation and wording.") {
                Picker("", selection: $provider) {
                    ForEach(AIProvider.allCases) { p in
                        Text(p.label).tag(p.rawValue).disabled(p == .apple && !AIFormatter.appleAvailable)
                    }
                }
                .labelsHidden().fixedSize()
                .onChange(of: provider) { _, value in
                    if value == AIProvider.builtIn.rawValue { llm.prepare() }
                }
            }
            if provider == AIProvider.builtIn.rawValue {
                ModelRow(model: llm.model, selected: true) { llm.prepare() }
            }
            if provider == AIProvider.server.rawValue {
                SettingsRow(symbol: "sparkles.rectangle.stack", title: "Preset") {
                    Menu("Fill in…") {
                        Button("Ollama (local)") { url = "http://localhost:11434/v1"; model = "llama3.2" }
                        Button("OpenAI") { url = "https://api.openai.com/v1"; model = "gpt-4.1-mini" }
                        Button("Groq") { url = "https://api.groq.com/openai/v1"; model = "llama-3.1-8b-instant" }
                    }
                    .fixedSize()
                }
                SettingsRow(symbol: "link", title: "Server address") {
                    TextField("", text: $url).textFieldStyle(.roundedBorder).frame(width: 300)
                }
                SettingsRow(symbol: "cpu", title: "Model") {
                    TextField("", text: $model).textFieldStyle(.roundedBorder).frame(width: 300)
                }
                SettingsRow(symbol: "key", title: "API key", subtitle: "If needed. Kept in your keychain.") {
                    SecureField("", text: $key).textFieldStyle(.roundedBorder).frame(width: 300)
                        .onChange(of: key) { _, value in Keychain.set(value, for: AIFormatter.keychainAccount) }
                }
            }
            if provider != AIProvider.off.rawValue {
                SettingsBlock {
                    HStack {
                        Text("Instructions").fontWeight(.medium)
                        Spacer()
                        Button("Reset") { instructions = Prefs.defaultInstructions }.buttonStyle(.link)
                    }
                    TextEditor(text: $instructions)
                        .font(.callout).frame(height: 100)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10))
                    HStack(alignment: .top, spacing: 10) {
                        Button(testing ? "Testing…" : "Try it") { test() }
                            .buttonStyle(SecondaryButtonStyle()).disabled(testing)
                        if let testOutput {
                            Text(testOutput).font(.callout).textSelection(.enabled)
                                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    private func test() {
        testing = true
        Task {
            do {
                testOutput = try await AIFormatter.test(config: .init(
                    provider: AIProvider(rawValue: provider) ?? .off, instructions: instructions,
                    serverURL: url, model: model))
            } catch {
                testOutput = error.localizedDescription
            }
            testing = false
        }
    }
}

// MARK: - General

private struct GeneralTab: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject var store: Store
    @AppStorage(Prefs.sounds) private var sounds = true
    @AppStorage(Prefs.keepAudio) private var keepAudio = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var recordingsSize = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SettingsGroup(title: "App") {
                SettingsRow(symbol: "power", color: Theme.success, title: "Open at login") {
                    Toggle("", isOn: $launchAtLogin).labelsHidden().toggleStyle(.switch)
                        .onChange(of: launchAtLogin) { _, enabled in
                            do {
                                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            } catch {
                                launchAtLogin = SMAppService.mainApp.status == .enabled
                            }
                        }
                }
                SettingsRow(symbol: "speaker.wave.2", title: "Start and stop sounds") {
                    Toggle("", isOn: $sounds).labelsHidden().toggleStyle(.switch)
                }
            }
            SettingsGroup(title: "Privacy & storage") {
                SettingsRow(symbol: "waveform.path", title: "Keep recordings",
                            subtitle: "For playback and re-transcribing. Using \(recordingsSize).") {
                    Toggle("", isOn: $keepAudio).labelsHidden().toggleStyle(.switch)
                }
                SettingsRow(symbol: "folder", color: .blue, title: "Data folder",
                            subtitle: "History, dictionary, recordings and models.") {
                    Button("Show in Finder") { NSWorkspace.shared.open(store.directory) }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            SettingsGroup(title: "Help") {
                SettingsRow(symbol: "sparkle", title: "Setup guide", subtitle: "Run the welcome steps again.") {
                    Button("Open") { openWindow(id: "onboarding") }.buttonStyle(SecondaryButtonStyle())
                }
                SettingsRow(symbol: "info.circle", color: .secondary, title: "About & acknowledgements",
                            subtitle: "Version and open-source licences.") {
                    Button("Show") {
                        NSApp.activate(ignoringOtherApps: true)
                        NSApp.orderFrontStandardAboutPanel(nil)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .onAppear { recordingsSize = Self.size(of: store.audioDirectory) }
    }

    private static func size(of directory: URL) -> String {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

// MARK: - Languages

enum Languages {
    static let all: [(code: String, name: String)] = [
        ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("en-AU", "English (Australia)"),
        ("en-CA", "English (Canada)"), ("en-IN", "English (India)"),
        ("pt-BR", "Portuguese (Brazil)"), ("pt-PT", "Portuguese (Portugal)"),
        ("es-ES", "Spanish (Spain)"), ("es-MX", "Spanish (Mexico)"), ("fr-FR", "French"),
        ("de-DE", "German"), ("it-IT", "Italian"), ("nl-NL", "Dutch"), ("sv-SE", "Swedish"),
        ("pl-PL", "Polish"), ("tr-TR", "Turkish"), ("ru-RU", "Russian"), ("uk-UA", "Ukrainian"),
        ("ja-JP", "Japanese"), ("ko-KR", "Korean"), ("zh-CN", "Chinese (Simplified)"),
        ("zh-TW", "Chinese (Traditional)"), ("hi-IN", "Hindi"), ("ar-SA", "Arabic"),
    ]
}
