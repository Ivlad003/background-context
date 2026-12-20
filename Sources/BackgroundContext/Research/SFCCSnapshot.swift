import Foundation
import SQLite3
import Darwin

/// A separately authorized local source. Never invoke it in response to a failed live request.
enum SFCCSnapshot {
    struct Profile {
        let project: String
        let site: String
        let space: String
        let spaceID: String

        init?(_ env: [String: String]) {
            guard let path = env["BC_SFCC_ROOT"], path.hasPrefix("/"), path != "/",
                  let host = env["BC_CONFLUENCE_SITE"],
                  host.range(of: #"\A[a-z0-9][a-z0-9-]{0,61}[a-z0-9]?\z"#, options: .regularExpression) != nil,
                  !host.hasSuffix("-"),
                  let key = env["BC_CONFLUENCE_SPACE"],
                  key.range(of: #"\A[A-Za-z0-9_-]{1,64}\z"#, options: .regularExpression) != nil,
                  let id = env["BC_CONFLUENCE_SPACE_ID"],
                  id.range(of: #"\A[1-9][0-9]{0,21}\z"#, options: .regularExpression) != nil else { return nil }
            project = path
            site = host
            space = key
            spaceID = id
        }
    }

    private static let profile = Profile(ProcessInfo.processInfo.environment)
    static let maxAgeHours = 72
    private static let lifetime = TimeInterval(maxAgeHours * 3600)
    private static let database = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".multica/context/sfcc/current.sqlite")

    enum Failure: LocalizedError, Equatable {
        case denied, missing, unsafe, invalid, expired, changed
        var errorDescription: String? {
            switch self {
            case .denied: "Пошук у копії Confluence потребує окремого дозволу в проєкті SFCC."
            case .missing: "Локальна копія Confluence недоступна. Перевірте результат синхронізації SFCC."
            case .unsafe: "Не вдалося підтвердити приватний доступ до локальної копії SFCC."
            case .invalid: "Не вдалося перевірити формат, індекс або простір локальної копії."
            case .expired: "Потрібна свіжа копія Confluence. Допустимий вік — до \(SFCCSnapshot.maxAgeHours) год."
            case .changed: "Копія SFCC змінилася під час пошуку. Повторіть запит."
            }
        }
    }

    static func accepts(_ root: URL) -> Bool {
        guard let project = profile?.project else { return false }
        return root.isFileURL && root.host.map({ $0.isEmpty || $0 == "localhost" }) != false
            && root.path == project && ResearchEngine.physicalRoot(root)?.path == project
    }

    static func search(_ text: String, root: URL, permitted: Bool) async throws -> [SourceHit] {
        try Task.checkCancellation()
        guard let profile, permitted, accepts(root) else { throw Failure.denied }
        let hits = try read(text, file: database, now: Date(), profile: profile)
        guard accepts(root) else { throw Failure.changed }
        try Task.checkCancellation()
        return hits
    }

    #if DEBUG
    /// Synthetic fixtures only, outside the production location. No configurable DB in release.
    static func testSearch(_ text: String, fixture: URL, now: Date) throws -> [SourceHit] {
        guard fixture.isFileURL, fixture.lastPathComponent == "current.sqlite",
              let temp = ResearchEngine.physicalRoot(FileManager.default.temporaryDirectory),
              let folder = ResearchEngine.physicalRoot(fixture.deletingLastPathComponent()),
              folder.path.hasPrefix(temp.path + "/") else { throw Failure.denied }
        guard let demo = Profile(["BC_SFCC_ROOT": folder.path, "BC_CONFLUENCE_SITE": "example",
                                  "BC_CONFLUENCE_SPACE": "DEMO", "BC_CONFLUENCE_SPACE_ID": "12345"]) else { throw Failure.invalid }
        return try read(text, file: folder.appending(path: "current.sqlite"), now: now, profile: demo)
    }
    #endif

    private struct Info: Decodable {
        struct Counts: Decodable { let pages: Int; let jira: Int }
        let ready: Bool
        let scope: String
        let completed: String
        let started: String
        let counts: Counts
        let indexed: Int
    }

    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let bytes: off_t
        let modified: Date
    }

