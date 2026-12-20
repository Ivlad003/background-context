import Foundation

struct TermEntry: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var enabled = false
    var name = ""
    var ukrainian = ""
    var english = ""
    var explanation = ""
    var related = ""
}

enum Terminology {
    static let examples = [
        TermEntry(enabled: true, name: "TabHelm", ukrainian: "Таб Хелм, Таб Хельм, Табхелм",
                  english: "Tab Helm, Tab-Helm", explanation: "Власний проєкт для роботи з агентами у браузері.",
                  related: "ACP, MCP"),
        TermEntry(enabled: true, name: "MCP", ukrainian: "ем сі пі, ем-сі-пі", english: "M C P, Model Context Protocol",
                  explanation: "Протокол для підключення інструментів і джерел до мовних моделей.",
                  related: "Model Context Protocol")
    ]

    private struct Portable: Codable {
        let name: String
        let ukrainian, english, explanation, related: String?
    }
    enum FormatError: LocalizedError {
        case size, invalid
        var errorDescription: String? {
            switch self {
            case .size: return "Словник має містити до 250 записів і займати до 256 КБ."
            case .invalid: return "Перевірте JSON, назви, довжину полів і відсутність службових символів."
            }
        }
    }

    static func decode(_ data: Data) throws -> [TermEntry] {
        guard data.count <= 262_144 else { throw FormatError.size }
        guard let glossary = try? JSONDecoder().decode([Portable].self, from: data) else { throw FormatError.invalid }
        guard glossary.count <= 250 else { throw FormatError.size }
        // Never trust an imported identifier or enablement decision.
        return try glossary.map { item in
            let entry = TermEntry(name: item.name.trimmingCharacters(in: .whitespacesAndNewlines),
                                  ukrainian: item.ukrainian ?? "", english: item.english ?? "",
                                  explanation: item.explanation ?? "", related: item.related ?? "")
            try validate(entry)
            return entry
        }
    }

