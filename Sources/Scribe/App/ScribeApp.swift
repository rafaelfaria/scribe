import AppKit
import AVFoundation
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `Scribe --transcribe file.wav [--whisper]` runs the speech pipeline
        // headlessly and prints the result; used to test without a microphone.
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--transcribe"), args.count > index + 1 {
            NSApp.setActivationPolicy(.prohibited)
            DispatchQueue.main.async { NSApp.windows.forEach { $0.orderOut(nil) } }
            transcribeFile(args[index + 1], whisper: args.contains("--whisper"))
            return
        }
        AppState.shared.start()
    }

    /// Clicking the Dock icon with no window open brings the main window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Test hook: `--transcribe file [--engine whisper|parakeet|sensevoice|apple|live]`.
    private func transcribeFile(_ path: String, whisper legacyWhisper: Bool) {
        let args = CommandLine.arguments
        let engineArg = args.firstIndex(of: "--engine").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil }
            ?? (legacyWhisper ? "whisper" : "apple")
        Task { @MainActor in
            do {
                Prefs.register()
                let samples = try AudioFiles.loadSamples(from: URL(fileURLWithPath: path))
                let state = AppState.shared
                let started = Date()
                func wait(_ ready: () -> Bool, _ status: () -> ModelStatus) async throws {
                    while !ready() {
                        if case .failed(let reason) = status() { throw EngineError.server(reason) }
                        try await Task.sleep(for: .milliseconds(300))
                    }
                }
                let raw: String
                let engineName: String
                switch engineArg {
                case "vocab":
                    // --vocab "Term1,Term2": Parakeet with and without boosting.
                    let terms = (args.firstIndex(of: "--vocab").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } ?? "")
                        .split(separator: ",").map { VocabularyTerm(text: String($0), aliases: []) }
                    state.parakeet.prepare()
                    try await wait({ state.parakeet.isReady }, { state.parakeet.selected.status })
                    state.parakeet.vocabularyHelper.prepare()
                    try await wait({ state.parakeet.vocabularyHelper.isReady }, { state.parakeet.vocabularyHelper.status })
                    let plain = try await state.parakeet.transcribe(samples: samples, language: nil)
                    let boosted = try await state.parakeet.transcribe(samples: samples, language: nil, vocabulary: terms)
                    print("WITHOUT: \(plain)\nWITH:    \(boosted)")
                    exit(0)
                case "llm":
                    LocalLLM.shared.prepare()
                    try await wait({ LocalLLM.shared.isReady }, { LocalLLM.shared.model.status })
                    let loadTime = Date().timeIntervalSince(started)
                    for sample in ["um so i think we should uh meet on tuesday at like three pm and then go over the the budget",
                                   "what time is the meeting tomorrow",
                                   "hey can you send me the file thanks"] {
                        let t = Date()
                        let out = await AIFormatter.format(sample, config: .init(provider: .builtIn, instructions: Prefs.defaultInstructions))
                        print("IN:  \(sample)\nOUT: \(out ?? "(kept original)")  [\(String(format: "%.2f", Date().timeIntervalSince(t)))s]")
                    }
                    print("LOAD: \(Int(loadTime))s")
                    exit(0)
                case "stopphrase":
                    for text in ["Send it now, over and out.", "Over and out", "Thanks team over and out!", "We are not over and done"] {
                        print("\(text) -> ends=\(TextPipeline.endsWithStopPhrase(text, phrase: "over and out")) stripped='\(TextPipeline.removingStopPhrase(text, phrase: "over and out"))'")
                    }
                    exit(0)
                case "live":
                    state.live.prepare()
                    try await wait({ state.live.isReady }, { state.live.model.status })
                    let loadTime = Date().timeIntervalSince(started)
                    let manager = state.live.model.handle!
                    await manager.reset()
                    let chunk = 5_120
                    var index = 0
                    while index < samples.count {
                        let slice = Array(samples[index..<min(index + chunk, samples.count)])
                        _ = try await manager.process(audioBuffer: AudioFiles.buffer(from: slice, convertedTo: AudioFiles.workingFormat))
                        index += chunk
                    }
                    raw = try await manager.finish()
                    engineName = "Live preview (load \(Int(loadTime))s)"
                case "parakeet", "sensevoice":
                    let kind: EngineKind = engineArg == "parakeet" ? .parakeet : .senseVoice
                    if kind == .parakeet {
                        state.parakeet.prepare()
                        try await wait({ state.parakeet.isReady }, { state.parakeet.selected.status })
                    } else {
                        state.senseVoice.prepare()
                        try await wait({ state.senseVoice.isReady }, { state.senseVoice.model.status })
                    }
                    let loadTime = Date().timeIntervalSince(started)
                    let t = Date()
                    (raw, engineName) = try await state.transcribe(samples, engine: kind)
                    print("LOAD: \(Int(loadTime))s  TRANSCRIBE: \(String(format: "%.2f", Date().timeIntervalSince(t)))s")
                default:
                    let kind = EngineKind(rawValue: engineArg) ?? .apple
                    if kind == .whisper {
                        state.whisper.prepare(model: Prefs.string(Prefs.whisperModel))
                        while !state.whisper.isReady {
                            if case .failed(let reason) = state.whisper.status { throw EngineError.server(reason) }
                            try await Task.sleep(for: .milliseconds(300))
                        }
                    }
                    (raw, engineName) = try await state.transcribe(samples, engine: kind)
                }
                let text = await TextPipeline.process(raw, options: .init(dictionary: state.store.dictionary))
                print("ENGINE: \(engineName)\nRAW: \(raw)\nTEXT: \(text)")
                exit(0)
            } catch {
                print("ERROR: \(error.localizedDescription)")
                exit(1)
            }
        }
    }
}

