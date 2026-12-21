import Foundation

/// Text rules for live hints only. They never change a chat query, an index or an outbound request.
enum HintText {
    // Spoken filler carries no topic. Without this list two such words in one note would look like a match.
    private static let filler = Set("""
        давайте давай подивимось подивимося подивитись думаю гадаю здається окей добре гаразд значить взагалі просто можемо
        будемо можна мабуть напевно напевне насправді загалом наприклад тобто типу якось трохи дуже більше менше
        всім всіх усім мене тебе його неї них вами нами свій своя своє свої цього цьому цієї тоді потім спочатку
        сьогодні завтра вчора тиждень тижня наступний наступного наступному минулий минулого зараз вже ще
        дякую привіт вітаю бувай побачення чують чути чуєте видно бачите бачу знаю знаєш знаєте розумію зрозуміло
        хочу хочемо треба потрібно маємо мають було були буде будуть робити робимо зробити зробимо візьме взяти
        okay yeah yes right well just really maybe think guess going gonna want wanted let lets got get gets make makes
        know take takes look looks see seems still also now then next last week today tomorrow yesterday thanks thank
        everyone everybody guys hear heard hello bye have has had not but you your they them their this that these those
        all one two some any will would can could should shall may might must been being was were did does done
        very much many more most less least than too only even ever never again here there out off over under
        isn don doesn didn wasn weren aren couldn shouldn wouldn won hasn haven
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let opener = try! NSRegularExpression(pattern: #"(?i)(?:^|[.!…]\s+)(?:(?:а|і|й|ну|так|окей|ok|okay|so|and|but)[, ]+)*(?:чому|навіщо|нащо|як|який|яка|яке|які|яким|якою|яких|де|куди|звідки|коли|скільки|хто|кого|кому|чий|чи|що|why|how|what|where|when|which|who|whose|does|do|did|is|are|was|were|can|could|should|shall|will|would|have|has)(?![\p{L}\p{N}])"#)

    /// Speech recognition usually keeps the question mark. The opening words cover a dropped one.
    static func isQuestion(_ text: String) -> Bool {
        if text.contains("?") { return true }
        return opener.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Ukrainian words are matched by prefix, so a shorter stem also finds the other case endings.
    static func stem(_ word: String) -> String {
        guard !word.allSatisfy(\.isASCII), !word.contains(where: \.isNumber) else { return word }
        if word.count >= 7 { return String(word.dropLast(2)) }
        if word.count >= 5 { return String(word.dropLast(1)) }
        return word
    }

    static func terms(_ text: String) -> [String] {
        var seen = Set<String>()
        // A word of the bilingual vocabulary stays whole, or its stem would count as a second concept.
        return ResearchText.terms(text).filter { !filler.contains($0) }
            .map { LocalConcepts.entry($0) == nil ? stem($0) : $0 }.filter { seen.insert($0).inserted }
    }

    private static let marker = try! NSRegularExpression(pattern: #"^(?:#{1,6}\s+|>\s*|[-*+]\s+(?:\[[ xX]\]\s+)?|\d{1,3}[.)]\s+)+"#)
    private static let link = try! NSRegularExpression(pattern: #"!?\[([^\]]*)\]\([^)]*\)"#)

    /// Plain words of one Markdown row. An empty result means the row has nothing to show.
    static func clean(_ row: String) -> String {
        var text = row.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") {
            let cells = text.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { return "" }
            text = cells.joined(separator: " · ")
        }
        text = marker.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        text = link.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
        for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let stop = try! NSRegularExpression(pattern: #"(?<=[.!?;…])\s+"#)

    /// Sentences and table cells of one row, none longer than about 260 characters.
    static func sentences(_ row: String) -> [String] {
        let line = row.trimmingCharacters(in: .whitespaces)
        let cells = line.hasPrefix("|") ? line.split(separator: "|").map(String.init) : [line]
        var result = [String]()
        for cell in cells {
            let marked = stop.stringByReplacingMatches(in: cell, range: NSRange(cell.startIndex..., in: cell), withTemplate: "\n")
            for sentence in marked.split(separator: "\n") {
                var piece = ""
                for word in sentence.split(whereSeparator: \.isWhitespace) {
                    if piece.count + word.count > 260, !piece.isEmpty { result.append(piece); piece = "" }
                    piece += (piece.isEmpty ? "" : " ") + word
                }
                if piece.contains(where: \.isLetter) { result.append(piece) }
            }
        }
        return result
    }

    /// A list of codes, paths or mappings holds the words of a question but explains nothing.
    static func readsAsProse(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= 4 else { return false }
        let plain = words.filter { word in
            let core = word.trimmingCharacters(in: .punctuationCharacters)
            return !core.isEmpty && core.allSatisfy { $0.isLetter || $0 == "’" || $0 == "'" || $0 == "-" } &&
                !(core.count > 1 && core.allSatisfy(\.isUppercase))
        }
        return Double(plain.count) >= 0.6 * Double(words.count)
    }

    /// The section name first, then the rows as they stand in the file.
    static func excerpt(heading: String?, rows: [String], limit: Int = 300) -> String? {
        let body = rows.filter { !ResearchText.sensitive($0) }.map(clean).filter { !$0.isEmpty }
        guard !body.isEmpty else { return nil }
        var text = body.joined(separator: " ")
        guard readsAsProse(text) else { return nil }
        if let heading, !ResearchText.sensitive(heading) {
            let name = clean(heading)
            if !name.isEmpty, name != body[0] { text = String(name.prefix(48)) + ": " + text }
        }
        return text.count > limit ? text.prefix(limit - 1) + "…" : text
    }

    /// The user's own notes and decisions answer a meeting question more often than a reference page.
    static func isNote(_ path: String) -> Bool {
        let lower = path.lowercased()
        return ["note", "meeting", "call", "decision", "adr", "нотат", "зустріч", "рішен", "дзвін"].contains(where: lower.contains)
    }
}