    static func encode(_ entries: [TermEntry]) throws -> Data {
        guard entries.count <= 250 else { throw FormatError.size }
        let records = try entries.map { entry in
            try validate(entry)
            return Portable(name: entry.name.trimmingCharacters(in: .whitespacesAndNewlines),
                            ukrainian: entry.ukrainian, english: entry.english,
                            explanation: entry.explanation, related: entry.related)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(records)
        guard data.count <= 262_144 else { throw FormatError.size }
        return data
    }

    private static func validate(_ item: TermEntry) throws {
        let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120, !name.contains(where: \.isNewline),
              name.contains(where: { $0.isLetter || $0.isNumber }), item.explanation.count <= 1000 else {
            throw FormatError.invalid
        }
        for field in [item.ukrainian, item.english, item.related] {
            let parts = split(field)
            guard field.count <= 1024, parts.count <= 24,
                  parts.allSatisfy({ $0.count <= 120 && $0.contains(where: { $0.isLetter || $0.isNumber }) })
            else { throw FormatError.invalid }
        }
        for field in [item.name, item.ukrainian, item.english, item.related, item.explanation] {
            guard !field.unicodeScalars.contains(where: {
                ![9, 10, 13].contains($0.value) && CharacterSet.controlCharacters.contains($0)
            }) else { throw FormatError.invalid }
        }
    }

    private static func split(_ field: String) -> [String] {
        field.split { $0.isNewline || $0 == "," }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func normalize(_ text: String, terms: [TermEntry]) -> String {
        analyze(text, terms: terms).text
    }

    static func explanations(_ text: String, terms: [TermEntry]) -> String {
        analyze(text, terms: terms).matched.compactMap { item in
            let detail = item.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? nil : item.name + " — " + detail
        }.joined(separator: "\n")
    }

    struct Analysis {
        var text: String
        var matched = [TermEntry]()
        var privateMatch = false
        var expansion: [String] { matched.flatMap { split($0.related) } }
    }

    // Match source text exactly once. Alias priority is longest first, then the caller's
    // profile order. The replacement text is never fed back into the matcher.
    static func analyze(_ text: String, terms: [TermEntry]) -> Analysis {
        var result = Analysis(text: text)
        guard !text.isEmpty, terms.contains(where: \.enabled) else { return result }
        guard text.utf8.count <= 262_144, terms.count <= 1000 else {
            result.privateMatch = true
            return result
        }
        var owner = [String: Int]()
        var canonical = Set<String>()
        var aliases = [String]()
        for (index, item) in terms.enumerated() where item.enabled {
            guard (try? validate(item)) != nil else { result.privateMatch = true; continue }
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard canonical.insert(key(name)).inserted else { continue }
            for form in [name] + split(item.ukrainian) + split(item.english) {
                let normalized = key(form)
                if owner[normalized] == nil {
                    owner[normalized] = index
                    aliases.append(normalized)
                }
            }
        }
        guard !aliases.isEmpty else { return result }
        let choices = aliases.sorted { $0.utf16.count > $1.utf16.count }.map { form in
            form.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
                .joined(separator: #"[\x20\t]+"#)
        }.joined(separator: "|")
        let word = #"[\p{L}\p{M}\p{N}_]"#
        let pattern = "(?<!\(word))(?:\(choices))(?!\(word))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            result.privateMatch = true
            return result
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let protectedSpans else { result.privateMatch = true; return result }
        let protected = protectedSpans.matches(in: text, range: range)
        var nextSpan = 0
        var seen = Set<Int>()
        var cursor = text.startIndex
        var output = ""
        for token in regex.matches(in: text, range: range) {
            // Even quoted or cited names must not trigger public queries.
            result.privateMatch = true
            while nextSpan < protected.count, NSMaxRange(protected[nextSpan].range) <= token.range.location {
                nextSpan += 1
            }
            if nextSpan < protected.count, protected[nextSpan].range.location < NSMaxRange(token.range) { continue }
            guard let slice = Range(token.range, in: text), let index = owner[key(String(text[slice]))] else { continue }
            let entry = terms[index]
            output += text[cursor..<slice.lowerBound]
            output += entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            cursor = slice.upperBound
            if seen.insert(index).inserted { result.matched.append(entry) }
        }
        output += text[cursor...]
        result.text = output
        return result
    }

    private static func key(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // Keep source evidence verbatim, including multiline quotes and unclosed code fences.
    private static let protectedSpans = try? NSRegularExpression(pattern: #"""
    (?imsx)
      ``` .*? (?: ``` | \z )
    | ~~~ .*? (?: ~~~ | \z )
    | `` .*? (?: `` | \z )
    | ` .*? (?: ` | \z )
    | <(code|pre|blockquote)\b[^>]*> .*? (?: </\1> | \z )
    | ^[\x20\t]* (?: > | // | (?:sources?|citation|цитата|джерел[оа]) [\x20\t]* : ) [^\r\n]*
    | ^(?:\t|[\x20]{4}) [^\r\n]*
    | ^[\x20\t]* (?: let|var|func|function|const|class|struct|import|def|return|export ) [\x20\t]+ [^\r\n]*
    | « .*? (?: » | \z ) | “ .*? (?: ” | \z ) | „ .*? (?: “ | ” | \z ) | ‘ .*? (?: ’ | \z )
    | " (?: [^"\\] | \\ . )* (?: " | \z )
    | (?<![\p{L}\p{N}]) ' (?: [^'\\] | \\ . )* (?: ' (?![\p{L}\p{N}]) | \z )
    | \[ [^\]]* \] (?: \( [^)]* \) )? | 【 [^】]* 】
    | (?:[a-z][a-z0-9+.\-]*:// | www\. | mailto:) [^\s<>"«»]+
    | [\w+.\-]+ @ [\w.\-]+
    | (?: [\w\-]+ \. )+ [a-z]{2,} (?: /[^\s]* )?
    | (?: \.{0,2}/ | ~/ ) [^\s]+
    """#)
}
