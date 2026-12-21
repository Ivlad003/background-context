import Foundation
import SQLite3

/// Contentless, private to one ResearchCorpus. Keep postings in RAM, not a project database
/// or a duplicate of the source files. Reading the actual text requires a fresh policy check.
final class LocalIndex {
    private var db: OpaquePointer?
    private var insert: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init?() {
        guard sqlite3_open(":memory:", &db) == SQLITE_OK,
              sqlite3_exec(db, """
                PRAGMA temp_store=MEMORY;
                CREATE VIRTUAL TABLE corpus USING fts5(path, symbols, body, content='');
                BEGIN;
                """, nil, nil, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "INSERT INTO corpus(rowid,path,symbols,body) VALUES(?,?,?,?)",
                                 -1, &insert, nil) == SQLITE_OK else { return nil }
    }

    deinit {
        sqlite3_finalize(insert)
        sqlite3_close_v2(db)
    }

    func add(id: Int, path: String, document: Bool, text: String) -> Bool {
        let symbols = document ? "" : CodeWords.symbols(text)
        defer {
            sqlite3_reset(insert)
            sqlite3_clear_bindings(insert)
        }
        return sqlite3_bind_int64(insert, 1, Int64(id + 1)) == SQLITE_OK &&
            sqlite3_bind_text(insert, 2, CodeWords.separate(path), -1, transient) == SQLITE_OK &&
            sqlite3_bind_text(insert, 3, symbols, -1, transient) == SQLITE_OK &&
            sqlite3_bind_text(insert, 4, text, -1, transient) == SQLITE_OK &&
            sqlite3_step(insert) == SQLITE_DONE
    }

    func finish() -> Bool {
        sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK
    }

    /// Weighted lexical candidate generation. One file may match a concept in headings,
    /// identifiers or body text. Grouping by file here prevents a single long file flooding the reranker.
    func ranked(_ variants: [String], symbolsOnly: Bool = false, stems: Bool = false) -> [Int] {
        guard let expression = Self.expression(variants, symbolsOnly:symbolsOnly, stems:stems) else { return [] }
        return rows("SELECT rowid FROM corpus WHERE corpus MATCH ? ORDER BY bm25(corpus,5.0,9.0,1.0), rowid LIMIT 200", expression)
    }

    /// Every file that holds one of the spellings, unranked. A hint counts them to tell a rare word from a common one.
    func holders(_ variants: [String], stems: Bool) -> Set<Int> {
        guard let expression = Self.expression(variants, symbolsOnly:false, stems:stems) else { return [] }
        return Set(rows("SELECT rowid FROM corpus WHERE corpus MATCH ? LIMIT 20000", expression))
    }

    private static func expression(_ variants: [String], symbolsOnly: Bool, stems: Bool) -> String? {
        let phrases = variants.prefix(64).compactMap { raw -> String? in
            guard raw.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
            let phrase = "\"" + raw.replacingOccurrences(of:"\"", with:"\"\"") + "\""
            // A hint plan holds Ukrainian stems. Match them as prefixes, as the row matcher does.
            return stems && !raw.allSatisfy(\.isASCII) && !raw.contains(" ") ? phrase + " *" : phrase
        }
        guard !phrases.isEmpty else { return nil }
        return (symbolsOnly ? "symbols : (" : "(") + phrases.joined(separator: " OR ") + ")"
    }

    private func rows(_ query: String, _ expression: String) -> [Int] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_text(statement, 1, expression, -1, transient) == SQLITE_OK else { return [] }
        var ids = [Int]()
        while !Task.isCancelled && sqlite3_step(statement) == SQLITE_ROW {
            ids.append(Int(sqlite3_column_int64(statement, 0)) - 1)
        }
        return ids
    }
}

enum CodeWords {
    private static let boundaries = try! NSRegularExpression(
        pattern: #"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])|[_./-]+"#
    )
    private static let declaration = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:(?:export|default|public|private|internal|open|fileprivate|static|final|override|async|nonisolated|abstract|declare|mutating|suspend|pub|inline|protected)[ \t]+)*(func|function|struct|class|actor|enum|interface|def|fn|fun|protocol|typealias|type|const|let|var|trait|record)[ \t*]+([\p{L}_$][\p{L}\p{N}_$]*)"#
    )
    static func separate(_ value: String) -> String {
        boundaries.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: " ")
    }
    static func symbols(_ text: String) -> String {
        var symbols = ""
        declaration.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { result, _, stop in
            if Task.isCancelled || symbols.utf8.count >= 64_000 { stop.pointee = true; return }
            if let result, let span = Range(result.range(at: 2), in: text), span.lowerBound < span.upperBound {
                let name = String(text[span].prefix(160))
                symbols += name + " " + separate(name) + "\n"
            }
        }
        return symbols
    }
    static func defined(_ line: String) -> (name: String, callable: Bool)? {
        guard let match = declaration.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let kind = Range(match.range(at: 1), in: line), let token = Range(match.range(at: 2), in: line) else { return nil }
        let callable = ["func","function","def","fn","fun"].contains(String(line[kind])) || line.contains("=>")
        return (String(line[token]), callable)
    }
}