@main
struct ScribeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState.shared
    @StateObject private var navigation = Navigation.shared

    var body: some Scene {
        Window("Scribe", id: "main") {
            MainWindow()
                .environmentObject(state)
                .environmentObject(state.store)
                .environmentObject(state.whisper)
                .environmentObject(state.parakeet)
                .environmentObject(state.senseVoice)
                .environmentObject(state.live)
                .environmentObject(navigation)
                .frame(minWidth: 900, minHeight: 600)
                .tint(Theme.accent)
        }
        .defaultSize(width: 1120, height: 760)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appSettings) {
                Button("Settings…") { show(.settings) }.keyboardShortcut(",")
            }
        }

        Window("Welcome to Scribe", id: "onboarding") {
            OnboardingView()
                .environmentObject(state)
                .environmentObject(state.store)
                .environmentObject(state.whisper)
                .environmentObject(state.parakeet)
                .environmentObject(state.senseVoice)
                .environmentObject(state.live)
                .tint(Theme.accent)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        MenuBarExtra {
            MenuContent(show: show).environmentObject(state)
        } label: {
            Image(systemName: menuIcon)
        }
    }

    private func show(_ section: Page) {
        navigation.section = section
        NSApp.activate(ignoringOtherApps: true)
        // Reopen brings the main window back if it was closed.
        if !NSApp.windows.contains(where: { $0.identifier?.rawValue == "main" && $0.isVisible }) {
            NSApp.sendAction(Selector(("newWindowForTab:")), to: nil, from: nil)
        }
    }

    private var menuIcon: String {
        switch state.phase {
        case .idle: "waveform"
        case .recording: "mic.fill"
        case .transcribing: "ellipsis"
        }
    }
}

private struct MenuContent: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    let show: (Page) -> Void

    var body: some View {
        Button(state.phase == .idle ? "Start Dictation" : "Stop Dictation") { state.toggleRecording() }
            .disabled(state.phase == .transcribing)
        Button("Paste Last Dictation") { state.pasteLast() }
            .disabled(state.store.dictations.isEmpty)
        Divider()
        Button("Open Scribe") { open(.home) }
        Button("Dictionary") { open(.dictionary) }
        Button("Settings…") { open(.settings) }
        Divider()
        Button("About Scribe") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        Button("Quit Scribe") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func open(_ section: Page) {
        Navigation.shared.section = section
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
