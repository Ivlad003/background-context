import Foundation

struct ResearchSettings: Codable, Hashable, Sendable {
    var code = true
    var documents = true
    var semantic = true
    var relatedGlossary:Bool?
    var rewriteLimit:Int?
    var rewriteCount:Int {min(4,max(1,rewriteLimit ?? 4))}
    var web = true
    var github = false
    var jira = false
    var confluence = false
    var repository = ""
    var publicPhrases: [PublicPhrase]? = nil
    var effectivePhrases: [PublicPhrase] { publicPhrases ?? PublicPhrase.presets }
    var snapshot: Bool? = nil
    var useSnapshot: Bool { snapshot == true && !confluence }
}

/// Session-only. Switching profiles invalidates local and remote caches and in-flight results.
actor ResearchEngine {
    private struct Profile: Equatable {
        let root: URL
        let settings: ResearchSettings
        let mode: ProcessingMode
        let glossary: [TermEntry]
    }
    private struct RemoteResult: Sendable {
        let request: ResearchRequest
        let hits: [SourceHit]?
        var date = Date()
    }
    private var profile: Profile?
    private var generation = UUID()
    private var corpus = ResearchCorpus()
    private var warming: (id:UUID, task:Task<Void,Never>)?
    var preparingIndex: Bool { warming != nil }
    var indexBuildCount: Int { get async { await corpus.buildCount } }
    private var previous: [[String]] = []
    private var cached: [ResearchRequest: RemoteResult] = [:]
    private var lastRemote: [ResearchRequest] = []
    private var fetching: Task<[RemoteResult], Never>?
    private var shown = Set<String>()
    private var currentKeys = [String]()
    private var hintedKeys = Set<String>()
    private var lastHint = Date.distantPast
    private(set) var notices: [String] = []
    private(set) var topic = ""

    typealias Fetch = @Sendable (ResearchRequest) async throws -> [SourceHit]
    private let fetch: Fetch
    typealias SearchSnapshot = @Sendable (String, URL, Bool) async throws -> [SourceHit]
    private let searchSnapshot: SearchSnapshot

    init(fetch: @escaping Fetch = { try await ResearchConnector.fetch($0) }) {
        self.searchSnapshot = { try await SFCCSnapshot.search($0,root:$1,permitted:$2) }
        self.fetch = fetch
    }

    init(snapshot: @escaping SearchSnapshot,
         fetch: @escaping Fetch = { try await ResearchConnector.fetch($0) }) {
        self.searchSnapshot = snapshot
        self.fetch = fetch
    }

    deinit { warming?.task.cancel() }

    // A speech segment can be superseded before a cold index finishes. Share the
    // build, never the question or result. reset() invalidates all waiters and
    // detaches the corpus immediately, without waiting for an old disk read.
    private func prepareIndex(_ root:URL, settings:ResearchSettings) async {
        if let warming {
            await warming.task.value
            return
        }
        let token = UUID(), store = corpus
        let work = Task { await store.warm(root,settings:settings) }
        warming = (token,work)
        await work.value
        if warming?.id == token { warming = nil }
    }

    func reset() {
        generation = UUID()
        warming?.task.cancel()
        warming = nil
        fetching?.cancel()
        fetching = nil
        profile = nil
        corpus = ResearchCorpus()
        cached.removeAll()
        lastRemote.removeAll()
        previous.removeAll()
        topic = ""
        notices.removeAll()
        shown.removeAll()
        currentKeys.removeAll()
        hintedKeys.removeAll()
        lastHint = .distantPast
    }

    /// Foundation presents /private/var as /var while macOS directory enumeration uses /private/var.
    /// Allow only these two system aliases, never a replaced project root or parent symlink.
    static func physicalRoot(_ url: URL) -> URL? {
        let name = url.standardizedFileURL.path
        guard name != "/", let path = realpath(name, nil) else { return nil }
        defer { free(path) }
        let physical = String(cString: path)
        guard physical == name || ((name.hasPrefix("/var/") || name.hasPrefix("/tmp/")) && physical == "/private" + name)
        else { return nil }
        let folder = URL(fileURLWithPath: physical, isDirectory: true)
        guard let info = try? folder.resourceValues(forKeys: [.volumeIsLocalKey, .isDirectoryKey]),
              info.isDirectory == true, info.volumeIsLocal == true else { return nil }
        return folder
    }

    func search(_ text: String, root: URL, settings: ResearchSettings, mode: ProcessingMode,
                terms glossary: [TermEntry] = [], allowRemote: Bool = true, localQuery: String? = nil) async -> [SourceHit] {
        guard !Task.isCancelled, root.isFileURL else { return [] }
        guard let physicalRoot = Self.physicalRoot(root) else {
            reset()
            notices = ["Шлях проєкту змінився або недоступний. Закріпіть папку знову."]
            return []
        }
        let newProfile = Profile(root: physicalRoot, settings: settings, mode: mode, glossary: glossary)
        if newProfile != profile {
            reset()
            profile = newProfile
        }
        let requestID = UUID()
        generation = requestID
        fetching?.cancel()
        notices = []
        currentKeys.removeAll()
        let query = String(text.prefix(1200)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !ResearchText.sensitive(query) else { return [] }
        currentKeys = Array(ResearchText.exactKeys(query).prefix(8))
        let glossaryMatch = Terminology.analyze(query, terms: glossary)
        let scoped = glossaryMatch.privateMatch || text.count > 1200
        if scoped { lastRemote.removeAll() }
        let followUp = !scoped && ResearchText.isFollowUp(query)
        var current = followUp ? [] : ResearchText.terms(glossaryMatch.text)
        if !glossaryMatch.matched.isEmpty {
            // Keep canonical spellings and related phrases searchable even for short names like AI.
            // Only this local index receives the expansion. Never change a network query.
            var known = Set<String>()
            let related = settings.relatedGlossary == false ? [] : glossaryMatch.expansion
            let exact = (glossaryMatch.matched.map(\.name) + related)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            current = Array((exact.prefix(6) + current).filter { known.insert($0).inserted }.prefix(8))
        }
        var seen = Set(current)
        let recent = previous.flatMap { $0 }.filter { seen.insert($0).inserted }
        let terms = !followUp && current.isEmpty ? [] : current + Array(recent.prefix(3))
        if !current.isEmpty {
            previous = [current] + previous.prefix(1)
            topic = terms.prefix(7).joined(separator: " · ")
        }
        var hits: [SourceHit] = []
        if settings.code || settings.documents {
            // Meeting-derived terms stay out of public/remote queries and the follow-up cache.
            let localTerms = localQuery.map { ResearchText.terms($0) } ?? terms
            let plan = LocalQuestion(text: localQuery ?? (followUp ? "" : glossaryMatch.text),
                                     terms: localTerms, currentCount: localQuery == nil ? current.count : localTerms.count,
                                     keys: currentKeys, semantic: settings.semantic,
                                     glossary: !glossaryMatch.matched.isEmpty ? current : [])
            if !plan.candidates.isEmpty {
                await prepareIndex(newProfile.root,settings:settings)
                guard generation == requestID, !Task.isCancelled else { return [] }
            }
            let local = await corpus.search(plan, root: newProfile.root, settings: settings)
            guard generation == requestID, !Task.isCancelled else { return [] }
            hits = local.hits
            notices = local.notices
            // A weak lexical match may be a vocabulary gap. Try only preinstalled local
            // translation. Keep the user's words, literal identifiers and public requests intact.
            if settings.semantic, !scoped, !followUp, !plan.ownerRequested, localQuery == nil,
               (hits.first?.score ?? 0) < 0.86, LocalTranslation.eligible(query,plan:plan),
               let translation = await LocalTranslation.english(query) {
                guard generation == requestID, !Task.isCancelled else { return [] }
                let translated = ResearchText.terms(translation)
                let second = LocalQuestion(text:translation, terms:translated, currentCount:translated.count,
                                           keys:[], semantic:true)
                let alternative = await corpus.search(second,root:newProfile.root,settings:settings)
                guard generation == requestID, !Task.isCancelled else { return [] }
                // Re-check original references as the translation may have suspended.
                let stillPermitted = ContextFilter.allowed(hits.map { URL(fileURLWithPath:$0.location) },root:newProfile.root)
                let base=hits.filter{stillPermitted.contains($0.location)}
                let channels=local.ranks + alternative.ranks.map{($0.0,$0.1*0.9)}
                hits=RankFusion.rerank(base + alternative.hits,lists:channels,query:plan)
                notices = alternative.notices
            }
        }
        guard generation == requestID, !Task.isCancelled else { return [] }
        // This source is explicitly chosen instead of live Confluence. No fallback after errors.
        if settings.useSnapshot {
            do {
                var fromCache = try await searchSnapshot(glossaryMatch.text,newProfile.root,true)
                guard generation == requestID, !Task.isCancelled else { return [] }
                if !currentKeys.isEmpty {
                    fromCache.removeAll { hit in
                        !currentKeys.contains { ResearchText.includesKey($0, in: hit.title + " " + hit.detail) }
                    }
                }
                for index in fromCache.indices { fromCache[index].privateSnapshot = true }
                hits = Array((fromCache + hits).sorted { $0.score > $1.score }.prefix(10))
            } catch {
                guard generation == requestID, !Task.isCancelled else { return [] }
                notices.append(error.localizedDescription)
            }
        }
        // Never construct or dispatch a remote request when working locally.
        guard mode == .online, allowRemote, !scoped else { return hits }
        cached = cached.filter { Date().timeIntervalSince($0.value.date) < ($0.value.hits == nil ? 60 : 180) }
        // Follow-ups may reuse existing context. They never trigger another external request.
        let requests = followUp ? lastRemote.filter { cached[$0]?.hits != nil }
            : ResearchRequest.plan(query, root: newProfile.root, settings: settings, mode: mode, terms: glossary)
        if !followUp { lastRemote = requests }
        guard !requests.isEmpty else { return hits }
        let missing = requests.filter { cached[$0] == nil }
        if !missing.isEmpty {
            let work = Task { [fetch] in
                await withTaskGroup(of: RemoteResult.self) { group in
                    for request in missing {
                        group.addTask {
                            guard !Task.isCancelled else { return RemoteResult(request: request, hits: nil) }
                            return RemoteResult(request: request, hits: try? await fetch(request))
                        }
                    }
                    var results = [RemoteResult]()
                    for await result in group { results.append(result) }
                    return results
                }
            }
            fetching = work
            let responses = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard generation == requestID, !Task.isCancelled else { return [] }
            fetching = nil
            for response in responses { cached[response.request] = response }
        }
        for request in requests {
            if let found = cached[request]?.hits {
                hits += found
            } else {
                notices.append(request.unavailable)
            }
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(10))
    }

    func suggestedHint(from hits: [SourceHit], frequent: Bool = false) -> SourceHit? {
        // Only the user's current utterance may lift the cooldown. A ticket or pull
        // request in a quoted file must not trigger a burst of unrelated suggestions.
        let issues = currentKeys.filter { $0.hasPrefix("pr #") || $0.contains("-") }
        if !issues.isEmpty {
            for key in issues where !hintedKeys.contains(key) {
                guard let hit = hits.first(where: {
                    $0.score >= (frequent ? 0.65 : 0.85) &&
                    ResearchText.includesKey(key, in: $0.title + " " + $0.detail)
                }) else { continue }
                hintedKeys.insert(key)
                shown.insert(hit.location)
                shown.insert(hit.detail)
                lastHint = Date()
                return hit
            }
            return nil
        }
        guard let top = hits.first, top.score >= (frequent ? 0.65 : 0.85),
              Date().timeIntervalSince(lastHint) >= (frequent ? 20 : 75),
              !shown.contains(top.location), !shown.contains(top.detail) else { return nil }
        shown.insert(top.location)
        shown.insert(top.detail)
        lastHint = Date()
        return top
    }
}

enum ResearchText {
    private static let stopWords = Set("""
    and for are the with its here what how this that show tell need help does can please about find search where which function method class
    why when who there our use see from project file docs look check code issue task feature would should could into
    мені як де що які який яка чому це тут там знайди знайти шукай пошук покажи скажи для про або цей цю той функція функцію метод клас
    ще треба потрібно можна має буде зараз також файл код проєкт завдання задачу задачі питання подивись перевір
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func isFollowUp(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
        return ["що ще", "а далі", "детальніше", "уточни", "який статус", "а який статус", "що зі статусом",
                "що далі", "what else", "what next", "tell me more", "elaborate", "what is the status",
                "what is its status", "more details", "and then"].contains(lower)
    }

    static func terms(_ text: String) -> [String] {
        var seen = Set<String>()
        var identifiers: [String] = []
        if let mention = text.range(of: #"(?i)\b(?:pr|pull request|пул реквест)\s*#?\s*[1-9][0-9]{0,7}\b"#, options: .regularExpression) {
            identifiers.append("pr #" + text[mention].filter(\.isNumber))
        }
        if let mention = text.range(of: #"(?i)\bconfluence(?: page)?\s*#?\s*[1-9][0-9]{3,17}\b"#, options: .regularExpression) {
            identifiers.append(text[mention].filter(\.isNumber))
        }
        var words: [String] = []
        for raw in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" }) {
            let value = raw.lowercased()
            guard (3...60).contains(value.count), value.contains(where: \.isLetter),
                  !stopWords.contains(value), seen.insert(value).inserted else { continue }
            if raw.contains(where: \.isNumber) || raw.contains("_") || raw.dropFirst().contains(where: \.isUppercase) {
                identifiers.append(value)
            } else {
                words.append(value)
            }
        }
        return Array((identifiers + words).prefix(8))
    }

    private static let secret = try! NSRegularExpression(
        pattern: #"(?i)(?:(?:api[-_ ]?key|access[-_ ]?token|secret|password|passwd|private[-_ ]?key|пароль|секрет|токен|authorization|cookie|bearer|credentials?)|-----BEGIN|\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|eyJ)[a-zA-Z0-9_.\-]{8,}|[a-z0-9+/=_\-]{40,}|https?://[^\s]*[:@?][^\s]*)"#
    )
    static func sensitive(_ string: String) -> Bool {
        secret.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil
    }

    static func snippet(_ raw: String) -> String? {
        guard !sensitive(raw) else { return nil }
        let value = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !value.isEmpty else { return nil }
        return value.count > 210 ? value.prefix(209) + "…" : value
    }
}
