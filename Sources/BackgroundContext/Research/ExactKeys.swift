import Foundation

extension ResearchText {
    // These constraints are for on-device evidence selection only. They never authorize a request.
    private static let keyPattern = try! NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{N}_])(?:(?:pr|pull[ \t]+request|пул[ \t]+реквест)[ \t]*#?[ \t]*([1-9][0-9]{0,7})|(?:confluence(?:[ \t]+page)?[ \t]*#?[ \t]*|wiki/spaces/[A-Z0-9_-]+/pages/)([1-9][0-9]{3,17})|([A-Z][A-Z0-9]{1,14}-[1-9][0-9]{0,8}))(?![\p{L}\p{N}_])"#
    )
    static func exactKeys(_ text: String) -> [String] {
        var keys = [String]()
        func append(_ value: String) {
            if !keys.contains(value), keys.count < 32 { keys.append(value) }
        }
        let query = String(text.prefix(4000))
        for m in keyPattern.matches(in: query, range: NSRange(query.startIndex..., in: query)) {
            if let r = Range(m.range(at: 1), in: query) { append("pr #" + query[r]) }
            else if let r = Range(m.range(at: 2), in: query) { append("confluence " + query[r]) }
            else if let r = Range(m.range(at: 3), in: query) { append(query[r].lowercased()) }
        }
        // A literal technical name with digits is a much stronger anchor than a topic such as PDP.
        // Keep ordinary version numbers and units (iOS 18, 30min, v2) out of this rule.
        for token in query.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" }) {
            guard (6...60).contains(token.count), token.first?.isLetter == true,
                  token.contains(where: \.isNumber), !token.contains("-"),
                  token.contains("_") || token.dropFirst().contains(where: \.isUppercase) ||
                  token.suffix(3).allSatisfy(\.isNumber) else { continue }
            append(token.lowercased())
        }
        return keys
    }

    static func includesKey(_ key: String, in text: String) -> Bool {
        keyRange(key, in:text) != nil
    }

    private static func keyRange(_ key: String, in text: String) -> Range<String.Index>? {
        guard !key.isEmpty, key.count <= 80 else { return nil }
        let lower = key.lowercased()
        let fragment: String
        if lower.hasPrefix("pr #") {
            fragment = #"(?:pr[ \t]*#?[ \t]*|pull[ \t]+request[ \t]*#?[ \t]*|пул[ \t]+реквест[ \t]*#?[ \t]*|pull/|#)"# +
                NSRegularExpression.escapedPattern(for: String(lower.dropFirst(4)))
        } else if lower.hasPrefix("confluence ") {
            fragment = NSRegularExpression.escapedPattern(for: String(lower.dropFirst(11)))
        } else {
            fragment = NSRegularExpression.escapedPattern(for: lower)
        }
        return text.range(of: #"(?i)(?<![\p{L}\p{N}_])"# + fragment + #"(?![\p{L}\p{N}_])"#,
                          options: .regularExpression)
    }

    /// Never truncate away the identifier which justified returning a long source row.
    static func excerpt(_ raw:String, keys:[String], symbols:Set<String>) -> String? {
        guard let ordinary = snippet(raw) else { return nil }
        guard raw.count > 210, !keys.isEmpty || !symbols.isEmpty else { return ordinary }
        let anchors = keys.isEmpty ? symbols.sorted() : keys
        if anchors.contains(where:{ includesKey($0,in:ordinary) }) { return ordinary }
        let compact = raw.split(whereSeparator: \.isWhitespace).joined(separator:" ")
        guard let range = anchors.compactMap({ keyRange($0,in:compact) }).first else { return ordinary }
        let start = compact.index(range.lowerBound,offsetBy:-64,limitedBy:compact.startIndex) ?? compact.startIndex
        let chunk = compact[start...]
        return (start == compact.startIndex ? "" : "…") + String(chunk.prefix(208)) + (chunk.count > 208 ? "…" : "")
    }
}
