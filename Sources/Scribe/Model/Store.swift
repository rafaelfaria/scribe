import AppKit
import Foundation

// MARK: - History

struct HistoryItem: Codable, Identifiable, Hashable {
    enum Source: String, Codable { case dictation, file }
    enum Status: String, Codable { case done, failed }

    var id = UUID()
    var date = Date()
    var text: String
    var raw: String
    var app: String?
    var bundleID: String?
    var duration: TimeInterval
    var words: Int
    var engine: String?
    var source: Source = .dictation
    var status: Status = .done
    var error: String?
    /// File name inside the store's Audio folder, when the recording was kept.
    var audioFile: String?
    /// Original name of an imported file.
    var fileName: String?

    init(text: String, raw: String, app: String? = nil, bundleID: String? = nil,
         duration: TimeInterval, engine: String? = nil, source: Source = .dictation,
         status: Status = .done, error: String? = nil, audioFile: String? = nil, fileName: String? = nil) {
        self.text = text
        self.raw = raw
        self.app = app
        self.bundleID = bundleID
        self.duration = duration
        self.words = HistoryItem.countWords(text)
        self.engine = engine
        self.source = source
        self.status = status
        self.error = error
        self.audioFile = audioFile
        self.fileName = fileName
    }

    static func countWords(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    // Decoded by hand so history written by older versions (missing newer
    // fields) still loads instead of failing as a whole.
    private enum CodingKeys: String, CodingKey {
        case id, date, text, raw, app, bundleID, duration, words, engine, source, status, error, audioFile, fileName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        raw = try c.decodeIfPresent(String.self, forKey: .raw) ?? text
        app = try c.decodeIfPresent(String.self, forKey: .app)
        bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        words = try c.decodeIfPresent(Int.self, forKey: .words) ?? HistoryItem.countWords(text)
        engine = try c.decodeIfPresent(String.self, forKey: .engine)
        source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .dictation
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .done
        error = try c.decodeIfPresent(String.self, forKey: .error)
        audioFile = try c.decodeIfPresent(String.self, forKey: .audioFile)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
    }
}

// MARK: - Dictionary

struct DictionaryEntry: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        /// A name or term the recogniser should know.
        case word
        /// Misheard variants that should always become `phrase`.
        case correction
        /// A short spoken phrase that expands into longer text.
        case snippet
        /// A spoken instruction that inserts formatting, e.g. "new line".
        case command
        var id: String { rawValue }

        var label: String {
            switch self {
            case .word: "Words"
            case .correction: "Corrections"
            case .snippet: "Snippets"
            case .command: "Commands"
            }
        }

        var help: String {
            switch self {
            case .word: "Names and jargon you say often, so Parakeet, Whisper and Apple Speech spell them right."
            case .correction: "When the model mishears something, list what it wrote and the right spelling."
            case .snippet: "Say a short phrase and get longer text, like your email or a sign-off."
            case .command: "Spoken instructions like “new line”. Use \\n for a line break."
            }
        }

        var symbol: String {
            switch self {
            case .word: "character.book.closed"
            case .correction: "arrow.triangle.2.circlepath"
            case .snippet: "text.badge.plus"
            case .command: "return"
            }
        }
    }

    var id = UUID()
    var kind: Kind = .word
    /// Word: the spelling. Correction: the right spelling. Snippet/command: the spoken trigger.
    var phrase: String
    /// Correction only: what the model writes instead (or regex patterns).
    var variants: [String] = []
    /// Snippet/command only: what to insert.
    var replacement: String = ""
    var isRegex = false

    init(kind: Kind, phrase: String, variants: [String] = [], replacement: String = "", isRegex: Bool = false) {
        self.kind = kind
        self.phrase = phrase
        self.variants = variants
        self.replacement = replacement
        self.isRegex = isRegex
    }

    private enum CodingKeys: String, CodingKey { case id, kind, phrase, variants, replacement, isRegex }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        phrase = try c.decodeIfPresent(String.self, forKey: .phrase) ?? ""
        variants = try c.decodeIfPresent([String].self, forKey: .variants) ?? []
        replacement = try c.decodeIfPresent(String.self, forKey: .replacement) ?? ""
        isRegex = try c.decodeIfPresent(Bool.self, forKey: .isRegex) ?? false
        // Entries from before kinds existed: a replacement meant "snippet".
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? (replacement.isEmpty ? .word : .snippet)
    }

    static let defaultCommands: [DictionaryEntry] = [
        .init(kind: .command, phrase: "new line", replacement: "\\n"),
        .init(kind: .command, phrase: "new paragraph", replacement: "\\n\\n"),
    ]
}

