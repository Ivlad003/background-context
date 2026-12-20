import Foundation

/// Session-only, user-reviewed extracts. The audio stream is already closed by the time
/// this value is built. No transcript, draft or model request is written by extraction.
struct MeetingReview {
    enum Kind: String, CaseIterable {
        case decision = "Рішення", action = "Дії", question = "Питання", other = "Інше"
        var icon: String {
            switch self {
            case .decision: return "checkmark.seal"
            case .action: return "checklist"
            case .question: return "questionmark.bubble"
            case .other: return "quote.bubble"
            }
        }
    }

    struct Item: Identifiable {
        let id = UUID()
        let source: TimedLine
        let original: String
        var kind: Kind
        var text: String
        var owner: String
        var due: String
        var included: Bool
        var byline: String { source.stamp + " · " + source.speaker }
        var details: String {
            var fields = [String]()
            if !owner.trimmed.isEmpty { fields.append("Відповідає · \(owner.trimmed)") }
            if !due.trimmed.isEmpty { fields.append("Строк · \(due.trimmed)") }
            return fields.joined(separator: " · ")
        }
        var edited: Bool { text.trimmed != original }
        var entry: String {
            let body = edited || source.rawSpeech != nil ? "Ред. · \(text.trimmed)" : "«\(original)»"
            return ["[\(byline)] \(kind.rawValue) · \(body)",details].filter { !$0.isEmpty }.joined(separator:"\n")
        }
        var issue: String? {
            if text.trimmed.isEmpty { return "Введіть текст або приберіть позначку." }
            if entry.count > 1200 { return "Скоротіть пункт до 1 200 знаків разом з підписом." }
            if entry != entry.withoutSecrets { return "Приберіть конфіденційні значення." }
            return nil
        }
    }

    let id = UUID()
    let projectID: UUID?
    let session: UUID
    let count: Int
    let overflow: Bool
    let range: String
    var title: String
    var items: [Item]

    init(transcript: [TimedLine], projectID: UUID?, session: UUID, overflow: Bool) {
        self.projectID = projectID
        self.session = session
        self.count = transcript.count
        self.overflow = overflow
        let start = transcript.first.map{ProjectMemory.stamp($0.time)} ?? ""
        let finish = transcript.last?.stamp ?? ""
        self.range = "\(start) – \(finish)"
        self.title = "Зустріч · \(start)"
        self.items = transcript.flatMap(Self.extract)
    }

    var selected: [Item] { items.filter(\.included) }
    // A second date need not supersede the first. Flag possible conflicts for review.
    var differentDates:[String] {
        var deadlines=[String:Set<String>]()
        for item in items where item.included && !item.due.trimmed.isEmpty {
            for key in ResearchText.exactKeys(item.text) {
                deadlines[key,default:[]].insert(item.due.trimmed.lowercased())
            }
        }
        return deadlines.compactMap{$0.value.count>1 ? $0.key.uppercased() : nil}.sorted()
    }
    var issue: String? {
        if title.trimmed.isEmpty || title.count > 120 || title.contains(where:\.isNewline) {
            return "Задайте назву до 120 знаків в один рядок."
        }
        if title != title.withoutSecrets { return "Приберіть конфіденційні значення з назви." }
        guard items.contains(where:\.included) else { return "Позначте хоча б один пункт." }
        for item in items where item.included {
            if let issue = item.issue { return issue }
        }
        return nil
    }
    var copyText: String {
        ([title.trimmed,range] + selected.map(\.entry)).joined(separator:"\n\n")
    }

