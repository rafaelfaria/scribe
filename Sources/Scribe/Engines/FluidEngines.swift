import AVFoundation
import Combine
import FluidAudio
import Foundation

/// State of one downloadable on-device model.
enum ModelStatus: Equatable {
    case idle
    case downloading(Double)
    case loading
    case ready
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .downloading, .loading: true
        default: false
        }
    }
}

/// One FluidAudio model: where it lives, how to download/load it, and its
/// state. `Handle` is the loaded manager actor used to transcribe.
@MainActor
final class ManagedModel<Handle>: ObservableObject, Identifiable {
    let id: String
    let name: String
    let size: String
    let detail: String
    let folder: URL

    @Published private(set) var status: ModelStatus = .idle
    @Published private(set) var isDownloaded = false
    private(set) var handle: Handle?

    private let isComplete: () -> Bool
    private let loader: (@escaping @Sendable (Double) -> Void) async throws -> Handle
    private var task: Task<Void, Never>?

    var isReady: Bool { status == .ready && handle != nil }

    init(id: String, name: String, size: String, detail: String, folder: URL,
         isComplete: @escaping () -> Bool,
         loader: @escaping (@escaping @Sendable (Double) -> Void) async throws -> Handle) {
        self.id = id
        self.name = name
        self.size = size
        self.detail = detail
        self.folder = folder
        self.isComplete = isComplete
        self.loader = loader
        refresh()
    }

    func refresh() { isDownloaded = isComplete() }

    /// Downloads if needed, then loads. Safe to call repeatedly.
    func prepare() {
        guard handle == nil, task == nil else { return }
        status = .downloading(isDownloaded ? 1 : 0)
        task = Task {
            do {
                let handle = try await loader { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, case .downloading = self.status else { return }
                        // Past the download the library compiles the model.
                        self.status = fraction >= 1 ? .loading : .downloading(fraction)
                    }
                }
                self.handle = handle
                status = .ready
            } catch {
                status = .failed(error.localizedDescription)
            }
            refresh()
            task = nil
        }
    }

    func unload() {
        task?.cancel()
        task = nil
        handle = nil
        if status != .idle { status = .idle }
    }

    func delete() {
        unload()
        try? FileManager.default.removeItem(at: folder)
        refresh()
    }
}

/// FluidAudio's shared model folder.
private let fluidModels = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("FluidAudio/Models", isDirectory: true)

// MARK: - Parakeet (batch)

/// A Dictionary term for vocabulary boosting: the right spelling plus
/// the ways the model tends to mishear it.
struct VocabularyTerm: Hashable {
    let text: String
    let aliases: [String]
}

@MainActor
final class ParakeetEngine: ObservableObject {
    let models: [ManagedModel<AsrManager>]
    /// Small CTC model that spots Dictionary words in the audio and fixes
    /// the transcript where Parakeet misheard them.
    let vocabularyHelper: ManagedModel<CtcModels>
    private var session: VocabularyBoostingSession?
    private var sessionTerms: [VocabularyTerm] = []
    private var observers: [Any] = []

