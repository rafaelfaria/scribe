import Foundation
import WhisperKit

/// Local Whisper through WhisperKit (Core ML). Models are downloaded into
/// Application Support; one model is loaded at a time and kept in memory.
@MainActor
final class WhisperEngine: ObservableObject {
    enum Status: Equatable {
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

    @Published private(set) var status: Status = .idle
    @Published private(set) var loadedModel: String?
    /// The model currently being downloaded or loaded.
    @Published private(set) var activeModel: String?
    @Published private(set) var downloaded: Set<String> = []

    private var kit: WhisperKit?
    private var task: Task<Void, Never>?

    var isReady: Bool { status == .ready && kit != nil }

    let baseDirectory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Scribe/Models", isDirectory: true)

    private func folder(for model: String) -> URL {
        baseDirectory.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(model)", isDirectory: true)
    }

    init() { refreshDownloaded() }

    func refreshDownloaded() {
        downloaded = Set(WhisperModel.all.map(\.id).filter { model in
            let encoder = folder(for: model).appendingPathComponent("AudioEncoder.mlmodelc")
            return FileManager.default.fileExists(atPath: encoder.path)
        })
    }

    /// Downloads (if needed) and loads `model`, replacing any loaded model.
    func prepare(model: String) {
        if loadedModel == model, kit != nil { return }
        if activeModel == model, task != nil { return }
        task?.cancel()
        activeModel = model
        task = Task { await load(model) }
    }

    private func load(_ model: String) async {
        do {
            try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
            if kit != nil {
                await kit?.unloadModels()
                kit = nil
                loadedModel = nil
            }
            status = .downloading(downloaded.contains(model) ? 1 : 0)
            let folder = try await WhisperKit.download(variant: model, downloadBase: baseDirectory) { progress in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = self.status, self.activeModel == model else { return }
                    self.status = .downloading(progress.fractionCompleted)
                }
            }
            try Task.checkCancellation()
            refreshDownloaded()
            status = .loading
            let kit = try await WhisperKit(WhisperKitConfig(
                downloadBase: baseDirectory, modelFolder: folder.path, verbose: false,
                logLevel: .error, prewarm: false, load: true, download: false))
            try Task.checkCancellation()
            self.kit = kit
            loadedModel = model
            status = .ready
        } catch is CancellationError {
            // A newer prepare() replaced this one.
        } catch {
            status = .failed(error.localizedDescription)
        }
        if activeModel == model { activeModel = nil; task = nil }
    }

    func delete(model: String) {
        if loadedModel == model {
            task?.cancel()
            Task { await kit?.unloadModels(); kit = nil }
            loadedModel = nil
            status = .idle
        }
        try? FileManager.default.removeItem(at: folder(for: model))
        refreshDownloaded()
    }

    /// `language` is an ISO code ("en", "pt") or nil to auto-detect.
    func transcribe(samples: [Float], language: String?, vocabulary: [String]) async throws -> String {
        guard let kit else { throw EngineError.notReady("Whisper") }

        var options = DecodingOptions(
            language: language,
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: true)
        // Whisper has no vocabulary list; a prompt of the terms biases spelling.
        if !vocabulary.isEmpty, let tokenizer = kit.tokenizer {
            let tokens = tokenizer.encode(text: " " + vocabulary.joined(separator: ", "))
                .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            options.promptTokens = Array(tokens.suffix(200))
        }

        let results: [TranscriptionResult] = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        return results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum EngineError: LocalizedError {
    case notReady(String)
    case unsupportedLocale(String)
    case noAudioFormat
    case conversionFailed
    case server(String)
    case missingSettings(String)

    var errorDescription: String? {
        switch self {
        case .notReady(let name): "\(name) isn't ready yet."
        case .unsupportedLocale(let id): "Apple Speech doesn't support \(id)."
        case .noAudioFormat: "No compatible audio format for the speech model."
        case .conversionFailed: "Couldn't prepare the recording for transcription."
        case .server(let message): message
        case .missingSettings(let what): what
        }
    }
}