    // Keep decisions separate from proposals and questions, even within a single utterance.
    // Unknown claims remain available in the original stream for manual inclusion.
    static func extract(_ line: TimedLine) -> [Item] {
        let text = line.text
        let full = NSRange(text.startIndex...,in:text)
        let pieces = Patterns.boundary.matches(in:text,range:full)
        var start = text.startIndex
        var sentences = [String]()
        for piece in pieces {
            guard let span = Range(piece.range,in:text) else {continue}
            sentences.append(String(text[start..<span.lowerBound]).trimmed)
            start = span.upperBound
        }
        sentences.append(String(text[start...]).trimmed)
        let split=sentences.flatMap { part -> [String] in
            guard !part.contains("?"),match(Patterns.uncertain,in:part)==nil,
                  part.range(of:#"(?i)\b(якщо|якби|коли|можливо|if|unless|when)\b"#,options:.regularExpression)==nil,
                  let comma=part.range(of:#",\s+(?="#+Patterns.name+#"\s+(?i:"# + Patterns.verb + #"|will)\b)"#,options:.regularExpression),
                  [.decision,.action].contains(category(String(part[..<comma.lowerBound]))) else {return [part]}
            return [String(part[..<comma.lowerBound]),String(part[comma.upperBound...])]
        }
        return split.filter { !$0.isEmpty }.map { segment in
            let kind = category(segment)
            let actionable = kind == .action || kind == .decision
            let owner = actionable ? explicitOwner(segment,source:line.source) : ""
            let due = actionable ? deadline(segment) : ""
            return Item(source:line,original:segment,kind:kind,text:segment,
                        owner:owner,due:due,included:kind != .other)
        }
    }

    private static func category(_ sentence: String) -> Kind {
        if sentence.contains("?") || match(Patterns.question,in:sentence) != nil { return .question }
        if match(Patterns.uncertain,in:sentence) != nil {
            // A decision *not* to do something differs from a decision still pending.
            if match(Patterns.negativeDecision,in:sentence) != nil {return .decision}
            return .other
        }
        if match(Patterns.decision,in:sentence) != nil { return .decision }
        if match(Patterns.action,in:sentence) != nil { return .action }
        return .other
    }

    private static func deadline(_ text:String) -> String {
        guard match(Patterns.negativeDecision,in:text) == nil else {return ""}
        let matches = Patterns.deadline.matches(in:text,range:NSRange(text.startIndex...,in:text))
        let dates = matches.compactMap { match -> String? in
            guard let span = Range(match.range,in:text) else {return nil}
            return String(text[span])
        }
        if dates.count == 1 {return dates[0]}
        // Preserve relative dates. Do not guess which of several dates applies to a task.
        if dates.count == 2, match(Patterns.moved,in:text) != nil,
           dates[1].lowercased().hasPrefix("на ") || dates[1].lowercased().hasPrefix("to ") {
            return dates[1]
        }
        return ""
    }

    private static func explicitOwner(_ text:String,source:VoiceSource) -> String {
        if let label = match(Patterns.assignee,in:text,group:1), !Patterns.pronouns.contains(label.lowercased()) { return label }
        if source == .microphone, match(Patterns.mine,in:text) != nil { return "Я" }
        guard let name = match(Patterns.person,in:text,group:1),
              !Patterns.pronouns.contains(name.lowercased()) else { return "" }
        return name
    }

    private static func match(_ re:NSRegularExpression,in text:String,group:Int=0) -> String? {
        guard let first = re.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),
              let span = Range(first.range(at:group),in:text) else {return nil}
        return String(text[span])
    }

    private enum Patterns {
        static let boundary = try! NSRegularExpression(pattern:#"(?<=[.!?;])\s+|[\r\n]+"#)
        static let question = try! NSRegularExpression(pattern:#"(?i)^\s*(чи\b|хто\b|який\b|коли\b|відкрите питання\b|open question\b|who\b|when\b|should we\b|do we\b|can we\b|have we\b)"#)
        static let uncertain = try! NSRegularExpression(pattern:#"(?i)\b(не|ще не|без рішення|можливо|може|немає|нема|якщо|пропоную|пропозиці\p{L}*|варто|варіант|обговорюємо|припустимо|могли б|not|never|haven['’]t|wasn['’]t|isn['’]t|don['’]t|didn['’]t|won['’]t|can['’]t|might|may|could|should|maybe|if|propose|suggest|tentative|pending|let['’]s)\b"#)
        static let negativeDecision = try! NSRegularExpression(pattern:#"(?i)^(?:ми\s+)?(?:вирішили|вирішено|домовилися|домовились|погодили|погоджено)\s+не\s+|^(?:we\s+)?(?:agreed|decided)\s+not\s+to\s+"#)
        static let moved = try! NSRegularExpression(pattern:#"(?i)\b(?:переносимо|перенесли|перенесено|moved|rescheduled|postponed)\b"#)
        static let decision = try! NSRegularExpression(pattern:#"(?i)\b(вирішили|вирішено|погодили|погоджено|узгодили|узгоджено|домовились|домовилися|затвердили|затверджено|ухвалили|ухвалено|прийняли рішення|переносимо|скасовуємо|перенесли|перенесено|фіксуємо|decided|agreed|approved|confirmed|rescheduled|final decision)\b|^(?i:рішення|decision)\s*[:—]"#)
        static let verb = #"(?:перевірить|перевірю|перевіримо|підготує|підготую|підготуємо|підтвердить|підтверджу|передасть|передам|передає|надішле|надішлю|відправить|додасть|додам|відповість|надам|надасть|оновить|оновлю|зробить|зроблю|завершить|завершу|створить|створю|візьме|беру|бере|уточнить|уточню|виправить|виправлю|покаже|покажу|протестує|скине|замерджить|відповідає за|має підготувати|має перевірити)"#
        static let action = try! NSRegularExpression(pattern:#"(?i)\b("# + verb + #"|треба|потрібно|доручено|відповідальн(?:ий|а)|завдання|наступний крок|action item|follow[- ]?up|please (?:check|review|send|prepare|verify|update|test)|перевір(?:те)?|підготуй(?:те)?|надішліть|надішли|will (?:check|review|prepare|deliver|fix|reach|send|update|share|post|provide|verify|test|confirm|own|create|handle|take|complete|merge|release|implement|finish|investigate|follow|ask|look|deploy)|assigned to|assignee|owner)\b|\bI['’]ll\b"#)
        static let name = #"(?:\p{Lu}[\p{Ll}’'\-]{1,38})(?:\s+\p{Lu}[\p{Ll}’'\-]{1,38})?"#
        static let person = try! NSRegularExpression(pattern:#"^(?:(?i:завтра|сьогодні|tomorrow|today),?\s+)?("# + name + #")\s+(?i:"# + verb + #"|will)\b"#)
        static let assignee = try! NSRegularExpression(pattern:#"(?i:\b(?:відповідальн(?:ий|а)|виконавець|виконавиця|assigned to|assignee|owner))\s*[:—-]?\s+("# + name + #")\b"#)
        static let mine = try! NSRegularExpression(pattern:#"(?i)^(я\s+"# + verb + #"|i will|i['’]ll)\b"#)
        static let pronouns: Set<String> = ["ми","ти","ви","він","вона","вони","хтось","команда","проект","проєкт","реліз","макет","потім","система","завтра","сьогодні","пізніше","також","he","she","it","you","we","they","they all","someone","team","the team","this","that","the","tomorrow","today","next","then","everyone","service","server","bot","app","application","platform","system","release","customer","product","project","template","code","search","user","store","клієнт","покупець","застосунок","додаток","сервіс","сервер","користувач","код","пошук","відділ","бот"]
        static let deadline = try! NSRegularExpression(pattern:#"(?i)\b(?:(?:до|на|у|в|by|on|before|until|to)\s+)?(?:(?:наступного|наступної|цього|цієї|next|this)\s+)?(?:сьогодні|завтра|післязавтра|понеділ(?:ок|ка)|вівтор(?:ок|ка)|серед(?:а|и|у)|четвер(?:га)?|п['’ʼ]?ятниц(?:я|і|ю)|субот(?:а|и|у)|неділ(?:я|і|ю)|today|tomorrow|tonight|monday|tuesday|wednesday|thursday|friday|saturday|sunday|eod|кінця дня|(?:0?[1-9]|[12]\d|3[01])[./-](?:0?[1-9]|1[012])[./-](?:19|20)\d{2}|\d{4}-\d{2}-\d{2}|\d{1,2}\s+(?:січня|лютого|березня|квітня|травня|червня|липня|серпня|вересня|жовтня|листопада|грудня))\b(?:\s+(?:(?:о|до|at|by)\s+)?\d{1,2}:\d{2})?|\b(?:о|об|до|by|at)\s+(?:\d{1,2}:\d{2}(?:\s*[ap]m)?|\d{1,2}\s*[ap]m|(?:перш|друг|трет|четверт|п['’ʼ]?ят|шост|сьом|восьм|дев['’ʼ]?ят|десят|одинадцят|дванадцят)(?:ій|ої))\b"#)
    }
}
