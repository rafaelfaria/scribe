import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Optional language-model pass that tidies a transcript. Any failure or
/// suspicious output returns nil, and the caller keeps the text as spoken.
enum AIFormatter {
    struct Config {
        var provider: AIProvider
        var instructions: String
        var serverURL: String = ""
        var model: String = ""
    }

    static let keychainAccount = "ai-formatting"

    static var appleAvailable: Bool {
        #if canImport(FoundationModels)
        if case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }

    static func format(_ text: String, config: Config) async -> String? {
        guard text.count > 12 else { return nil }
        let output: String?
        switch config.provider {
        case .off: return nil
        case .builtIn:
            output = (try? await LocalLLM.shared.complete(system: config.instructions, user: userMessage(text)))
                .map(strippingTags)
        case .apple: output = await viaApple(text, config.instructions)
        case .server: output = try? await viaServer(text, config)
        }
        guard let output else { return nil }
        let result = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return isPlausible(result, original: text, instructions: config.instructions) ? result : nil
    }

    /// Throws with a readable reason; used by the "Test" button in Settings.
    static func test(config: Config) async throws -> String {
        let sample = "um so i think we should uh meet on tuesday at like three pm"
        switch config.provider {
        case .off: return sample
        case .builtIn:
            return strippingTags(try await LocalLLM.shared.complete(system: config.instructions, user: userMessage(sample)))
        case .apple:
            guard let out = await viaApple(sample, config.instructions) else {
                throw EngineError.notReady("Apple Intelligence")
            }
            return out
        case .server: return try await viaServer(sample, config)
        }
    }

    /// Rejects answers instead of cleanups: a big length change, echoed
    /// instructions, or words the speaker never said ("Sure, I can…").
    static func isPlausible(_ result: String, original: String, instructions: String) -> Bool {
        guard !result.isEmpty else { return false }
        let ratio = Double(result.count) / Double(original.count)
        guard (0.45...1.5).contains(ratio) else { return false }
        let probe = String(instructions.prefix(40)).lowercased()
        if !probe.isEmpty, result.lowercased().contains(probe) { return false }

        func words(_ s: String) -> [String] {
            s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        }
        let spoken = Set(words(original))
        let written = words(result)
        guard !written.isEmpty else { return false }
        // Numbers may be rewritten as digits ("three" → "3"); don't count those.
        let added = written.filter { !spoken.contains($0) && !$0.allSatisfy(\.isNumber) }
        return Double(added.count) / Double(written.count) <= 0.15
    }

    /// Frames the transcript so small models treat it as text to edit,
    /// not as a message to answer.
    static func userMessage(_ text: String) -> String {
        "Clean up this dictated text. Output only the cleaned text.\n\n<text>\n\(text)\n</text>"
    }

    static func strippingTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<text>", with: "").replacingOccurrences(of: "</text>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func viaApple(_ text: String, _ instructions: String) async -> String? {
        #if canImport(FoundationModels)
        guard appleAvailable else { return nil }
        let session = LanguageModelSession(instructions: instructions)
        return try? await session.respond(to: text).content
        #else
        return nil
        #endif
    }

    private static func viaServer(_ text: String, _ config: Config) async throws -> String {
        let base = config.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/chat/completions"), !base.isEmpty, !config.model.isEmpty else {
            throw EngineError.missingSettings("Set the AI server address and model.")
        }
        struct Message: Codable { let role: String; let content: String }
        struct Body: Encodable { let model: String; let messages: [Message]; let temperature: Double; let stream: Bool }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = Keychain.get(keychainAccount)
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(Body(
            model: config.model,
            messages: [.init(role: "system", content: config.instructions), .init(role: "user", content: text)],
            temperature: 0, stream: false))
        let (data, response) = try await URLSession.shared.data(for: request)
        try RemoteEngine.check(response, data)
        struct Reply: Decodable { struct Choice: Decodable { let message: Message }; let choices: [Choice] }
        guard let content = try JSONDecoder().decode(Reply.self, from: data).choices.first?.message.content else {
            throw EngineError.server("The server returned no text.")
        }
        return content
    }
}
