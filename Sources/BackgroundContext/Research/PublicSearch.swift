import Foundation

struct PublicPhrase: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var trigger = ""
    var query = ""
    var enabled = false

    static let presets: [PublicPhrase] = PublicTopic.allCases.enumerated().map { index, topic in
        PublicPhrase(id: UUID(uuidString: String(format: "C8699B25-1040-4870-A72D-%012d", index + 1))!,
                     trigger: topic.phrases[0], query: topic.rawValue, enabled: true)
    }
}

/// Only a validated public constant, never the initiating message or the local trigger.
struct PublicTopic: Hashable, Sendable, CaseIterable {
    let rawValue: String
    fileprivate let phrases: [String]
    fileprivate init(_ query: String, _ triggers: [String] = []) {
        rawValue = query
        phrases = triggers
    }

    static let swiftConcurrency = PublicTopic("swift structured concurrency async await",
                                             ["Swift concurrency", "конкурентність у swift", "async await swift"])
    static let swiftState = PublicTopic("SwiftUI state binding update view", ["SwiftUI state","SwiftUI binding","стан у swiftui"])
    static let jsLoop = PublicTopic("JavaScript event loop promise microtask",
                                   ["JavaScript event loop","event loop в javascript","цикл подій javascript"])
    static let gitRebase = PublicTopic("git rebase merge difference", ["Git rebase","git merge vs rebase","git rebase і merge"])
    static let httpCaching = PublicTopic("HTTP caching cache-control etag", ["HTTP caching","http cache control","кешування http"])
    static let cors = PublicTopic("cross origin resource sharing CORS preflight", ["CORS","cors preflight"])
    static let sqlIndex = PublicTopic("SQL database index query performance", ["SQL index","індекс sql","індекси sql"])
    static let dockerCache = PublicTopic("Docker layer cache build", ["Docker build cache","кеш docker"])
    static let typeNarrowing = PublicTopic("TypeScript type narrowing guards", ["TypeScript narrowing","звуження типів typescript"])
    static let reactHooks = PublicTopic("react hooks dependency array useEffect", ["React useEffect","react hooks","хуки react"])
    static let pythonAsync = PublicTopic("Python asyncio coroutine event loop", ["Python asyncio","asyncio в python"])
    static let mcp = PublicTopic("AI tools protocol interoperability", ["AI tool interoperability","взаємодія інструментів ШІ"])

    static let allCases: [PublicTopic] = [
        .swiftConcurrency, .swiftState, .jsLoop, .gitRebase, .httpCaching, .cors, .sqlIndex,
        .dockerCache, .typeNarrowing, .reactHooks, .pythonAsync, .mcp
    ]

    fileprivate func matches(_ text: String) -> Bool {
        let normalized = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
        let prefixes = ["what is ", "how does ", "explain ", "що таке ", "як працює ", "поясни ", "пошукай "]
        return phrases.contains { value in
            let phrase = value.lowercased()
            return normalized == phrase || prefixes.contains { normalized == $0 + phrase }
                || normalized == "how does " + phrase + " work"
        }
    }

    var url: URL {
        var c = URLComponents(string: "https://api.stackexchange.com/2.3/search/excerpts")!
        c.queryItems = [
            URLQueryItem(name: "site", value: "stackoverflow"), URLQueryItem(name: "pagesize", value: "5"),
            URLQueryItem(name: "sort", value: "relevance"), URLQueryItem(name: "q", value: rawValue)
        ]
        return c.url!
    }

    var isMCP: Bool {
        rawValue.lowercased() == PublicTopic.mcp.rawValue.lowercased() ||
        rawValue.range(of: #"(?i)\b(?:mcp|model context protocol)\b"#, options: .regularExpression) != nil
    }

    var documentationURL: URL {
        if isMCP {
            return URL(string: "https://modelcontextprotocol.io/docs/2026-07-28/getting-started/intro.md")!
        }
        var c = URLComponents(string: "https://developer.mozilla.org/api/v1/search")!
        c.queryItems = [URLQueryItem(name: "q", value: rawValue), URLQueryItem(name: "locale", value: "en-US")]
        return c.url!
    }
}

enum PublicSearch {
    enum Problem: LocalizedError {
        case disabled, unconfirmed, trigger, unsafe, privateName, glossary, failed
        var errorDescription: String? {
            switch self {
            case .disabled: return "Вебпошук потребує онлайн-режиму й дозволу проєкту."
            case .unconfirmed: return "Спочатку підтвердьте точний публічний запит."
            case .trigger: return "Укажіть локальну фразу від 2 до 120 символів без секретів і переносів рядка."
            case .unsafe: return "Потрібна коротка публічна тема від 2 до 120 символів без коду, URL, ідентифікаторів і секретів."
            case .privateName: return "Запит містить назву проєкту або репозиторію. Використайте загальну тему."
            case .glossary: return "Збіг зі словником. Потрібне окреме підтвердження в ручному пошуку."
            case .failed: return "Джерела вебпошуку недоступні. Спробуйте пізніше."
            }
        }
    }