// MARK: - Per-app style

struct AppRule: Codable, Identifiable, Hashable {
    var id = UUID()
    var bundleID: String
    var appName: String
    var insertMode: InsertMode = .paste
    /// nil follows the global setting.
    var aiFormatting: Bool?
    /// Extra instructions for the AI pass in this app.
    var instructions: String = ""
    /// nil uses the default engine.
    var engine: EngineKind?
}

// MARK: - Store

/// History, dictionary and app rules live as JSON in Application Support;
/// recordings are WAV files next to them.
@MainActor
final class Store: ObservableObject {
    @Published var history: [HistoryItem] = [] { didSet { save(history, to: "history.json") } }
    @Published var dictionary: [DictionaryEntry] = [] { didSet { save(dictionary, to: "dictionary.json") } }
    @Published var appRules: [AppRule] = [] { didSet { save(appRules, to: "apprules.json") } }

    let directory: URL
    let audioDirectory: URL

    init() {
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scribe", isDirectory: true)
        audioDirectory = directory.appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        history = load("history.json") ?? []
        dictionary = load("dictionary.json") ?? []
        // Add the built-in commands once, including for dictionaries saved
        // before commands existed; deleting them later sticks.
        if !UserDefaults.standard.bool(forKey: "seededCommands") {
            dictionary += DictionaryEntry.defaultCommands
            UserDefaults.standard.set(true, forKey: "seededCommands")
        }
        appRules = load("apprules.json") ?? []
    }

    // MARK: Stats

    var dictations: [HistoryItem] { history.filter { $0.status == .done } }
    var totalWords: Int { dictations.reduce(0) { $0 + $1.words } }

    var wordsThisWeek: Int {
        let start = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        return dictations.filter { $0.date >= start }.reduce(0) { $0 + $1.words }
    }

    var averageWPM: Int {
        let spoken = dictations.filter { $0.source == .dictation }
        let seconds = spoken.reduce(0) { $0 + $1.duration }
        guard seconds > 1 else { return 0 }
        return Int(Double(spoken.reduce(0) { $0 + $1.words }) / (seconds / 60))
    }

    /// Minutes saved against typing at 40 wpm.
    var minutesSaved: Int {
        let spoken = dictations.filter { $0.source == .dictation }
        let typing = Double(spoken.reduce(0) { $0 + $1.words }) / 40
        let speaking = spoken.reduce(0) { $0 + $1.duration } / 60
        return max(0, Int(typing - speaking))
    }

    var dayStreak: Int {
        let days = Set(dictations.map { Calendar.current.startOfDay(for: $0.date) })
        var day = Calendar.current.startOfDay(for: Date())
        if !days.contains(day) { day = Calendar.current.date(byAdding: .day, value: -1, to: day)! }
        var streak = 0
        while days.contains(day) {
            streak += 1
            day = Calendar.current.date(byAdding: .day, value: -1, to: day)!
        }
        return streak
    }

    // MARK: Dictionary views

    var vocabulary: [String] {
        dictionary.filter { $0.kind == .word || $0.kind == .correction }.map(\.phrase).filter { !$0.isEmpty }
    }

    /// Dictionary words and corrections for Parakeet's vocabulary boosting.
    var vocabularyTerms: [VocabularyTerm] {
        dictionary.compactMap { entry in
            let text = entry.phrase.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            switch entry.kind {
            case .word: return VocabularyTerm(text: text, aliases: [])
            case .correction:
                return VocabularyTerm(text: text, aliases: entry.isRegex ? [] : entry.variants)
            case .snippet, .command: return nil
            }
        }
    }

    func rule(for bundleID: String?) -> AppRule? {
        guard let bundleID else { return nil }
        return appRules.first { $0.bundleID == bundleID }
    }

    // MARK: History edits

    func update(_ item: HistoryItem) {
        guard let index = history.firstIndex(where: { $0.id == item.id }) else { return }
        history[index] = item
    }

    func delete(_ ids: Set<HistoryItem.ID>) {
        for item in history where ids.contains(item.id) { removeAudio(of: item) }
        history.removeAll { ids.contains($0.id) }
    }

    func deleteAll() {
        history.forEach(removeAudio)
        history.removeAll()
    }

    func audioURL(for item: HistoryItem) -> URL? {
        guard let name = item.audioFile else { return nil }
        let url = audioDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func removeAudio(of item: HistoryItem) {
        if let url = audioURL(for: item) { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Persistence

    private func load<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, to name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}

// MARK: - Keychain (API keys)

enum Keychain {
    private static let service = "com.rafaelcardoso.scribe"

    static func get(_ account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func set(_ value: String, for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}
