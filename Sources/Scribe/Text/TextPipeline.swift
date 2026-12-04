import Foundation

/// Turns a raw transcript into the text that gets inserted:
/// corrections → filler removal → spoken commands → AI formatting → snippets → tidy.
/// Snippets run after the AI pass so the model can't reword them.
enum TextPipeline {
    struct Options {
        var removeFillers = true
        var spokenCommands = true
        var ai: AIFormatter.Config?
        var dictionary: [DictionaryEntry] = []
    }

    static func process(_ raw: String, options: Options) async -> String {
        var text = applyCorrections(raw, options.dictionary)
        if options.removeFillers { text = stripFillers(text) }
        if options.spokenCommands { text = applyCommands(text, options.dictionary) }
        if let ai = options.ai, let formatted = await AIFormatter.format(text, config: ai) { text = formatted }
        text = applySnippets(text, options.dictionary)
        return tidy(text)
    }

    /// Everything except AI, for the dictionary's live preview.
    static func preview(_ raw: String, dictionary: [DictionaryEntry]) -> String {
        var text = applyCorrections(raw, dictionary)
        text = stripFillers(text)
        text = applyCommands(text, dictionary)
        return tidy(applySnippets(text, dictionary))
    }

    /// Removes a trailing stop phrase ("…, over and out.") from a transcript.
    static func removingStopPhrase(_ text: String, phrase: String) -> String {
        let phrase = phrase.trimmingCharacters(in: .whitespaces)
        guard !phrase.isEmpty else { return text }
        return replace("[\\s,.;:!?]*" + wordPattern(phrase) + "[\\s.,!?]*$", in: text, with: "")
    }

    /// True when `text` (e.g. the live preview) ends with the stop phrase.
    static func endsWithStopPhrase(_ text: String, phrase: String) -> Bool {
        let phrase = phrase.trimmingCharacters(in: .whitespaces)
        guard !phrase.isEmpty else { return false }
        let pattern = wordPattern(phrase) + "[\\s.,!?]*$"
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Steps

    static func applyCorrections(_ text: String, _ dictionary: [DictionaryEntry]) -> String {
        var out = text
        for entry in dictionary where entry.kind == .correction && !entry.phrase.isEmpty {
            for variant in entry.variants where !variant.isEmpty {
                let pattern = entry.isRegex ? variant : wordPattern(variant)
                out = replace(pattern, in: out, with: NSRegularExpression.escapedTemplate(for: entry.phrase))
            }
        }
        return out
    }

    static func stripFillers(_ text: String) -> String {
        replace("(?<![\\p{L}])(um+|uh+|ah+|er+|erm+|uhm+|hmm+|mm+)(?![\\p{L}])[,.]?\\s*", in: text, with: "")
    }

    static func applyCommands(_ text: String, _ dictionary: [DictionaryEntry]) -> String {
        var out = text
        for entry in dictionary where entry.kind == .command && !entry.phrase.isEmpty {
            // Commands swallow the punctuation and spaces the model put around them.
            let pattern = "[\\s,.;:]*" + wordPattern(entry.phrase) + "[\\s,.;:]*"
            let insert = unescape(entry.replacement)
            out = replace(pattern, in: out, with: NSRegularExpression.escapedTemplate(for: insert))
        }
        return out
    }

    static func applySnippets(_ text: String, _ dictionary: [DictionaryEntry]) -> String {
        var out = text
        // Longest trigger first, so "my work email" wins over "my email".
        let snippets = dictionary.filter { $0.kind == .snippet && !$0.phrase.isEmpty }
            .sorted { $0.phrase.count > $1.phrase.count }
        for entry in snippets {
            let pattern = wordPattern(entry.phrase) + "[.!]?"
            out = replace(pattern, in: out, with: NSRegularExpression.escapedTemplate(for: unescape(entry.replacement)))
        }
        return out
    }

    static func tidy(_ text: String) -> String {
        var out = replace("[ \\t]{2,}", in: text, with: " ")
        out = replace("[ \\t]+([,.;:!?])", in: out, with: "$1")
        out = replace("[ \\t]*\\n[ \\t]*", in: out, with: "\n")
        out = out.trimmingCharacters(in: .whitespaces)
        // Capitalise the first letter and any letter after . ! ? or a line
        // break — removing a filler like "Ah," can leave a lower-case start.
        var result = ""
        var capitalizeNext = true
        for ch in out {
            if capitalizeNext, ch.isLetter {
                result += ch.uppercased()
                capitalizeNext = false
            } else {
                result.append(ch)
                if ".!?\n".contains(ch) { capitalizeNext = true }
                else if !ch.isWhitespace { capitalizeNext = false }
            }
        }
        return result
    }

    // MARK: Helpers

    /// Matches `phrase` as whole words, case-insensitively, tolerating
    /// different spacing or hyphens between its words.
    static func wordPattern(_ phrase: String) -> String {
        let words = phrase.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
        return "(?<![\\p{L}\\p{N}])" + words.joined(separator: "[\\s-]+") + "(?![\\p{L}\\p{N}])"
    }

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\t", with: "\t")
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