    private static func tokens(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    private static func containsName(_ name: String, in query: String) -> Bool {
        let key = tokens(name)
        guard !key.isEmpty else { return false }
        let value = tokens(query)
        if (" " + value + " ").contains(" " + key + " ") { return true }
        let compact = key.replacingOccurrences(of: " ", with: "")
        return compact.count >= 5 && value.replacingOccurrences(of: " ", with: "").contains(compact)
    }

    static func overlapsGlossary(_ query: String, terms: [TermEntry]) -> Bool {
        if Terminology.analyze(query, terms: terms).privateMatch { return true }
        for term in terms {
            for variants in [term.name, term.english, term.ukrainian, term.related] {
                let list = variants.split(whereSeparator: { $0 == "," || $0.isNewline })
                if list.contains(where: { containsName(String($0), in: query) }) { return true }
            }
        }
        return false
    }

    static func validateManual(_ query: String, root: URL? = nil) throws {
        // Positive syntax policy: short, literal public topics. No templates, paths, URLs, ticket
        // numbers, code, contact addresses, line breaks, opaque credentials or hidden controls.
        guard (2...120).contains(query.count), query.utf8.count <= 360,
              query == query.trimmingCharacters(in: .whitespacesAndNewlines),
              query.contains(where: \.isLetter),
              query.range(of: #"\A[\p{L}\p{M}0-9 +#'-]+\z"#, options: .regularExpression) != nil,
              query.range(of: #"(?i)(?:\b[a-z][a-z0-9]{1,15}-[0-9]+|#\s*\d|\b(?:pr|pull request|jira|confluence|page|issue|ticket)\s*\d|\d{5}|[a-z0-9]{30}|\b(?:token|pat|keychain|парол\w*|ключ доступу|confidential|private|internal)\b)"#, options: .regularExpression) == nil,
              !ResearchText.sensitive(query) else { throw Problem.unsafe }
        if let root, containsName(root.lastPathComponent, in: query) { throw Problem.privateName }
    }

    private static func validateRepository(_ query: String, settings: ResearchSettings) throws {
        for segment in settings.repository.split(separator: "/") {
            if containsName(String(segment), in: query) { throw Problem.privateName }
        }
    }

    static func validate(_ phrase: PublicPhrase, terms: [TermEntry], root: URL? = nil) throws {
        let trigger = phrase.trigger
        guard (2...120).contains(trigger.count), trigger.utf8.count <= 360,
              trigger == trigger.trimmingCharacters(in: .whitespacesAndNewlines),
              trigger.rangeOfCharacter(from: .controlCharacters) == nil, trigger.contains(where: \.isLetter),
              !ResearchText.sensitive(trigger) else { throw Problem.trigger }
        try validateManual(phrase.query, root: root)
        guard !overlapsGlossary(phrase.query, terms: terms), !overlapsGlossary(trigger, terms: terms) else {
            throw Problem.glossary
        }
    }

    /// Approval binds an exact stored query. The trigger is only inspected here, never on the wire.
    static func automatic(_ text: String, settings: ResearchSettings, root: URL, terms: [TermEntry]) -> PublicTopic? {
        guard settings.web, text.count <= 1200, !ResearchText.sensitive(text),
              !overlapsGlossary(text, terms: terms) else { return nil }
        let entries = settings.effectivePhrases.filter(\.enabled).sorted { $0.trigger.count > $1.trigger.count }
        for phrase in entries {
            let presetIndex = PublicPhrase.presets.firstIndex(of: phrase)
            if let index = presetIndex {
                guard PublicTopic.allCases[index].matches(text) else { continue }
            } else {
                guard (2...120).contains(phrase.trigger.count) else { continue }
                let escaped = NSRegularExpression.escapedPattern(for: phrase.trigger)
                let word = #"[\p{L}\p{M}\p{N}_]"#
                guard text.range(of: "(?<!\(word))\(escaped)(?!\(word))", options: [.caseInsensitive, .regularExpression]) != nil
                else { continue }
            }
            do {
                try validate(phrase, terms: terms, root: root)
                try validateRepository(phrase.query, settings: settings)
            } catch { return nil }
            if let index = presetIndex { return PublicTopic.allCases[index] }
            return PublicTopic(phrase.query)
        }
        return nil
    }

    static func manual(_ query: String, mode: ProcessingMode, settings: ResearchSettings, terms: [TermEntry],
                       confirmed: Bool, root: URL? = nil, glossaryConfirmed: Bool = false) async throws -> [SourceHit] {
        guard mode == .online, settings.web else { throw Problem.disabled }
        guard confirmed else { throw Problem.unconfirmed }
        try validateManual(query, root: root)
        try validateRepository(query, settings: settings)
        guard glossaryConfirmed || !overlapsGlossary(query, terms: terms) else { throw Problem.glossary }
        return try await fetch(PublicTopic(query))
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func read(_ url: URL, session: URLSession) async throws -> Data {
        try Task.checkCancellation()
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 300_000 else { throw Problem.failed }
        return data
    }

    static func fetch(_ approved: PublicTopic) async throws -> [SourceHit] {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        async let docs = try? documentationHits(read(approved.documentationURL, session: session), topic: approved)
        async let questions = try? stackOverflowHits(read(approved.url, session: session))
        let (primary, secondary) = await (docs, questions)
        try Task.checkCancellation()
        guard primary != nil || secondary != nil else { throw Problem.failed }
        return (primary ?? []) + (secondary ?? [])
    }

    private static func plain(_ raw: String) -> String? {
        let cleaned = String(raw.prefix(2000)).replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "“").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&hellip;", with: "…")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        return ResearchText.snippet(cleaned)
    }

    static func stackOverflowHits(_ data: Data) throws -> [SourceHit] {
        struct Reply: Decodable {
            struct Item: Decodable { let title: String; let question_id, score: Int; let excerpt: String? }
            let items: [Item]
        }
        let items = try JSONDecoder().decode(Reply.self, from: data).items
        var seen = Set<Int>()
        var hits = [SourceHit]()
        for item in items {
            guard item.question_id > 0, seen.insert(item.question_id).inserted,
                  let title = plain(item.title) else { continue }
            let excerpt = item.excerpt.flatMap(plain)
            hits.append(SourceHit(title: "Stack Overflow · " + String(title.prefix(100)),
                                  detail: excerpt ?? title, location: "https://stackoverflow.com/questions/\(item.question_id)",
                                  score: 0.67))
            if hits.count >= 3 { break }
        }
        return hits
    }

    static func documentationHits(_ data: Data, topic: PublicTopic) throws -> [SourceHit] {
        if topic.isMCP {
            let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            // Ignore Markdown front matter, metadata and instructions. Only read the short introduction.
            guard let heading = lines.firstIndex(where: { $0.hasPrefix("# ") && $0.contains("Model Context Protocol") }),
                  let summary = lines.dropFirst(heading + 1).first(where: { $0.hasPrefix("MCP ") }),
                  let detail = plain(String(summary)) else { throw Problem.failed }
            return [SourceHit(title: "Model Context Protocol · Офіційна документація", detail: detail,
                              location: topic.documentationURL.deletingPathExtension().absoluteString, score: 0.83)]
        }
        struct Reply: Decodable {
            struct Document: Decodable { let title: String; let mdn_url: String; let summary: String? }
            let documents: [Document]
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        var seen = Set<String>()
        var hits = [SourceHit]()
        for item in reply.documents {
            let path = item.mdn_url
            guard path.range(of: #"\A/en-US/docs/[a-zA-Z0-9_/.():-]+\z"#, options: .regularExpression) != nil,
                  !path.contains(".."), !path.contains("//"), seen.insert(path).inserted,
                  let title = plain(item.title), let summary = item.summary.flatMap(plain) else { continue }
            hits.append(SourceHit(title: "MDN · " + String(title.prefix(100)), detail: summary,
                                  location: "https://developer.mozilla.org" + path, score: 0.77))
            if hits.count >= 3 { break }
        }
        return hits
    }
}