    init() {
        func make(_ id: String, _ name: String, _ size: String, _ detail: String,
                  _ version: AsrModelVersion) -> ManagedModel<AsrManager> {
            ManagedModel(
                id: id, name: name, size: size, detail: detail,
                folder: AsrModels.defaultCacheDirectory(for: version),
                isComplete: { AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: version), version: version) },
                loader: { progress in
                    let models = try await AsrModels.downloadAndLoad(version: version) { p in
                        progress(p.fractionCompleted)
                    }
                    let manager = AsrManager(config: .default)
                    try await manager.loadModels(models)
                    return manager
                })
        }
        models = [
            make("ultra", "Ultra", "~600 MB", "Most accurate. English + 24 European languages.", .ultra),
            make("bark3Clean", "Clean (English)", "~410 MB",
                 "English only. Drops ums, false starts and repeated words by itself.", .bark3Clean),
            make("tdtCtc110m", "Small", "~110 MB", "Small and quick, English. Good on older Macs.", .tdtCtc110m),
        ]
        vocabularyHelper = ManagedModel(
            id: "ctc", name: "Vocabulary helper", size: "~100 MB",
            detail: "Lets Parakeet spell your Dictionary words and names correctly.",
            folder: CtcModels.defaultCacheDirectory(for: .ctc110m),
            isComplete: { CtcModels.modelsExist(at: CtcModels.defaultCacheDirectory(for: .ctc110m)) },
            loader: { progress in
                try await CtcModels.downloadAndLoad(variant: .ctc110m) { p in progress(p.fractionCompleted) }
            })
        // Re-publish child changes so views watching the engine refresh.
        observers = (models.map { $0.objectWillChange } + [vocabularyHelper.objectWillChange])
            .map { $0.sink { [weak self] in self?.objectWillChange.send() } }
    }

    func model(_ id: String) -> ManagedModel<AsrManager> { models.first { $0.id == id } ?? models[0] }
    var selected: ManagedModel<AsrManager> { model(Prefs.string(Prefs.parakeetModel)) }
    var isReady: Bool { selected.isReady }

    /// Loads the selected model and frees any other.
    func prepare() {
        for model in models where model.id != selected.id { model.unload() }
        selected.prepare()
    }

    func transcribe(samples: [Float], language: String?, vocabulary: [VocabularyTerm] = []) async throws -> String {
        guard let manager = selected.handle else { throw EngineError.notReady("Parakeet") }
        var state = try TdtDecoderState(decoderLayers: await manager.decoderLayerCount)
        let hint = language.flatMap(Language.init(rawValue:))
        let result = try await manager.transcribe(samples, decoderState: &state, language: hint)
        var text = result.text

        if !vocabulary.isEmpty {
            if let session = await boostingSession(for: vocabulary),
               let output = await session.rescore(
                   text: text, tokenTimings: result.tokenTimings ?? [], audioSamples: samples),
               output.wasModified {
                text = output.text
            } else if !vocabularyHelper.isReady {
                // First use: fetch the helper in the background; boosting starts next time.
                vocabularyHelper.prepare()
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Rebuilt only when the Dictionary changes.
    private func boostingSession(for terms: [VocabularyTerm]) async -> VocabularyBoostingSession? {
        guard let ctc = vocabularyHelper.handle else { return nil }
        if let session, sessionTerms == terms { return session }
        let context = CustomVocabularyContext(terms: terms.map {
            CustomVocabularyTerm(text: $0.text, aliases: $0.aliases.isEmpty ? nil : $0.aliases)
        })
        // Conservative: replace a word only when the audio clearly favours the
        // Dictionary term, so ordinary words aren't "corrected" into names.
        // Between the library default (too eager on ordinary words) and
        // cbw 0 / 0.7 (rarely fires); tuned on test sentences with names.
        let thresholds = VocabularyBoostingSession.Thresholds(cbw: 2, minSimilarity: 0.6)
        session = try? await VocabularyBoostingSession(vocabulary: context, ctcModels: ctc, thresholds: thresholds)
        sessionTerms = terms
        return session
    }
}

// MARK: - SenseVoice

@MainActor
final class SenseVoiceEngine: ObservableObject {
    let model: ManagedModel<SenseVoiceManager>
    private var observer: Any?

    init() {
        let folder = fluidModels.appendingPathComponent(Repo.senseVoiceSmall.folderName, isDirectory: true)
        model = ManagedModel(
            id: "sensevoice", name: "SenseVoice Small", size: "~470 MB",
            detail: "Chinese, Cantonese, Japanese, Korean, English and 50+ more. Detects the language.",
            folder: folder,
            isComplete: { SenseVoiceModels.modelsExist(at: folder) },
            loader: { progress in
                try await SenseVoiceManager.load { p in progress(p.fractionCompleted) }
            })
        observer = model.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var isReady: Bool { model.isReady }
    func prepare() { model.prepare() }

    func transcribe(samples: [Float]) async throws -> String {
        guard let manager = model.handle else { throw EngineError.notReady("SenseVoice") }
        return try await manager.transcribe(audio: samples).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Live text (streaming)

/// Shows words while you speak, using Parakeet's small streaming model.
/// It only drives the preview; the inserted text still comes from the
/// selected engine once recording stops.
@MainActor
final class LiveTranscriber: ObservableObject {
    let model: ManagedModel<StreamingEouAsrManager>
    @Published private(set) var text = ""
    private var observer: Any?
    private let feed = Feed()
    private var worker: Task<Void, Never>?

    init() {
        let folder = fluidModels.appendingPathComponent(Repo.parakeetEou320.folderName, isDirectory: true)
        model = ManagedModel(
            id: "live", name: "Live preview", size: "~250 MB",
            detail: "Streams English words into the bubble as you talk.",
            folder: folder,
            isComplete: {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent("vocab.json").path)
                    || ((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.contains { $0.hasSuffix(".mlmodelc") } ?? false)
            },
            loader: { progress in
                let manager = StreamingEouAsrManager(chunkSize: .ms320)
                try await manager.loadModels(to: nil, configuration: nil) { p in progress(p.fractionCompleted) }
                return manager
            })
        observer = model.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var isReady: Bool { model.isReady }
    func prepare() { model.prepare() }

    /// Starts a session; feed audio with `append` from any thread.
    func start() {
        stop()
        guard let manager = model.handle else { return }
        text = ""
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .unbounded)
        feed.set(continuation)
        worker = Task { [weak self] in
            await manager.reset()
            await manager.setPartialCallback { partial in
                Task { @MainActor in self?.text = partial.trimmingCharacters(in: .whitespaces) }
            }
            // After a pause the model stops decoding until re-armed; keep going.
            await manager.setEouCallback { _ in
                Task { try? await manager.rearm(keepTranscript: true) }
            }
            for await chunk in stream {
                guard !Task.isCancelled,
                      let buffer = try? AudioFiles.buffer(from: chunk, convertedTo: AudioFiles.workingFormat) else { continue }
                _ = try? await manager.process(audioBuffer: buffer)
            }
        }
    }

    /// Called from the audio thread.
    nonisolated func append(_ samples: [Float]) { feed.yield(samples) }

    func stop() {
        feed.set(nil)
        worker?.cancel()
        worker = nil
        text = ""
    }
}

/// Thread-safe holder for the live session's audio stream.
private final class Feed: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<[Float]>.Continuation?

    func set(_ new: AsyncStream<[Float]>.Continuation?) {
        lock.lock()
        continuation?.finish()
        continuation = new
        lock.unlock()
    }

    func yield(_ samples: [Float]) {
        lock.lock()
        continuation?.yield(samples)
        lock.unlock()
    }
}
