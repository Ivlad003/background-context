import Foundation
import Darwin
import PDFKit

enum ContextKind: String, Codable, Sendable {
    case file, folder, link, text
}

struct ContextItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let title: String
    let kind: ContextKind
    let location: String
    fileprivate var pasted: String? = nil

    private(set) var source: ImportedSource? = nil
    private(set) var partial = false
    var plaudCommands:[String] {source == .plaud ? TaskIntake.commands(pasted ?? "") : []}

    static func imported(_ source:ImportedSource,title:String,text:String,partial:Bool = false) throws -> ContextItem {
        var lines = [String](), size = 0, chunks = 0, limited = partial
        text.enumerateLines { row, stop in
            let line = row.trimmed
            guard !line.isEmpty else { return }
            guard !ResearchText.sensitive(line), !line.contains("\0") else { limited = true; return }
            size += line.utf8.count + 1
            chunks += (line.count + 120) / 121
            if size > 512_000 || chunks > 3000 { limited = true; stop = true; return }
            lines.append(line)
        }
        guard !lines.isEmpty else { throw UIError("Немає тексту для пошуку або всі рядки захищені.") }
        let label = source.rawValue + (limited ? " (частково)" : "") + " · " + title
        return ContextItem(id:UUID(),title:label,kind:.text,location:"",pasted:lines.joined(separator:"\n"),source:source,partial:limited)
    }

    private enum CodingKeys: String, CodingKey { case id, title, kind, location }

    // Only the project inbox persists this text. Ordinary pasted text stays ephemeral.
    static func webhook(_ material: WebhookMaterial) -> ContextItem {
        ContextItem(id: material.id, title: material.label, kind: .text, location: "", pasted: material.text)
    }

    static func file(_ url: URL) throws -> ContextItem {
        let path = try ContextIO.canonical(url)
        let folder = (try? path.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let reference = ContextItem(id: UUID(), title: path.lastPathComponent,
                                    kind: folder ? .folder : .file, location: path.path)
        if folder {
            let candidates = try ContextIO.documents(in: path)
            for document in candidates.urls {
                try Task.checkCancellation()
                if (try? ContextIO.load(document)) != nil { return reference }
            }
            throw ContextIssue.emptyFolder
        }
        try ContextIO.requireAllowed(path)
        _ = try ContextIO.load(path)
        return reference
    }

    static func link(_ value: String) throws -> ContextItem {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.utf8.count <= 1024, !raw.contains(where: \.isWhitespace),
              let url = URL(string: raw, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", let host = url.host, host.contains("."),
              host.range(of: #"\A[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\z"#, options: .regularExpression) != nil,
              !host.contains(".."), !host.hasSuffix(".local"), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.query == nil, url.fragment == nil,
              let path = url.path(percentEncoded: true).removingPercentEncoding,
              !path.contains(where: { $0.isNewline || $0 == "\\" || $0 == "?" || $0 == "#" || $0 == "%" }),
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.split(separator: "/").contains(where: { $0 == ".." || ResearchText.sensitive(String($0)) }),
              !ResearchText.sensitive(host) else { throw ContextIssue.invalidLink }
        let tail = String(path.split(separator: "/").last ?? "").prefix(64)
        return ContextItem(id: UUID(), title: host + (tail.isEmpty ? "" : " · " + tail),
                           kind: .link, location: url.absoluteString)
    }

    static func text(_ value: String) throws -> ContextItem {
        guard value.utf8.count <= 65_536 else { throw ContextIssue.size }
        let cleaned = try ContextIO.check(value)
        let id = UUID()
        return ContextItem(id: id, title: "Вставлений текст · " + id.uuidString.prefix(5),
                           kind: .text, location: "", pasted: cleaned)
    }
}

private enum ContextIssue: LocalizedError {
    case scope, invalidLink, size, type, secret, emptyFolder, empty, pdf
    var errorDescription: String? {
        switch self {
        case .scope: return "Оберіть доступний документ або окрему локальну папку без псевдонімів і файлових посилань."
        case .invalidLink: return "Додайте HTTPS-адресу без облікових даних, параметрів, фрагмента й секретів."
        case .size: return "Вкладення перевищує ліміт. Спробуйте коротший текст або менший документ."
        case .type: return "Підтримуються Markdown, package.json, текст UTF-8 або UTF-16 з BOM і PDF з текстовим шаром."
        case .secret: return "У вкладенні є ознаки секретів. Виберіть очищений документ."
        case .emptyFolder: return "У папці немає доступних документів для вкладення. Для пошуку в коді виберіть «+ → Закріпити папку проєкту…»."
        case .empty: return "Текст порожній або недоступний."
        case .pdf: return "Потрібен PDF із доступним для копіювання текстовим шаром без шифрування."
        }
    }
}

private enum ContextIO {
    static let types: Set<String> = ["txt", "text", "md", "mdx", "markdown", "rst", "adoc", "pdf"]
    static let excluded: Set<String> = [
        "node_modules", "vendor", "target", "build", "dist", "deriveddata", "backups", "secrets",
        "credentials", "certificates", "keys", "cache", "logs", "keychains", "venv", "bower_components"
    ]
    private static func supported(_ file: URL) -> Bool {
        types.contains(file.pathExtension.lowercased()) || file.lastPathComponent == "package.json"
    }
    static func requireAllowed(_ file: URL) throws {
        guard ContextFilter.allowed([file], root: file.deletingLastPathComponent()).contains(file.path)
        else { throw ContextIssue.scope }
    }

    static func canonical(_ url: URL) throws -> URL {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { throw ContextIssue.scope }
        let name = url.standardizedFileURL.path
        guard !name.contains("\0"), let resolved = realpath(name, nil) else { throw ContextIssue.scope }
        defer { free(resolved) }
        let physical = String(cString: resolved)
        guard physical == name || ((name.hasPrefix("/var/") || name.hasPrefix("/tmp/")) && physical == "/private" + name)
        else { throw ContextIssue.scope }
        let file = URL(fileURLWithPath: physical)
        let home = NSHomeDirectory()
        guard file.pathComponents.count > 3, ![home, home + "/Documents", home + "/Desktop", home + "/Downloads",
                "/private/var/folders"].contains(physical),
              !physical.hasPrefix(home + "/Library/"), !physical.hasPrefix("/System/"), !physical.hasPrefix("/Library/"),
              !file.pathComponents.contains(where: { $0.hasPrefix(".") || excluded.contains($0.lowercased()) }),
              let flags = try? file.resourceValues(forKeys: [.volumeIsLocalKey,.isAliasFileKey,.isHiddenKey,.isPackageKey]),
              flags.volumeIsLocal == true, flags.isAliasFile != true, flags.isHidden != true, flags.isPackage != true,
              !ResearchText.sensitive(file.lastPathComponent),
              file.lastPathComponent.rangeOfCharacter(from: .controlCharacters) == nil else { throw ContextIssue.scope }
        return file
    }

    static func documents(in folder: URL) throws -> (urls: [URL], truncated: Bool) {
        let root = try canonical(folder)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .volumeIsLocalKey]
        guard let listing = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { throw ContextIssue.scope }
        var result = [URL]()
        var truncated = false
        var visited = 0
        for case let url as URL in listing {
            try Task.checkCancellation()
            visited += 1
            if visited > 1200 { truncated = true; break }
            guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true else { continue }
            guard listing.level <= 8, url.path.hasPrefix(root.path + "/"),
                  !excluded.contains(url.lastPathComponent.lowercased()), !ResearchText.sensitive(url.lastPathComponent),
                  !ContextFilter.excludedName(url.lastPathComponent), info.volumeIsLocal == true, info.isAliasFile != true else {
                // skipDescendants on a non-directory can skip the following sibling directory on macOS.
                if info.isDirectory == true { listing.skipDescendants() }
                continue
            }
            if info.isRegularFile == true, supported(url) { result.append(url) }
        }
        let allowed = ContextFilter.allowed(result, root: root)
        let candidates = result.filter { allowed.contains($0.path) }
        return (Array(candidates.prefix(48)), truncated || candidates.count > 48)
    }

    struct Stamp: Equatable {
        let inode: ino_t
        let size: off_t
        let seconds, nanos: Int
        let device: dev_t
    }
    private static func stamp(_ attrs: stat, pdf: Bool) throws -> Stamp {
        guard attrs.st_mode & S_IFMT == S_IFREG, attrs.st_nlink == 1,
              attrs.st_flags & UInt32(SF_DATALESS) == 0 else { throw ContextIssue.scope }
        guard attrs.st_size > 0 else { throw ContextIssue.empty }
        guard attrs.st_size <= (pdf ? 8_388_608 : 524_288) else { throw ContextIssue.size }
        return Stamp(inode: attrs.st_ino, size: attrs.st_size, seconds: attrs.st_ctimespec.tv_sec,
                     nanos: attrs.st_ctimespec.tv_nsec, device: attrs.st_dev)
    }

    static func metadata(_ url: URL) throws -> Stamp {
        let file = try canonical(url)
        let ext = file.pathExtension.lowercased()
        guard supported(file) else { throw ContextIssue.type }
        var attrs = stat()
        guard lstat(file.path, &attrs) == 0, access(file.path, R_OK) == 0 else { throw ContextIssue.scope }
        return try stamp(attrs, pdf: ext == "pdf")
    }

    static func check(_ text: String) throws -> String {
        guard !text.contains("\0"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ContextIssue.empty }
        guard !ResearchText.sensitive(text) else { throw ContextIssue.secret }
        return text
    }

    struct Document {
        let stamp: Stamp
        let pages: [String]
    }
    static func load(_ url: URL) throws -> Document {
        try Task.checkCancellation()
        let expected = try metadata(url)
        let pdf = url.pathExtension.lowercased() == "pdf"
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw ContextIssue.scope }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, try stamp(attrs, pdf: pdf) == expected,
              let bytes = try file.read(upToCount: Int(expected.size)), bytes.count == Int(expected.size),
              fstat(fd, &attrs) == 0, try stamp(attrs, pdf: pdf) == expected else { throw ContextIssue.scope }
        if pdf {
            guard bytes.starts(with: "%PDF-".utf8), let document = PDFDocument(data: bytes),
                  !document.isEncrypted, !document.isLocked, document.allowsCopying else { throw ContextIssue.pdf }
            guard document.pageCount <= 100 else { throw ContextIssue.size }
            var pages = [String]()
            var total = 0
            for i in 0..<document.pageCount {
                try Task.checkCancellation()
                let text = document.page(at: i)?.string ?? ""
                total += text.utf8.count
                guard total <= 524_288 else { throw ContextIssue.size }
                pages.append(text)
            }
            guard pages.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw ContextIssue.pdf }
            _ = try check(pages.joined(separator: "\n"))
            return Document(stamp: expected, pages: pages)
        }
        let bom = bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF])
        guard let text = String(data: bytes, encoding: bom ? .utf16 : .utf8) else { throw ContextIssue.type }
        return Document(stamp: expected, pages: [try check(text)])
    }
}

