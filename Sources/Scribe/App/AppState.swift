import AppKit
import AVFoundation
import Combine
import SwiftUI

/// The dictation controller: trigger handling, recording, transcription,
/// text processing and insertion. Views observe it for state.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    enum Phase: Equatable {
        case idle
        case recording(locked: Bool)
        case transcribing
    }

    struct Toast: Equatable {
        enum Kind { case info, error, success }
        var text: String
        var kind: Kind
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: 24)
    @Published private(set) var recordingStarted = Date()
    @Published private(set) var toast: Toast?
    @Published private(set) var accessibilityGranted = Inserter.isTrusted
    @Published private(set) var microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @Published private(set) var importQueue: [URL] = []
    /// Bumped when a dictation is inserted; onboarding listens for it.
    @Published private(set) var lastInsertedID: UUID?

    let store = Store()
    let whisper = WhisperEngine()
    let parakeet = ParakeetEngine()
    let senseVoice = SenseVoiceEngine()
    let live = LiveTranscriber()

    private let monitor = HotkeyMonitor()
    private let recorder = Recorder()
    private let bubble = BubblePanel()
    private let ducker = VolumeDucker()
    private var pressedAt = Date.distantPast
    private var target: NSRunningApplication?
    private var permissionTimer: Timer?
    private var importing = false
    private var liveObserver: AnyCancellable?
    /// Set when the stop phrase ended the dictation.
    private var stoppedByPhrase = false
    /// Recording was started with a button in Scribe's own window (not the shortcut).
    private var startedFromButton = false

    /// A press shorter than this is a tap, not a hold.
    private let tapThreshold: TimeInterval = 0.35

    // MARK: Lifecycle

    func start() {
        Prefs.register()
        monitor.onDown = { [weak self] in self?.onMain { $0.triggerDown() } }
        monitor.onUp = { [weak self] in self?.onMain { $0.triggerUp() } }
        // These run on the main run loop (the tap is installed there) and must
        // answer synchronously whether to swallow the key.
        monitor.onEscape = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, case .recording = self.phase else { return false }
                self.cancel()
                return true
            }
        }
        monitor.onSpace = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, Prefs.bool(Prefs.spaceLocks), self.monitor.isHeld,
                      case .recording(locked: false) = self.phase else { return false }
                self.phase = .recording(locked: true)
                return true
            }
        }
        monitor.onChord = { [weak self] in
            self?.onMain { state in
                guard case .recording(locked: false) = state.phase,
                      Date().timeIntervalSince(state.recordingStarted) < 1.5 else { return }
                state.cancel(silently: true)
            }
        }
        recorder.onLevel = { [weak self] level in self?.onMain { $0.push(level: level) } }
        let live = self.live
        recorder.onSamples = { samples in live.append(samples) }
        bubble.install(state: self)
        // Hands-free stop: finish when the live preview ends with the stop phrase.
        liveObserver = live.$text.receive(on: RunLoop.main).sink { [weak self] text in
            guard let self, Prefs.bool(Prefs.stopPhraseEnabled), case .recording = self.phase,
                  TextPipeline.endsWithStopPhrase(text, phrase: Prefs.string(Prefs.stopPhrase)) else { return }
            self.stoppedByPhrase = true
            self.finishRecording()
        }

        prepareEngine()
        monitor.start()
        // Permissions can be granted at any time; pick them up without a relaunch.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }
    }

    private func onMain(_ body: @escaping @MainActor (AppState) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated { body(self) }
        }
    }

    /// Loads the selected Whisper model when Whisper is the engine (or the
    /// remote engine's fallback). Until it's ready, Apple Speech fills in.
    func prepareEngine() {
        switch Prefs.currentEngine {
        case .whisper, .remote: whisper.prepare(model: Prefs.string(Prefs.whisperModel))
        case .parakeet:
            parakeet.prepare()
            if !store.vocabularyTerms.isEmpty { parakeet.vocabularyHelper.prepare() }
        case .senseVoice: senseVoice.prepare()
        case .apple: break
        }
        if Prefs.bool(Prefs.liveText) || Prefs.bool(Prefs.stopPhraseEnabled) { live.prepare() }
        if Prefs.currentAIProvider == .builtIn { LocalLLM.shared.prepare() }
    }

    func refreshPermissions() {
        accessibilityGranted = Inserter.isTrusted
        microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if accessibilityGranted, !monitor.isRunning { monitor.start() }
    }

    func requestMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in self?.onMain { $0.refreshPermissions() } }
        default:
            Inserter.openMicrophoneSettings()
        }
    }

    func requestAccessibility() {
        Inserter.promptForAccessibility()
        Inserter.openAccessibilitySettings()
    }

    var shortcutRecorderActive: Bool {
        get { monitor.paused }
        set { monitor.paused = newValue }
    }

    // MARK: Triggers

    private func triggerDown() {
        let mode = Prefs.currentRecordMode
        switch phase {
        case .idle:
            pressedAt = Date()
            beginRecording(locked: mode == .toggle)
        case .recording(let locked):
            if locked { finishRecording() }
        case .transcribing:
            break
        }
    }

    private func triggerUp() {
        guard case .recording(locked: false) = phase else { return }
        let held = Date().timeIntervalSince(pressedAt)
        switch Prefs.currentRecordMode {
        case .holdOrTap:
            if held < tapThreshold { phase = .recording(locked: true) } else { finishRecording() }
        case .hold:
            if held < 0.2 { cancel(silently: true) } else { finishRecording() }
        case .toggle:
            break
        }
    }

    /// Menu, bubble and window buttons.
    func toggleRecording() {
        switch phase {
        case .idle:
            beginRecording(locked: true)
            if case .recording = phase { startedFromButton = true }
        case .recording: finishRecording()
        case .transcribing: break
        }
    }

    func stopFromBubble() { if case .recording = phase { finishRecording() } }
    func cancelFromBubble() { if case .recording = phase { cancel() } }

    // MARK: Recording

    private func beginRecording(locked: Bool) {
        guard microphoneGranted else {
            requestMicrophone()
            show("Scribe needs microphone access", .error)
            return
        }
        let device = Prefs.string(Prefs.inputDevice)
        do {
            try recorder.start(deviceUID: device.isEmpty ? nil : device)
        } catch {
            show(error.localizedDescription, .error)
            return
        }
        target = NSWorkspace.shared.frontmostApplication
        recordingStarted = Date()
        levels = Array(repeating: 0, count: levels.count)
        toast = nil
        phase = .recording(locked: locked)
        stoppedByPhrase = false
        startedFromButton = false
        // The stop phrase is heard through the live preview, so it needs it running.
        if (Prefs.bool(Prefs.liveText) || Prefs.bool(Prefs.stopPhraseEnabled)), live.isReady { live.start() }
        if Prefs.bool(Prefs.duckVolume) { ducker.duck() }
        playSound("Tink")
    }

    private func cancel(silently: Bool = false) {
        _ = recorder.stop()
        live.stop()
        ducker.restore()
        phase = .idle
        if !silently { show("Cancelled", .info) }
    }

    private func finishRecording() {
        var samples = recorder.stop()
        live.stop()
        ducker.restore()
        let duration = Date().timeIntervalSince(recordingStarted)
        playSound("Pop")

        guard Double(samples.count) / AudioFiles.sampleRate > 0.3 else {
            phase = .idle
            return
        }
        if Prefs.bool(Prefs.boostQuiet) { samples = AudioFiles.normalizeIfQuiet(samples) }
        phase = .transcribing

        let app = target
        let rule = store.rule(for: app?.bundleIdentifier)
        Task {
            let audioFile = Prefs.bool(Prefs.keepAudio) ? saveAudio(samples) : nil
            var item = HistoryItem(
                text: "", raw: "", app: app?.localizedName, bundleID: app?.bundleIdentifier,
                duration: duration, audioFile: audioFile)
            do {
                let (raw, engineName) = try await transcribe(samples, engine: rule?.engine ?? Prefs.currentEngine)
                guard !raw.isEmpty else {
                    phase = .idle
                    if let audioFile { try? FileManager.default.removeItem(at: store.audioDirectory.appendingPathComponent(audioFile)) }
                    show("Didn't catch that", .info)
                    return
                }
                let spoken = Prefs.bool(Prefs.stopPhraseEnabled)
                    ? TextPipeline.removingStopPhrase(raw, phrase: Prefs.string(Prefs.stopPhrase)) : raw
                let pressReturn = stoppedByPhrase && Prefs.bool(Prefs.returnAfterStopPhrase)
                guard !spoken.trimmingCharacters(in: .whitespaces).isEmpty else {
                    phase = .idle
                    return
                }
                let text = await TextPipeline.process(spoken, options: pipelineOptions(rule: rule))
                item.raw = raw
                item.text = text
                item.words = HistoryItem.countWords(text)
                item.engine = engineName
                store.history.insert(item, at: 0)
                phase = .idle

                // Dictating from Scribe's own Dictate/mic button: there's no other
                // app to type into, so hand the text over via the clipboard.
                if startedFromButton, app?.processIdentifier == NSRunningApplication.current.processIdentifier {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    lastInsertedID = item.id
                    show("Copied — paste it anywhere with ⌘V", .success)
                    return
                }
                let insertion = Prefs.bool(Prefs.addTrailingSpace) && !text.hasSuffix("\n") ? text + " " : text
                if Inserter.insert(insertion, mode: rule?.insertMode ?? .paste) {
                    lastInsertedID = item.id
                    if pressReturn {
                        // Let the paste land before sending Return.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Inserter.pressReturn() }
                    }
                } else {
                    show("Copied. Allow Accessibility so Scribe can paste.", .error)
                }
            } catch {
                // Keep the audio of a failed dictation so it can be retried.
                if item.audioFile == nil { item.audioFile = saveAudio(samples) }
                item.status = .failed
                item.error = error.localizedDescription
                store.history.insert(item, at: 0)
                phase = .idle
                show(error.localizedDescription, .error)
            }
        }
    }

    // MARK: Transcription

    private func languageCode() -> String? {
        let setting = Prefs.string(Prefs.language)
        return setting == "auto" || setting.isEmpty ? nil : String(setting.prefix(2)).lowercased()
    }

    private func appleLocale() -> String {
        let setting = Prefs.string(Prefs.language)
        return setting == "auto" || setting.isEmpty ? Locale.current.identifier(.bcp47) : setting
    }

    /// Runs `engine`, falling back to whatever is available so a dictation never just fails.
    func transcribe(_ samples: [Float], engine: EngineKind) async throws -> (String, String) {
        let vocabulary = store.vocabulary
        switch engine {
        case .whisper:
            if whisper.isReady {
                let name = "Whisper " + WhisperModel.named(whisper.loadedModel ?? "").name
                return (try await whisper.transcribe(samples: samples, language: languageCode(), vocabulary: vocabulary), name)
            }
            prepareEngine()
            return (try await AppleSpeech.transcribe(samples: samples, localeID: appleLocale(), vocabulary: vocabulary),
                    "Apple Speech")
        case .apple:
            return (try await AppleSpeech.transcribe(samples: samples, localeID: appleLocale(), vocabulary: vocabulary),
                    "Apple Speech")
        case .parakeet:
            if parakeet.isReady {
                let name = "Parakeet " + parakeet.selected.name
                return (try await parakeet.transcribe(
                    samples: samples, language: languageCode(), vocabulary: store.vocabularyTerms), name)
            }
            parakeet.prepare()
            return (try await AppleSpeech.transcribe(samples: samples, localeID: appleLocale(), vocabulary: vocabulary),
                    "Apple Speech")
        case .senseVoice:
            if senseVoice.isReady {
                return (try await senseVoice.transcribe(samples: samples), "SenseVoice")
            }
            senseVoice.prepare()
            return (try await AppleSpeech.transcribe(samples: samples, localeID: appleLocale(), vocabulary: vocabulary),
                    "Apple Speech")
        case .remote:
            do {
                let text = try await RemoteEngine.transcribe(samples: samples, language: languageCode(), vocabulary: vocabulary)
                return (text, Prefs.string(Prefs.remoteModel))
            } catch {
                guard Prefs.bool(Prefs.remoteFallback) else { throw error }
                return try await transcribe(samples, engine: whisper.isReady ? .whisper : .apple)
            }
        }
    }

    func pipelineOptions(rule: AppRule?) -> TextPipeline.Options {
        var options = TextPipeline.Options(
            removeFillers: Prefs.bool(Prefs.removeFillers),
            spokenCommands: Prefs.bool(Prefs.spokenCommands),
            dictionary: store.dictionary)
        let provider = Prefs.currentAIProvider
        let enabled = rule?.aiFormatting ?? (provider != .off)
        if enabled, provider != .off {
            var instructions = Prefs.string(Prefs.aiInstructions)
            if let extra = rule?.instructions, !extra.isEmpty {
                instructions += "\nIn this app (\(rule?.appName ?? "")): \(extra)"
            }
            options.ai = .init(
                provider: provider, instructions: instructions,
                serverURL: Prefs.string(Prefs.aiURL), model: Prefs.string(Prefs.aiModel))
        }
        return options
    }

    private func saveAudio(_ samples: [Float]) -> String? {
        let name = UUID().uuidString + ".wav"
        do {
            try AudioFiles.writeWAV(samples, to: store.audioDirectory.appendingPathComponent(name))
            return name
        } catch {
            return nil
        }
    }

    // MARK: History actions

    func retry(_ item: HistoryItem, engine: EngineKind) {
        guard let url = store.audioURL(for: item) else {
            show("The recording for this item wasn't kept.", .error)
            return
        }
        var updated = item
        updated.status = .done
        updated.error = nil
        updated.engine = "Working…"
        store.update(updated)
        Task {
            do {
                let samples = try AudioFiles.loadSamples(from: url)
                let (raw, name) = try await transcribe(samples, engine: engine)
                updated.raw = raw
                updated.text = await TextPipeline.process(raw, options: pipelineOptions(rule: store.rule(for: item.bundleID)))
                updated.words = HistoryItem.countWords(updated.text)
                updated.engine = name
            } catch {
                updated.status = .failed
                updated.error = error.localizedDescription
                updated.engine = item.engine
            }
            store.update(updated)
        }
    }

    func pasteLast() {
        guard let last = store.dictations.first else { return }
        Inserter.paste(last.text)
    }

    // MARK: File import

    static let importableTypes = ["wav", "mp3", "m4a", "aac", "aiff", "aif", "caf", "flac", "mp4", "mov", "m4v"]

    func importFiles(_ urls: [URL]) {
        let accepted = urls.filter { Self.importableTypes.contains($0.pathExtension.lowercased()) }
        guard !accepted.isEmpty else {
            show("Those files aren't audio Scribe can read.", .error)
            return
        }
        importQueue.append(contentsOf: accepted)
        processImports()
    }

    private func processImports() {
        guard !importing, let url = importQueue.first else { return }
        importing = true
        Task {
            var item = HistoryItem(text: "", raw: "", duration: 0, source: .file, fileName: url.lastPathComponent)
            do {
                let samples = try await Task.detached { try AudioFiles.loadSamples(from: url) }.value
                item.duration = Double(samples.count) / AudioFiles.sampleRate
                item.audioFile = saveAudio(samples)
                let (raw, name) = try await transcribe(samples, engine: Prefs.currentEngine)
                item.raw = raw
                item.text = await TextPipeline.process(raw, options: pipelineOptions(rule: nil))
                item.words = HistoryItem.countWords(item.text)
                item.engine = name
            } catch {
                item.status = .failed
                item.error = error.localizedDescription
            }
            store.history.insert(item, at: 0)
            importQueue.removeFirst()
            importing = false
            processImports()
        }
    }

    // MARK: Feedback

    private func push(level: Float) {
        guard case .recording = phase else { return }
        // Speech RMS sits well below 1.0; scale so normal talking fills the bars.
        levels.removeFirst()
        levels.append(min(1, sqrt(level) * 3.2))
    }

    func show(_ text: String, _ kind: Toast.Kind) {
        let toast = Toast(text: text, kind: kind)
        self.toast = toast
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
            if self?.toast == toast { self?.toast = nil }
        }
    }

    private func playSound(_ name: String) {
        guard Prefs.bool(Prefs.sounds) else { return }
        NSSound(named: name)?.play()
    }
}
