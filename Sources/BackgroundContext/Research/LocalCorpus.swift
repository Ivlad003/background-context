import Foundation
import Darwin
import NaturalLanguage

/// A bounded in-memory index. No project-side cache, helper executable or configuration is required.
actor ResearchCorpus {
    struct Result: Sendable {
        var hits = [SourceHit]()
        var notices = [String]()
        var ranks = [([String],Double)]()
    }
    private struct File {
        let path: URL
        let name: String
        let document: Bool
        let auxiliary: Bool
    }
    private var files: [File] = []
    private var index: LocalIndex?
    private var omitted = 0
    private var skippedRoots = Set<String>()
    private var built = Date.distantPast
    private(set) var buildCount = 0
    // Paths only. Recheck exclusions as a batch before reading or reusing indexed data.
    private var candidates = [URL]()
    private var approved = Set<String>()
    private var scope: URL?
    private var profile: ResearchSettings?
    private var limited = false
    private var vectors = [String: [Double]]()
    private var embedding: NLEmbedding?
    private var loadedEmbedding = false

    private static let documents: Set<String> = ["md","mdx","rst","txt","adoc","asciidoc","org"]
    static func isDocument(_ url: URL) -> Bool { documents.contains(url.pathExtension.lowercased()) }
    private static let sources: Set<String> = [
        "swift","m","mm","h","java","kt","kts","js","jsx","mjs","cjs","ts","tsx","vue","svelte","astro","css",
        "scss","less","html","isml","ds","py","go","rs","rb","php","scala","dart","c","cpp","cc","hpp","cs",
        "sql","graphql","ex","exs","lua","sh","zsh","fish","gradle","proto","zig","clj","fs","hs","pl","r"
    ]
    private static let manifests: Set<String> = [
        "package.json","composer.json","pyproject.toml","cargo.toml","gemfile","podfile","requirements.txt",
        "go.mod","pom.xml","pubspec.yaml","deno.json","tsconfig.json"
    ]
    private static let skip: Set<String> = [
        "node_modules","vendor","target","dist","build","out","deriveddata","pods","__pycache__","coverage",
        "venv","cache","logs","tmp","temp","credentials","secrets","private","generated","site-packages",
        "bower_components","artifacts","archives","backups","keys","certs","certificates","third_party","fixtures"
    ]
    private static let blocked = [
        ".min.", "password", "secret", "credential", "passwd", "private_key", "private-key", "privatekey",
        "api_key", "api-key", "apikey", "id_rsa", "cookie", "access_token", "auth_token", "token.txt",
        "token.md", "transcript", "keystore", "keychain", "service-account", "license-key", "session.txt"
    ]

    // O_NOFOLLOW_ANY covers intermediate components if a directory changes during indexing.
    static func read(_ url: URL) -> Data? {
        // Check before opening too, to avoid materializing cloud storage placeholders.
        var attrs = stat()
        guard lstat(url.path, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG,
              attrs.st_flags & UInt32(SF_DATALESS) == 0, attrs.st_nlink == 1 else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG, attrs.st_nlink == 1,
              attrs.st_flags & UInt32(SF_DATALESS) == 0, attrs.st_size > 0, attrs.st_size <= 400_000,
              let data = try? file.read(upToCount: Int(attrs.st_size)), !data.contains(0) else { return nil }
        return data
    }

    /// Warm only the session's corpus. No query text, network access or answer generation.
    /// Search still rechecks permissions after the last waiter resumes.
    func warm(_ root: URL, settings: ResearchSettings) {
        guard !Task.isCancelled, root.path != "/",
              (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { return }
        if scope != root || profile != settings || Date().timeIntervalSince(built) > 90 {
            rebuild(root,settings:settings)
        }
    }

    private func rebuild(_ root: URL, settings: ResearchSettings) {
        buildCount += 1
        index = nil
        omitted = 0
        skippedRoots.removeAll()
        files.removeAll()
        candidates.removeAll()
        approved.removeAll()
        scope = root
        profile = settings
        vectors.removeAll()
        limited = false
        built = .distantPast
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        var documents = [(URL, String)](), code = [(URL, String)]()
        var scanned = 0
        for case let url as URL in walker {
            if Task.isCancelled { return }
            scanned += 1
            if scanned > 60_000 { limited = true; break }
            let leaf = url.lastPathComponent.lowercased()
            guard let flags = try? url.resourceValues(forKeys: keys), flags.isSymbolicLink != true else { continue }
            guard !ContextFilter.excludedName(leaf), !leaf.hasPrefix("."), !Self.skip.contains(leaf),
                  !Self.blocked.contains(where: leaf.contains), flags.isAliasFile != true else {
                if flags.isDirectory == true { walker.skipDescendants() }
                continue
            }
            guard flags.isRegularFile == true else { continue }
            let ext = url.pathExtension.lowercased()
            guard url.path.hasPrefix(root.path + "/") else { continue }
            let name = String(url.path.dropFirst(root.path.count + 1))
            if settings.documents, Self.documents.contains(ext) {
                documents.append((url, name))
            } else if settings.code, Self.sources.contains(ext) || Self.manifests.contains(leaf) {
                code.append((url, name))
            }
        }

        candidates = (documents + code).map { $0.0 }
        approved = ContextFilter.allowed(candidates,root:root)
        guard let store = LocalIndex() else { return }
        var total = 0
        // Retain a share for docs and for primary sources. Test and archived trees
        // compete for remaining space after current implementations and specifications.
        var queue = [(Int, File)]()
        for (group, isDoc) in [(documents, true), (code, false)] {
            for (url, name) in group {
                guard approved.contains(url.path), !ResearchText.sensitive(url.lastPathComponent) else { continue }
                let lower = name.lowercased()
                let auxiliary = [".test.", ".spec.", "/tests/", "tests/", "/__tests__/", "/__mocks__/",
                                 "legacy/", "legacy_", "/archive/", "snapshot/", ".stories."].contains(where: lower.contains)
                let rank = auxiliary ? 4 : isDoc ? 0 : ["src/", "app/", "lib/", "sources/"].contains(where: lower.hasPrefix) ? 1 : 2
                queue.append((rank, File(path: url, name: name, document: isDoc, auxiliary: auxiliary)))
            }
        }
        queue.sort { a,b in
            if a.0 != b.0 { return a.0 < b.0 }
            if a.1.name.utf8.count != b.1.name.utf8.count { return a.1.name.utf8.count < b.1.name.utf8.count }
            return a.1.name < b.1.name
        }
        var deferred = [File]()
        func skip(_ file: File) {
            omitted += 1
            if let first = file.name.split(separator: "/").first, file.name.contains("/") {
                if !ResearchText.sensitive(String(first)) { skippedRoots.insert(String(first)) }
            }
        }
        func ingest(_ file: File) {
            guard total < 56_000_000, files.count < 10_000,
                  let data = Self.read(file.path), total + data.count <= 56_000_000,
                  let text = String(data:data, encoding:.utf8),
                  store.add(id:files.count, path:file.name, document:file.document, text:text) else {
                skip(file)
                return
            }
            files.append(file)
            total += data.count
        }
        for (_, file) in queue {
            if Task.isCancelled { return }
            if file.document && !code.isEmpty && (total >= 20_000_000 || files.count >= 3500) {
                deferred.append(file)
            } else { ingest(file) }
        }
        for file in deferred {
            if Task.isCancelled { return }
            ingest(file)
        }
        guard store.finish() else { return }
        index = store
        built = Date()
    }

    func search(_ question: LocalQuestion, root: URL, settings: ResearchSettings) -> Result {
        var result = Result()
        guard !question.candidates.isEmpty, !Task.isCancelled else { return result }
        guard root.path != "/", (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else {
            result.notices.append("Виберіть доступну локальну папку проєкту.")
            return result
        }
        if scope != root || profile != settings || Date().timeIntervalSince(built) > 90 ||
            ContextFilter.allowed(candidates,root:root) != approved {
            rebuild(root,settings:settings)
        }
        guard !Task.isCancelled else { return Result() }
        guard let index else {
            result.notices.append("Локальний індекс недоступний. Повторіть пошук.")
            return result
        }
        if limited || omitted > 0 {
            var text = "Неповний індекс. Файлів у пошуку — \(files.count). Пропущено за розміром, форматом або лімітом — \(omitted)."
            if limited { text += " Огляд дерева зупинено на 60 000 записах." }
            let folders = skippedRoots.sorted().prefix(4).map { String($0.prefix(40)) }.joined(separator:", ")
            if !folders.isEmpty { text += " Частково охоплені папки — " + folders + "." }
            result.notices.append(text)
        }
        let ranked = index.ranked(question.candidates)
        result.ranks.append((ranked.map{files[$0].path.path},1))
        var selected = Set(ranked.prefix(32))
        if settings.documents { selected.formUnion(ranked.lazy.filter { self.files[$0].document }.prefix(6)) }
        if settings.code {
            selected.formUnion(ranked.lazy.filter { !self.files[$0].document && !self.files[$0].auxiliary }.prefix(9))
            if question.keys.isEmpty && !question.prose {
                let definitions = index.ranked(question.candidates,symbolsOnly:true)
                result.ranks.append((definitions.map{files[$0].path.path},question.code ? 1.1 : 0.6))
                selected.formUnion(definitions.lazy.filter { !self.files[$0].auxiliary }.prefix(15))
            }
        }
        var found = [String: SourceHit]()
        for i in selected.sorted() {
            if Task.isCancelled { return Result() }
            let file = files[i]
            guard let data = Self.read(file.path), let body = String(data: data, encoding: .utf8),
                  let hit = bestLine(file, body: body, question: question) else { continue }
            var stamped=hit;stamped.revision=MemoryFile.digest(data)
            found[hit.location] = stamped
        }
        if settings.semantic && question.keys.isEmpty && !question.ownerRequested &&
            question.identifiers.isEmpty && !Task.isCancelled && !found.values.contains(where: { $0.score > 0.84 }) {
            var vector=[String:SourceHit]()
            semanticMatches(terms:question.literal, ranked:ranked, found:&vector)
            let order=vector.values.sorted{$0.score == $1.score ? $0.location < $1.location : $0.score>$1.score}
            result.ranks.append((order.map(\.location),0.9))
            for hit in order where found[hit.location] == nil {found[hit.location]=hit}
        }
        let final = ContextFilter.allowed(found.values.map { URL(fileURLWithPath:$0.location) },root:root)
        let valid=found.values.filter{final.contains($0.location)}
        let lexical=valid.filter{$0.line != nil}.sorted{$0.score == $1.score ? $0.location < $1.location : $0.score>$1.score}
        result.ranks.append((lexical.map(\.location),1.2))
        result.hits = RankFusion.rerank(valid, lists:result.ranks, query:question)
        if !question.keys.isEmpty && result.hits.isEmpty {
            result.notices.insert("Точного ключа немає серед доступних локальних збігів.", at:0)
        }
        if question.ownerRequested && result.hits.isEmpty {
            result.notices.insert("У доступних файлах немає підтвердження відповідального.", at:0)
        }
        return result
    }

    private func bestLine(_ file: File, body: String, question q: LocalQuestion) -> SourceHit? {
        let name = file.path.lastPathComponent.lowercased()
        let pathHits = q.matches(CodeWords.separate(file.name))
        let pathMass = q.mass(pathHits)
        let filename = q.literal.contains(where: name.contains)
        let keyInName = q.keys.contains { ResearchText.includesKey($0, in:name) }
        let lower = body.lowercased()
        if !q.keys.isEmpty && !keyInName && !q.keys.contains(where: { ResearchText.includesKey($0, in:body) }) { return nil }
        let strong = q.identifiers.filter { q.literal.contains($0) }
        let mentionsIdentifier = !strong.isEmpty && strong.contains(where:lower.contains)
        let rows = body.split(omittingEmptySubsequences:false, whereSeparator:\.isNewline)
        var best: (Double,SourceHit)?
        var fallback: SourceHit?
        for (i, row) in rows.enumerated() {
            if i % 64 == 0 && Task.isCancelled { return nil }
            guard !row.isEmpty, row.utf8.count < 1600 else { continue }
            let raw = String(row)
            if !q.ownerRequested && (filename || keyInName) && fallback == nil, let text = ResearchText.snippet(raw) {
                fallback = SourceHit(title:file.name,detail:text,location:file.path.path,score:0.57,line:i+1)
            }
            if !q.keys.isEmpty && !q.keys.contains(where:{ ResearchText.includesKey($0, in:raw) }) { continue }
            var matches = q.matches(raw)
            let definition = file.document ? nil : CodeWords.defined(raw)
            var symbol = Set<Int>()
            if let definition {
                let parts = CodeWords.separate(definition.name)
                symbol = q.matches(definition.name).union(q.matches(parts))
                matches.formUnion(symbol)
            }
            if matches.isEmpty && q.keys.isEmpty { continue }
            let text = raw.lowercased()
            let matchingID = strong.contains(where: text.contains)
            if mentionsIdentifier && !matchingID { continue }
            let focused = q.mass(matches)
            let declared = q.mass(symbol)
            let combined = q.mass(matches.union(pathHits))
            var score = 0.19 + 0.38 * focused + 0.11 * combined + 0.05 * pathMass
            let heading = text.trimmingCharacters(in:.whitespaces).hasPrefix("#")
            if !q.keys.isEmpty {
                score = 0.86 + 0.04 * focused
                if heading { score += 0.055 }
                if keyInName { score += 0.025 }
            }
            if file.document {
                if q.prose { score += 0.12 }
                if heading { score += 0.045 }
                if q.questionNumber && !ResearchText.exactKeys(raw).isEmpty { score += 0.15 }
                if q.prose && !q.keys.isEmpty && matches.count > 1 { score += 0.05 }
                if q.code && !q.prose { score -= 0.06 }
            } else {
                if q.code { score += 0.065 }
                if !symbol.isEmpty, let definition {
                    // A typed definition is stronger evidence than a caller, test or comment.
                    score += 0.07 + 0.13 * declared
                    if definition.callable {
                        score += q.code ? 0.17 : 0.10
                        if text.contains("export ") || text.contains("public ") { score += 0.055 }
                        if q.networkIntent && (text.contains("async ") || name.contains(".server.")) { score += 0.085 }
                        if q.code && q.networkIntent && name.contains(".server.") { score += 0.04 }
                        let symbolName=definition.name.lowercased()
                        if q.code && (name.split(whereSeparator: { !$0.isLetter }).contains { part in
                            part.count >= 4 && (symbolName.hasPrefix(part) || symbolName.hasSuffix(part))
                        }) { score += 0.035 }
                    } else if q.code { score -= 0.07 }
                    if q.literal.contains(definition.name.lowercased()) { score += 0.19 }
                    if q.identifiers.contains(definition.name.lowercased()) { score += 0.085 }
                    if q.code && combined < 1 {
                        // Small bounded lookahead resolves e.g. a price ordering in a
                        // sort handler without attributing an entire source file to it.
                        var nearby = matches.union(pathHits)
                        for next in rows.dropFirst(i+1).prefix(8) {
                            guard next.utf8.count < 1600 else { break }
                            let line = String(next)
                            if line.trimmed == "}" || CodeWords.defined(line) != nil { break }
                            if !ResearchText.sensitive(line) { nearby.formUnion(q.matches(line)) }
                        }
                        score += 0.29 * (q.mass(nearby) - combined)
                    }
                } else if definition == nil && text.trimmed.hasPrefix("//") { score -= 0.07 }
            }
            if !q.glossary.isEmpty && q.glossary.contains(where:text.contains) { score += 0.17 }
            if file.auxiliary && !q.tests { score -= 0.14 }
            if q.tests && file.auxiliary { score += 0.09 }
            if matches.count > 1 { score += 0.05 }
            if matchingID { score += 0.16 }
            if q.literal.count == 1 && q.literal[0].count >= 8 && text.contains(q.literal[0]) { score += 0.10 }
            if q.previous.contains(where: text.contains) { score += 0.018 }
            if score <= (best?.0 ?? 0.27) { continue }
            guard let snippet = ResearchText.excerpt(raw, keys:q.keys, symbols:strong) else { continue }
            if !q.keys.isEmpty && !q.keys.contains(where:{ ResearchText.includesKey($0, in:snippet) }) { continue }
            if q.ownerRequested {
                guard LocalQuestion.assignment(snippet) else { continue }
                if !strong.isEmpty && !strong.contains(where:{ ResearchText.includesKey($0,in:snippet + " " + name) }) { continue }
            }
            let confidence = score > 0.9 ? 0.9 + 0.09 * (1 - exp((0.9-score)*5)) : score
            best = (score, SourceHit(title:file.name, detail:snippet, location:file.path.path, score:confidence,line:i+1))
        }
        return best?.1 ?? (q.keys.isEmpty || keyInName ? fallback : nil)
    }

    struct Passage: Sendable {
        let hit: SourceHit
        /// Share of the utterance's topic that the passage holds, 0...1. A rare word counts for more than a common one.
        let share: Double
        /// The same sum against the rarest possible word, so that two everyday words do not make a topic.
        let specific: Double
    }

    /// A live hint: a section name and up to three adjacent rows of one document. Unlike `search`
    /// it never returns code, and one matching word is not enough.
    func passage(_ q: LocalQuestion, root: URL) -> Passage? {
        guard q.keys.isEmpty, q.concepts.count >= 2, scope == root, let index, !Task.isCancelled else { return nil }
        let documents = Set(files.indices.filter { files[$0].document && !files[$0].auxiliary })
        // Words the documents never use, such as spoken filler, drop out here with no list of them.
        let rarity = q.concepts.map { concept -> Double in
            let holders = index.holders(concept.variants, stems:true).intersection(documents).count
            return holders == 0 ? 0 : log(1 + Double(documents.count) / Double(holders))
        }
        let total = rarity.reduce(0, +), rarest = log(1 + Double(documents.count))
        guard rarity.filter({ $0 > 0 }).count >= 2, !Task.isCancelled else { return nil }
        let ranked = index.ranked(q.candidates, stems:true).filter(documents.contains).prefix(14)
        let permitted = ContextFilter.allowed(ranked.map { files[$0].path }, root:root)
        var best: (value: Double, passage: Passage)?
        for id in ranked {
            let file = files[id]
            guard !Task.isCancelled else { return nil }
            guard permitted.contains(file.path.path), let data = Self.read(file.path),
                  let body = String(data:data, encoding:.utf8) else { continue }
            let rows = body.split(omittingEmptySubsequences:false, whereSeparator:\.isNewline)
            let note = HintText.isNote(file.name)
            // The file name is a title too, e.g. Checkout-Migration.md.
            let named = q.matches(CodeWords.separate(file.name))
            var heading: (text: String, marks: Set<Int>)?
            var fenced = false
            for (i, row) in rows.enumerated() {
                if i % 64 == 0 && Task.isCancelled { return nil }
                let line = row.trimmingCharacters(in:.whitespaces)
                if line.hasPrefix("```") { fenced.toggle(); continue }
                guard !fenced, !line.isEmpty, row.utf8.count < 6000 else { continue }
                let title = line.hasPrefix("#")
                if title { heading = (line, q.matches(line)) }
                guard !q.matches(String(row)).isEmpty else { continue }
                // A notes paragraph or a table row can run to a page. Compare and show sentences,
                // so the words stand close together and the hint shows the place that matched.
                var parts = HintText.sentences(String(row))
                let own = parts.count
                for next in rows.dropFirst(i+1).prefix(4) where parts.count < own + 3 {
                    let text = next.trimmingCharacters(in:.whitespaces)
                    if text.isEmpty { continue }
                    if text.hasPrefix("#") || text.hasPrefix("```") || next.utf8.count >= 6000 { break }
                    parts += HintText.sentences(String(next)).prefix(3)
                }
                let marks = parts.map { q.matches($0) }
                let around = named.union(title ? [] : heading?.marks ?? [])
                for start in 0..<own where !marks[start].isEmpty {
                    var end = start, length = parts[start].count, inside = marks[start]
                    while end + 1 < parts.count, end - start < 2, length + parts[end+1].count <= 320 {
                        end += 1
                        length += parts[end].count
                        inside.formUnion(marks[end])
                    }
                    let all = inside.union(around).filter { rarity[$0] > 0 }
                    guard all.count >= 2 else { continue }
                    let strength = all.reduce(0.0) { $0 + rarity[$1] }
                    // Prefer words which stand in the passage itself, then the user's own notes.
                    let value = strength * (1 + (inside.count >= 2 ? 0.1 : 0) + (note ? 0.15 : 0))
                    if value <= (best?.value ?? 0) { continue }
                    // A section name alone says nothing. Show it as the title of the rows below it.
                    let opens = title && start == 0 && end > 0
                    guard let text = HintText.excerpt(heading:opens ? parts[0] : title ? nil : heading?.text,
                                                      rows:Array(parts[(opens ? 1 : start)...end])) else { continue }
                    let share = strength / total
                    let hit = SourceHit(title:file.name, detail:text, location:file.path.path,
                                        score:min(0.97, 0.45 + 0.5 * share), line:i+1, revision:MemoryFile.digest(data))
                    best = (value, Passage(hit:hit, share:share, specific:strength / rarest))
                }
            }
        }
        return best?.passage
    }

    /// The same presentation for a document row that `search` already found, e.g. by a ticket key.
    func context(of hit: SourceHit, root: URL) -> String? {
        let url = URL(fileURLWithPath:hit.location)
        guard let line = hit.line, line > 0, Self.isDocument(url), scope == root,
              ContextFilter.allowed([url], root:root).contains(hit.location),
              let data = Self.read(url), let body = String(data:data, encoding:.utf8) else { return nil }
        let rows = body.split(omittingEmptySubsequences:false, whereSeparator:\.isNewline)
        guard line <= rows.count, rows[line-1].utf8.count < 1600 else { return nil }
        let first = rows[line-1].trimmingCharacters(in:.whitespaces)
        var heading: String?
        if !first.hasPrefix("#") {
            heading = rows.prefix(line-1).last(where: { $0.trimmingCharacters(in:.whitespaces).hasPrefix("#") && $0.utf8.count < 1600 }).map(String.init)
        }
        var lines = [String(rows[line-1])]
        for next in rows.dropFirst(line).prefix(6) where lines.count < 3 {
            let text = next.trimmingCharacters(in:.whitespaces)
            if text.isEmpty { continue }
            if text.hasPrefix("#") || text.hasPrefix("```") || next.utf8.count >= 1600 { break }
            lines.append(String(next))
        }
        if first.hasPrefix("#"), lines.count > 1 { heading = lines.removeFirst() }
        return HintText.excerpt(heading:heading, rows:lines)
    }

    private func semanticMatches(terms: [String], ranked: [Int], found: inout [String: SourceHit]) {
        // Use the installed system embedding only. Never request model downloads.
        guard terms.count >= 2, terms.allSatisfy({ $0.allSatisfy(\.isASCII) }),
              files.contains(where: { $0.document }) else { return }
        if !loadedEmbedding {
            loadedEmbedding = true
            embedding = NLEmbedding.sentenceEmbedding(for: .english)
        }
        guard let model = embedding, let query = model.vector(for: terms.joined(separator: " ")) else { return }
        let documents = files.indices.filter { files[$0].document }
        // Use lexical matches first, then sample across the entire documentation pool.
        // Bound vector work regardless of repository size, avoiding a top-level-only bias.
        var pool = Array(ranked.filter { files[$0].document }.prefix(32))
        let strideCount = min(32, documents.count)
        for n in 0..<strideCount {
            let id = documents[n * documents.count / strideCount]
            if !pool.contains(id) { pool.append(id) }
        }
        for id in pool {
            let file = files[id]
            if Task.isCancelled { return }
            guard found[file.path.path] == nil, let bytes = Self.read(file.path),
                  let intro = String(decoding: bytes.prefix(1000), as: UTF8.self).split(whereSeparator: \.isNewline)
                    .first(where: { $0.count > 12 && $0.count < 500 }),
                  let text = ResearchText.snippet(String(intro)) else { continue }
            guard let vector = vectors[text] ?? model.vector(for: text) else { continue }
            if vectors.count < 256 { vectors[text] = vector }
            let dot = zip(query, vector).reduce(0.0) { $0 + $1.0 * $1.1 }
            let norms = sqrt(query.reduce(0.0) { $0 + $1 * $1 } * vector.reduce(0.0) { $0 + $1 * $1 })
            guard norms > 0, dot / norms >= 0.54 else { continue }
            found[file.path.path] = SourceHit(title: file.name, detail: text, location: file.path.path,
                                              score: min(0.74, dot / norms),revision:MemoryFile.digest(bytes))
        }
    }
}
