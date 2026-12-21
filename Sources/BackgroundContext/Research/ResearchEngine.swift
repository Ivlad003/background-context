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
    private enum SourceResult: Sendable {
        case remote(RemoteResult)
        case snapshot([SourceHit])
        case snapshotFailure(String)
    }
    private typealias SourceJob = @Sendable () async -> SourceResult

    // The stream belongs to one search. A task group would wait on exit for
    // readers that ignore cancellation. Workers never get access to the cache.
    private static func collect(_ jobs: [SourceJob]) async -> [SourceResult] {
        guard !Task.isCancelled else { return [] }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        let (stream, output) = AsyncStream<SourceResult>.makeStream()
        let timer = Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            output.finish()
        }
        let readers = jobs.map { read in
            Task<Void, Never> {
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
                let result = await read()
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
                output.yield(result)
            }
        }
        defer {
            output.finish()
            timer.cancel()
            for reader in readers { reader.cancel() }
        }
        var results = [SourceResult]()
        for await result in stream {
            guard !Task.isCancelled else { return [] }
            results.append(result)
            if results.count == readers.count { break }
        }
        return results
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
    private var fetching: Task<[SourceResult], Never>?
    private var shown = Set<String>()
    private var currentKeys = [String]()
    private var hintedKeys = Set<String>()
    private var lastHint = Date.distantPast
    /// What the last utterance asks of notes and documents. Belongs to one search, like `currentKeys`.
    private struct HintPlan {
        let query: String
        let root: URL
        var plans: [LocalQuestion]
        var translatable: Bool
    }
    private var hintPlan: HintPlan?
    private var named = Set<String>()
    private var codeAsked = false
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

    deinit { warming?.task.cancel(); fetching?.cancel() }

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
        hintPlan = nil
        named.removeAll()
        codeAsked = false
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
        fetching = nil
        notices = []
        currentKeys.removeAll()
        hintPlan = nil
        named.removeAll()
        codeAsked = false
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
            named = plan.identifiers
            codeAsked = plan.locatesCode
            if settings.documents, localQuery == nil, !followUp, currentKeys.isEmpty {
                let spoken = HintText.terms(glossaryMatch.text)
                if spoken.count >= 2 {
                    let translatable = settings.semantic && !scoped && !plan.ownerRequested && LocalTranslation.eligible(query,plan:plan)
                    hintPlan = HintPlan(query:query, root:newProfile.root, plans:[LocalQuestion(text:glossaryMatch.text, terms:spoken,
                        currentCount:spoken.count, keys:[], semantic:settings.semantic)], translatable:translatable)
                }
            }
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
            if settings.semantic, !current.isEmpty, !scoped, !followUp, !plan.ownerRequested, localQuery == nil,
               (hits.first?.score ?? 0) < 0.86, LocalTranslation.eligible(query,plan:plan),
               let translation = await LocalTranslation.english(query) {
                guard generation == requestID, !Task.isCancelled else { return [] }
                addHintPlan(translation)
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
        var jobs = [SourceJob]()
        // The local snapshot is separately authorized, even offline. A failed or
        // slow snapshot must never cause an automatic switch to live Confluence.
        if settings.useSnapshot {
            jobs.append { [searchSnapshot, text = glossaryMatch.text, root = newProfile.root] in
                do { return .snapshot(try await searchSnapshot(text, root, true)) }
                catch { return .snapshotFailure(error.localizedDescription) }
            }
        }

        var requests = [ResearchRequest]()
        // Never construct or dispatch a remote request when working locally.
        if mode == .online, allowRemote, !scoped {
            cached = cached.filter { Date().timeIntervalSince($0.value.date) < ($0.value.hits == nil ? 60 : 180) }
            // Follow-ups may reuse existing context. They never trigger another external request.
            requests = followUp ? lastRemote.filter { cached[$0]?.hits != nil }
                : ResearchRequest.plan(query, root: newProfile.root, settings: settings, mode: mode, terms: glossary)
            for request in requests where cached[request] == nil {
                jobs.append { [fetch] in
                    .remote(RemoteResult(request: request, hits: try? await fetch(request)))
                }
            }
        }
        if !jobs.isEmpty {
            let work = Task { [jobs] in await Self.collect(jobs) }
            fetching = work
            let responses = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard generation == requestID else { return [] }
            fetching = nil
            guard !Task.isCancelled else { return [] }
            var awaitingSnapshot = settings.useSnapshot
            for response in responses {
                switch response {
                case .remote(let result):
                    cached[result.request] = result
                case .snapshotFailure(let notice):
                    awaitingSnapshot = false
                    notices.append(notice)
                case .snapshot(var fromCache):
                    awaitingSnapshot = false
                    if !currentKeys.isEmpty {
                        fromCache.removeAll { hit in
                            !currentKeys.contains { ResearchText.includesKey($0, in: hit.title + " " + hit.detail) }
                        }
                    }
                    for index in fromCache.indices { fromCache[index].privateSnapshot = true }
                    hits = Array((fromCache + hits).sorted { $0.score > $1.score }.prefix(10))
                }
            }
            if awaitingSnapshot {
                notices.append("Перевищено час очікування локальної копії Confluence.")
            }
        }

        if mode == .online, allowRemote, !scoped, !followUp { lastRemote = requests }
        guard !requests.isEmpty else { return hits }
        for request in requests {
            if let found = cached[request]?.hits {
                hits += found
            } else if cached[request] != nil {
                notices.append(request.unavailable)
            } else {
                // A timeout is not a negative cache entry. An explicit retry can succeed.
                let source = switch request {
                case .web: "вебпошуку"
                case .github: "GitHub"
                case .jira: "Jira"
                case .confluence: "Confluence"
                }
                notices.append("Перевищено час очікування відповіді \(source).")
            }
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(10))
    }

    private func addHintPlan(_ english: String) {
        hintPlan?.translatable = false
        let terms = HintText.terms(english)
        guard terms.count >= 2 else { return }
        hintPlan?.plans.append(LocalQuestion(text:english, terms:terms, currentCount:terms.count, keys:[], semantic:true))
    }

    private static func isCode(_ hit: SourceHit) -> Bool {
        hit.contextID == nil && hit.imported == nil && hit.memoryID == nil && hit.live == nil &&
            hit.location.hasPrefix("/") && !ResearchCorpus.isDocument(URL(fileURLWithPath:hit.location))
    }

    /// A long notes file has many sections. Remember the row, not the whole file.
    private static func place(_ hit: SourceHit) -> String {
        guard let line = hit.line, !isCode(hit) else { return hit.location }
        return hit.location + "#" + String(line)
    }

    /// Ends the pause after a hint. The remembered places and ticket keys stay.
    func liftHintPause() { lastHint = .distantPast }

    /// `asked` is false for a plain statement. Only the frequent level reacts to those.
    func suggestedHint(from hits: [SourceHit], frequent: Bool = false, asked: Bool = true) async -> SourceHit? {
        // Only the user's current utterance may lift the cooldown. A ticket or pull
        // request in a quoted file must not trigger a burst of unrelated suggestions.
        let issues = currentKeys.filter { $0.hasPrefix("pr #") || $0.contains("-") }
        let floor = frequent ? 0.65 : 0.85
        if !issues.isEmpty {
            for key in issues where !hintedKeys.contains(key) {
                guard var hit = hits.first(where: {
                    $0.score >= floor && ResearchText.includesKey(key, in: $0.title + " " + $0.detail)
                }) else { continue }
                hintedKeys.insert(key)
                shown.insert(Self.place(hit))
                shown.insert(hit.detail)
                lastHint = Date()
                if let root = profile?.root, let text = await corpus.context(of:hit, root:root),
                   ResearchText.includesKey(key, in:text) { hit.detail = text }
                return hit
            }
            return nil
        }
        guard frequent || asked, Date().timeIntervalSince(lastHint) >= (frequent ? 20 : 30) else { return nil }
        let request = generation
        var options = [SourceHit]()
        // Code only when the utterance names it or asks where it is. A topic word alone finds a
        // declaration, not an answer. "Where is it in the code" is answered by the code first.
        let code = !codeAsked && named.isEmpty ? nil : hits.first(where: { hit in
            Self.isCode(hit) && hit.score >= floor &&
                (named.isEmpty || named.contains(where: (hit.title + " " + hit.detail).lowercased().contains))
        })
        if codeAsked, let code { options.append(code) }
        // Notes and documents: a section with at least two of the spoken concepts.
        if let plan = hintPlan {
            func fits(_ passage: ResearchCorpus.Passage?) -> Bool {
                guard let passage else { return false }
                return passage.share >= (frequent ? 0.45 : 0.6) && passage.specific >= (frequent ? 0.35 : 0.45)
            }
            var found: ResearchCorpus.Passage?
            for question in plan.plans {
                if let next = await corpus.passage(question, root:plan.root), next.share > (found?.share ?? 0) { found = next }
            }
            guard generation == request, !Task.isCancelled else { return nil }
            if !fits(found), plan.translatable, let english = await LocalTranslation.english(plan.query) {
                guard generation == request, !Task.isCancelled else { return nil }
                addHintPlan(english)
                if let question = hintPlan?.plans.dropFirst().last,
                   let next = await corpus.passage(question, root:plan.root), next.share > (found?.share ?? 0) { found = next }
                guard generation == request, !Task.isCancelled else { return nil }
            }
            if let found, fits(found) { options.append(found.hit) }
        }
        // Conversation materials and other prose that the search itself rates highly.
        if var prose = hits.first(where: { !Self.isCode($0) && $0.score >= floor }) {
            if let root = profile?.root, let text = await corpus.context(of:prose, root:root) { prose.detail = text }
            guard generation == request, !Task.isCancelled else { return nil }
            options.append(prose)
        }
        if !codeAsked, let code { options.append(code) }
        guard let choice = options.first(where: { !shown.contains(Self.place($0)) && !shown.contains($0.detail) }) else { return nil }
        shown.insert(Self.place(choice))
        shown.insert(choice.detail)
        lastHint = Date()
        return choice
    }
}

enum ResearchText {
    private static let stopWords = Set("""
    and for are the with its here what how this that show tell need help does can please about find search where which function method class
    why when who there our use see from project file docs look check code issue task feature would should could into
    хто кого кому ким чий чия чиє чиї такі такий така таке таку такого також коли котрий котра котре котрі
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