    /// The publisher installs a completed file by rename. Only an isolated, private
    /// regular file with no sidecars is safe to read in SQLite immutable mode.
    private static func verify(_ file: URL, now: Date) throws -> Identity {
        let directory = file.deletingLastPathComponent()
        var folder = stat()
        var item = stat()
        guard lstat(directory.path, &folder) == 0, lstat(file.path, &item) == 0 else { throw Failure.missing }
        guard ResearchEngine.physicalRoot(directory)?.path == directory.path,
              folder.st_uid == getuid(), folder.st_mode & S_IFMT == S_IFDIR,
              folder.st_mode & 0o077 == 0, item.st_uid == getuid(),
              item.st_mode & S_IFMT == S_IFREG, item.st_mode & 0o077 == 0,
              item.st_nlink == 1, item.st_size > 0, item.st_size <= 2_147_483_648
        else { throw Failure.unsafe }
        for suffix in ["-wal", "-shm", "-journal"] {
            var side = stat()
            guard lstat(file.path + suffix, &side) == -1 && errno == ENOENT else { throw Failure.unsafe }
        }
        let modified = Date(timeIntervalSince1970: Double(item.st_mtimespec.tv_sec))
        guard (0...lifetime).contains(now.timeIntervalSince(modified)) else { throw Failure.expired }
        return Identity(device: item.st_dev, inode: item.st_ino, bytes: item.st_size, modified: modified)
    }