/// The index lives in this actor and is discarded on reset. File contents are never serialized.
actor AttachmentReader {
    private struct Passage {
        let text, lower: String
        let page, line: Int
    }
    private struct Index {
        var stamp: ContextIO.Stamp?
        var passages = [Passage]()
        var truncated = false
        var size = 0

        init(pages: [String], stamp: ContextIO.Stamp? = nil) {
            self.stamp = stamp
            var chunks = [Passage]()
            var stopped = false
            for (page, body) in pages.enumerated() {
                size += body.utf8.count
                var line = 0
                body.enumerateLines { raw, stop in
                    line += 1
                    var remaining = raw.trimmingCharacters(in: .whitespacesAndNewlines)[...]
                    while !remaining.isEmpty {
                        if chunks.count >= 3000 || Task.isCancelled { stopped = true; stop = true; return }
                        var end = remaining.prefix(205).endIndex
                        if end < remaining.endIndex, let split = remaining[..<end].lastIndex(where: \.isWhitespace),
                           remaining.distance(from: remaining.startIndex, to: split) > 120 {
                            end = remaining.index(after: split)
                        }
                        let text = remaining[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                        remaining = remaining[end...]
                        if !text.isEmpty {
                            chunks.append(Passage(text: text, lower: text.lowercased(), page: page + 1, line: line))
                        }
                    }
                }
                if stopped { break }
            }
            passages = chunks
            truncated = stopped
        }
    }

    private var cache = [String: Index]()
    private(set) var notices = [String]()

    func reset() {
        cache.removeAll()
        notices.removeAll()
    }

    func search(_ query: String, items: [ContextItem]) async -> [SourceHit] {
        notices = []
        guard !items.isEmpty else { reset(); return [] }
        let raw = String(query.prefix(1200))
        guard !ResearchText.sensitive(raw) else { return [] }
        let summary = raw.isEmpty || raw.range(of: #"(?i)(summari[sz]|summary|overview|key points|what is in|підсум|огляд|про що|коротко|стисло|узагальн|головне|зміст)"#,
                                              options: .regularExpression) != nil
        let words = ResearchText.terms(raw).filter { !["attachment", "attached", "document", "вкладення", "документ", "файлі"].contains($0) }
        var result = [SourceHit]()
        var retained = [String: Index]()
        var readBytes = 0, indexedBytes = 0
        var limited = items.count > 24
        for item in items.prefix(24) {
            if Task.isCancelled { return [] }
            do {
                switch item.kind {
                case .link:
                    let link = try ContextItem.link(item.location)
                    let matches = words.contains { link.location.lowercased().contains($0) }
                    result.append(SourceHit(title: link.title, detail: "HTTPS-посилання. Вміст сторінки не завантажувався.",
                                            location: link.location, score: matches ? 0.62 : 0.28, contextID: item.id))
                case .text:
                    guard let body = item.pasted else { throw ContextIssue.empty }
                    let index = Index(pages: [body])
                    if index.truncated { limited = true }
                    let meeting = item.source == .plaud && raw.range(of:#"(?i)(обговор|домовил|що виріш|зустріч|транскри|meeting|discuss|transcript)"#,options:.regularExpression) != nil
                    let ranked = Self.rank(index,title:item.title,location:"",id:item.id,words:words,summary:summary || meeting)
                    result += ranked.map { hit in
                        var match = hit
                        match.imported = item.source
                        return match
                    }
                case .file, .folder:
                    let path = try ContextIO.canonical(URL(fileURLWithPath: item.location))
                    var files = [path]
                    if item.kind == .folder {
                        let list = try ContextIO.documents(in: path)
                        files = list.urls
                        if list.truncated { limited = true }
                        if files.isEmpty { throw ContextIssue.emptyFolder }
                    } else {
                        try ContextIO.requireAllowed(path)
                    }
                    var skipped = false
                    for file in files {
                        if Task.isCancelled { return [] }
                        guard retained.count < 72, indexedBytes < 5_242_880 else { limited = true; break }
                        guard retained[file.path] == nil else { continue }
                        do {
                            let stamp = try ContextIO.metadata(file)
                            guard readBytes + Int(stamp.size) <= 33_554_432 else { limited = true; continue }
                            readBytes += Int(stamp.size)
                            let index: Index
                            if let old = cache[file.path], old.stamp == stamp {
                                index = old
                            } else {
                                let loaded = try ContextIO.load(file)
                                index = Index(pages: loaded.pages, stamp: loaded.stamp)
                            }
                            if index.truncated { limited = true }
                            retained[file.path] = index
                            indexedBytes += index.size
                            result += Self.rank(index, title: file.lastPathComponent, location: file.path, id: item.id,
                                                words: words, summary: summary)
                        } catch {
                            if item.kind == .file { throw error }
                            skipped = true
                        }
                    }
                    if skipped { notice("Пропущено недоступні, захищені, завеликі або порожні документи в папці.") }
                }
            } catch {
                notice((error as? ContextIssue)?.errorDescription ?? "Не вдалося прочитати вкладення.")
            }
        }
        if Task.isCancelled { return [] }
        cache = retained
        if limited { notice("Досягнуто ліміту вкладень. Виберіть меншу папку або коротший документ.") }
        let ordered = result.sorted { $0.score > $1.score }
        // Give different documents a chance to contribute before adding second passages.
        var sources = Set<String>()
        var unique = [SourceHit](), rest = [SourceHit]()
        for hit in ordered {
            let location = hit.location.isEmpty ? hit.contextID?.uuidString ?? hit.title : hit.location
            if sources.insert(location).inserted { unique.append(hit) } else { rest.append(hit) }
        }
        return Array((unique + rest).prefix(8))
    }

    private func notice(_ text: String) {
        if !notices.contains(text) { notices.append(text) }
    }

    private static func rank(_ index: Index, title: String, location: String, id: UUID,
                             words: [String], summary: Bool) -> [SourceHit] {
        let pdf = location.lowercased().hasSuffix(".pdf")
        let nameMatch = words.contains { title.lowercased().contains($0) }
        var ranked = [(Int, Double)]()
        for (position, passage) in index.passages.enumerated() {
            if Task.isCancelled { return [] }
            let count = words.filter { passage.lower.contains($0) }.count
            var relevance = 0.0
            if count > 0 {
                relevance = 0.70 + 0.25 * Double(count) / Double(max(1, words.count))
                if nameMatch { relevance += 0.03 }
            } else if nameMatch || summary || words.isEmpty {
                relevance = nameMatch ? 0.64 : 0.50
                if passage.text.count >= 28 { relevance += 0.04 }
                if passage.lower.hasPrefix("#") { relevance += 0.06 }
            } else { continue }
            ranked.append((position, relevance))
        }
        ranked.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        var used = Set<Int>()
        var hits = [SourceHit]()
        for (n, score) in ranked {
            guard used.insert(n).inserted else { continue }
            let item = index.passages[n]
            var text = item.text
            if text.count < 85, n + 1 < index.passages.count, index.passages[n + 1].page == item.page,
               !used.contains(n + 1) {
                text += " " + index.passages[n + 1].text
                used.insert(n + 1)
            }
            guard let detail = ResearchText.snippet(text), !hits.contains(where: { $0.detail == detail }) else { continue }
            let suffix = pdf ? " · с. \(item.page)" : " · ряд. \(item.line)"
            let label = title + suffix
            guard !hits.contains(where: { $0.title == label }) else { continue }
            hits.append(SourceHit(title: label, detail: detail, location: location, score: score,
                                  line: pdf ? nil : item.line, contextID: id))
            if hits.count == 2 { break }
        }
        return hits
    }
}
