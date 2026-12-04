import Foundation

/// Any server that implements OpenAI's `POST /audio/transcriptions`
/// (OpenAI, Groq, a local speaches/LiteLLM box…).
enum RemoteEngine {
    struct Preset: Identifiable {
        let name: String
        let url: String
        let model: String
        var id: String { name }
    }

    static let presets: [Preset] = [
        Preset(name: "Groq", url: "https://api.groq.com/openai/v1", model: "whisper-large-v3-turbo"),
        Preset(name: "OpenAI", url: "https://api.openai.com/v1", model: "gpt-4o-transcribe"),
        Preset(name: "Local server", url: "http://localhost:8000/v1", model: "Systran/faster-whisper-large-v3"),
    ]

    static let keychainAccount = "remote-transcription"

    static func transcribe(samples: [Float], language: String?, vocabulary: [String]) async throws -> String {
        let base = Prefs.string(Prefs.remoteURL).trimmingCharacters(in: .whitespaces)
        let model = Prefs.string(Prefs.remoteModel).trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/audio/transcriptions"),
              !base.isEmpty, !model.isEmpty
        else { throw EngineError.missingSettings("Set the server address and model in Settings → Transcription.") }

        var form = MultipartForm()
        form.addFile(name: "file", filename: "dictation.wav", mimeType: "audio/wav", data: AudioFiles.wavData(samples))
        form.addField(name: "model", value: model)
        form.addField(name: "response_format", value: "json")
        if let language { form.addField(name: "language", value: language) }
        if !vocabulary.isEmpty { form.addField(name: "prompt", value: vocabulary.joined(separator: ", ")) }

        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        let key = Keychain.get(keychainAccount)
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = form.body

        // One retry for network hiccups; server errors are reported as-is.
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code != .cancelled {
            (data, response) = try await URLSession.shared.data(for: request)
        }
        try check(response, data)
        struct Reply: Decodable { let text: String }
        return try JSONDecoder().decode(Reply.self, from: data).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Lists model ids from `GET /models`, used by the connection test.
    static func listModels(base: String, key: String) async throws -> [String] {
        guard let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/models") else {
            throw EngineError.missingSettings("That server address isn't valid.")
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response, data)
        struct Reply: Decodable { struct Model: Decodable { let id: String }; let data: [Model] }
        return try JSONDecoder().decode(Reply.self, from: data).data.map(\.id).sorted()
    }

    static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        struct ErrorReply: Decodable { struct Detail: Decodable { let message: String }; let error: Detail }
        let message = (try? JSONDecoder().decode(ErrorReply.self, from: data))?.error.message
            ?? String(decoding: data.prefix(200), as: UTF8.self)
        throw EngineError.server("Server error \(http.statusCode): \(message)")
    }
}

struct MultipartForm {
    let boundary = "scribe-\(UUID().uuidString)"
    private var parts = Data()

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }
    var body: Data { parts + Data("--\(boundary)--\r\n".utf8) }

    mutating func addField(name: String, value: String) {
        parts.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
    }

    mutating func addFile(name: String, filename: String, mimeType: String, data: Data) {
        parts.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
        parts.append("Content-Type: \(mimeType)\r\n\r\n")
        parts.append(data)
        parts.append("\r\n")
    }
}

private extension Data {
    mutating func append(_ string: String) { append(Data(string.utf8)) }
}