    private static func sensitive(_ value: String) -> Bool {
        ResearchText.sensitive(value) || value.range(of: #"(?i)\btoken\s*[:=]"#, options: .regularExpression) != nil
    }

    private static func queryTerms(_ text: String) -> [String] {
        guard text.utf8.count <= 4_800, !sensitive(text),
              text.range(of: #"(?i)(?:\bconfluence(?:\s+page)?\s*#?\s*\d+|/wiki/|[?&]pageid=)"#,
                         options: .regularExpression) == nil else { return [] }
        let ignored: Set<String> = ["confluence", "wiki", "page", "pages", "конфлюенс", "сторінка",
                                    "сторінку", "сторінки", "документація", "документації"]
        return ResearchText.terms(text).compactMap { word -> String? in
            let value = word.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
            return value.count >= 3 && !ignored.contains(value) ? value : nil
        }
    }

    private static func read(_ text: String, file: URL, now: Date, profile: Profile) throws -> [SourceHit] {
        let terms = queryTerms(text)
        guard !terms.isEmpty else { return [] }
        let identity = try verify(file, now: now)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_PRIVATECACHE | SQLITE_OPEN_NOFOLLOW
        let result = sqlite3_open_v2(file.absoluteString + "?mode=ro&immutable=1", &handle, flags, nil)
        defer { if let handle { sqlite3_close_v2(handle) } }
        guard result == SQLITE_OK, let db = handle, sqlite3_db_readonly(db, "main") == 1 else {
            throw Failure.unsafe
        }
        sqlite3_progress_handler(db, 1_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 16_777_216)
        let memoryOnly = "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY;"
        guard sqlite3_exec(db, memoryOnly, nil, nil, nil) == SQLITE_OK else { throw Failure.unsafe }
        let date = try validate(db: db, now: now, profile: profile)
        let hits = try find(db: db, terms: terms, date: date, profile: profile)
        try Task.checkCancellation()
        guard try verify(file, now: now) == identity else { throw Failure.changed }
        return hits
    }

    private static func statement(_ sql: String, db: OpaquePointer) throws -> OpaquePointer {
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &pointer, nil) == SQLITE_OK, let pointer else { throw Failure.invalid }
        guard sqlite3_stmt_readonly(pointer) == 1 else { sqlite3_finalize(pointer); throw Failure.unsafe }
        return pointer
    }
    private static func string(_ row: OpaquePointer, _ column: Int32) -> String {
        guard let bytes = sqlite3_column_text(row, column) else { return "" }
        let count = Int(sqlite3_column_bytes(row, column))
        guard count <= 65_536 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    private static func validate(db: OpaquePointer, now: Date, profile: Profile) throws -> String {
        // No views, attached DBs, extension loading or dynamic SQL.
        let schema = try statement("""
        SELECT count(*) FROM sqlite_schema WHERE type='table' AND (
            (name='info' AND lower(sql) LIKE 'create table info(%') OR
            (name='records' AND lower(sql) LIKE 'create table records(%') OR
            (name='search' AND replace(lower(sql),' ','')='createvirtualtablesearchusingfts5(ref,title,body)'))
        """, db: db)
        defer { sqlite3_finalize(schema) }
        guard sqlite3_step(schema) == SQLITE_ROW, sqlite3_column_int(schema, 0) == 3 else { throw Failure.invalid }
        let info = try statement("SELECT value FROM info LIMIT 2", db: db)
        defer { sqlite3_finalize(info) }
        guard sqlite3_step(info) == SQLITE_ROW,
              let metadata = try? JSONDecoder().decode(Info.self, from: Data(string(info, 0).utf8)),
              sqlite3_step(info) == SQLITE_DONE,
              metadata.ready, metadata.scope == profile.space, metadata.counts.pages > 0, metadata.counts.jira > 0
        else { throw Failure.invalid }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let start = iso.date(from: metadata.started), let finish = iso.date(from: metadata.completed),
              start <= finish, (0...lifetime).contains(now.timeIntervalSince(start)),
              (0...lifetime).contains(now.timeIntervalSince(finish)) else { throw Failure.expired }
        let counts = try statement("""
        SELECT (SELECT count(*) FROM records), (SELECT count(*) FROM search),
               (SELECT count(*) FROM records WHERE kind='page')
        """, db: db)
        defer { sqlite3_finalize(counts) }
        guard sqlite3_step(counts) == SQLITE_ROW,
              Int(sqlite3_column_int64(counts, 0)) == metadata.indexed,
              Int(sqlite3_column_int64(counts, 1)) == metadata.indexed,
              Int(sqlite3_column_int64(counts, 2)) == metadata.counts.pages
        else { throw Failure.invalid }
        return String(finish.ISO8601Format().prefix(16)).replacingOccurrences(of: "T", with: " ") + " UTC"
    }

    private static func find(db: OpaquePointer, terms: [String], date: String, profile: Profile) throws -> [SourceHit] {
        // Only the plain-text index supplies excerpts. Extract only provenance from raw JSON.
        let sql = """
        SELECT r.id, r.title, snippet(search,2,'','','…',24), r.updated,
               json_extract(r.raw,'$.spaceId'), json_extract(r.raw,'$.status'),
               json_extract(r.raw,'$.id'), search.title, search.ref
        FROM search JOIN records AS r ON r.rowid=search.rowid
        WHERE search MATCH ?1 AND r.kind='page' AND r.source='' AND r.state=''
        ORDER BY bm25(search,0.0,6.0,1.0), r.id LIMIT 32
        """
        let statement = try statement(sql, db: db)
        defer { sqlite3_finalize(statement) }
        let literal = terms.map { "\"\($0)\"" }.joined(separator: " OR ")
        let query = "{title body} : (" + literal + ")"
        guard sqlite3_bind_text(statement, 1, query, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
        else { throw Failure.invalid }
        var output = [SourceHit]()
        while true {
            try Task.checkCancellation()
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw Failure.invalid }
            let id = string(statement, 0)
            let title = string(statement, 1)
            guard id.range(of: #"\A[1-9][0-9]{0,21}\z"#, options: .regularExpression) != nil,
                  string(statement, 4) == profile.spaceID, string(statement, 5) == "current",
                  string(statement, 6) == id, string(statement, 7) == title,
                  string(statement, 8).trimmingCharacters(in: .whitespaces) == id else { throw Failure.invalid }
            let excerpt = string(statement, 2)
            guard !sensitive(title), !sensitive(excerpt),
                  let heading = ResearchText.snippet(title), let body = ResearchText.snippet(excerpt) else { continue }
            func normalized(_ value: String) -> String {
                " " + value.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
            }
            let head = normalized(heading)
            let content = head + normalized(body)
            let matches = terms.filter { content.contains(" " + $0 + " ") }
            let titleHit = matches.contains { head.contains(" " + $0 + " ") }
            guard !matches.isEmpty, matches.count >= min(2, terms.count) || titleHit else { continue }
            let coverage = Double(matches.count) / Double(terms.count)
            let score = min(0.98, 0.47 + 0.36 * coverage + (titleHit ? 0.14 : 0))
            let updated = String(string(statement, 3).prefix(10))
            let stamp = updated.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
                ? "Оновлено \(updated) · " : ""
            output.append(SourceHit(title: "Confluence · копія \(date) · \(heading)", detail: stamp + body,
                                    location: "https://\(profile.site).atlassian.net/wiki/spaces/\(profile.space)/pages/" + id,
                                    score: score))
        }
        // SQLite bm25 rank is retained for ties.
        return Array(output.sorted { $0.score > $1.score }.prefix(5))
    }
}
