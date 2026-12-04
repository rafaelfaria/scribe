import Foundation
import llama

/// The built-in AI cleanup model: Qwen 2.5 1.5B Instruct (Apache-2.0),
/// quantised to ~1 GB, run with llama.cpp on this Mac. No server, no account.
@MainActor
final class LocalLLM: ObservableObject {
    static let shared = LocalLLM()

    static let fileName = "qwen2.5-1.5b-instruct-q4_k_m.gguf"
    static let downloadURL = URL(string:
        "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf")!

    let model: ManagedModel<LlamaRunner>
    private var observer: Any?

    private init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scribe/Models/llm", isDirectory: true)
        let file = folder.appendingPathComponent(Self.fileName)
        model = ManagedModel(
            id: "qwen", name: "Qwen 2.5 1.5B", size: "~1 GB",
            detail: "A small language model that tidies punctuation and wording on this Mac.",
            folder: folder,
            isComplete: { FileManager.default.fileExists(atPath: file.path) },
            loader: { progress in
                if !FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try await Downloader.download(Self.downloadURL, to: file, progress: progress)
                }
                progress(1)
                return try await LlamaRunner(path: file.path)
            })
        observer = model.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var isReady: Bool { model.isReady }
    func prepare() { model.prepare() }

    func complete(system: String, user: String) async throws -> String {
        guard let runner = model.handle else { throw EngineError.notReady("The built-in AI model") }
        return try await runner.complete(system: system, user: user)
    }
}

/// Owns one llama.cpp model and context. Calls are serialised by the actor.
actor LlamaRunner {
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer

    init(path: String) throws {
        llama_backend_init()
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = 99  // everything on Metal
        guard let model = llama_model_load_from_file(path, modelParams) else {
            throw EngineError.server("Couldn't load the AI model file.")
        }
        var contextParams = llama_context_default_params()
        contextParams.n_ctx = 4096
        contextParams.n_batch = 4096
        guard let context = llama_init_from_model(model, contextParams) else {
            llama_model_free(model)
            throw EngineError.server("Couldn't start the AI model.")
        }
        self.model = model
        self.context = context
        self.vocab = llama_model_get_vocab(model)
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    /// Greedy generation with Qwen's chat format.
    func complete(system: String, user: String) throws -> String {
        let prompt = "<|im_start|>system\n\(system)<|im_end|>\n<|im_start|>user\n\(user)<|im_end|>\n<|im_start|>assistant\n"
        var tokens = tokenize(prompt)
        guard !tokens.isEmpty, tokens.count < 3500 else { throw EngineError.server("Text too long for the AI model.") }

        llama_memory_clear(llama_get_memory(context), true)
        let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
        defer { llama_sampler_free(sampler) }
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())

        guard decode(&tokens) == 0 else { throw EngineError.server("The AI model failed to read the text.") }

        // A cleanup is about as long as its input; stop well past that.
        let limit = min(1024, tokens.count + 64)
        var output = [CChar]()
        for _ in 0..<limit {
            var next = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, next) { break }
            output.append(contentsOf: piece(next))
            if decode(&next) != 0 { break }
        }
        output.append(0)
        return String(cString: output).replacingOccurrences(of: "<|im_end|>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tokenize(_ text: String) -> [llama_token] {
        let utf8Count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(utf8Count) + 8)
        let count = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), true, true)
        return count > 0 ? Array(tokens.prefix(Int(count))) : []
    }

    private func decode(_ tokens: inout [llama_token]) -> Int32 {
        tokens.withUnsafeMutableBufferPointer { buffer in
            llama_decode(context, llama_batch_get_one(buffer.baseAddress, Int32(buffer.count)))
        }
    }

    private func decode(_ token: inout llama_token) -> Int32 {
        llama_decode(context, llama_batch_get_one(&token, 1))
    }

    private func piece(_ token: llama_token) -> [CChar] {
        var buffer = [CChar](repeating: 0, count: 64)
        let n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        return n > 0 ? Array(buffer.prefix(Int(n))) : []
    }
}

/// File download with progress, written straight to disk.
enum Downloader {
    static func download(_ url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let delegate = ProgressDelegate(progress: progress)
        let (temp, response) = try await URLSession.shared.download(from: url, delegate: delegate)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw EngineError.server("Download failed (HTTP \(http.statusCode)).")
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temp, to: destination)
    }

    private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let progress: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?

        init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.progress.observe(\.fractionCompleted) { [progress] p, _ in
                // Keep below 1 until the file is in place.
                progress(min(p.fractionCompleted, 0.99))
            }
        }
    }
}
