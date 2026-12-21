import Foundation

/// Lightweight bilingual query planning. The small vocabulary covers common development,
/// issue tracking and commerce terms. No project paths, symbols or query examples are stored.
enum LocalConcepts {
    // First spelling names the concept. English spellings are whole words. Ukrainian
    // roots cover inflections without stripping suffixes off identifiers in a user's glossary.
    private static let lexicon = """
        sort sorting sorted ordering orderby|сорту упорядк впорядк
        price pricing cost amount|цін вартіст вартос дешев дорогих дорожч
        product products item items goods|товар продукт
        set sets bundle bundles kit kits collection|комплект набор набір пакун
        availability available stock inventory quantity|наявн доступн залишк кількі запас
        category categories taxonomy|категор рубрик
        page pages screen|сторін екран
        layout template|макет верстк розкладк
        persona segment audience|персон сегмент аудитор
        filter filters filtering filtered restriction restrictions exclusion eligibility visibility fq efq|фільтр обмеж виключ прихов хова видим
        customer customers consumer buyer shopper client|клієнт покуп споживач замовник
        dealer wholesale distributor trade|дилер гуртов оптов
        search searching query keyword lookup|пошук пошуков шука ключов
        suggest suggestions suggestion autocomplete typeahead predictive|підказ автодоповн автозаповн
        header navbar navigation|шапц шапк заголов навіг
        offset start skip pagination|зміщенн зсув пагінац
        breadcrumbs breadcrumb trail|крихт хлібн
        alternate alternative alternatives|альтернатив
        home homepage|домашн головн
        link links href url|посилан покликан
        context contextual|контекст
        server backend service|сервер бекенд
        request requests fetch load loading retrieve|запит завантаж отриму
        map mapping convert transform|мап перетвор конверт
        order orders purchase purchases|замовлен покупк придбан
        cancellation cancel cancelled canceled undo revoke discard|скасув відмін анулю
        return returns refund reimbursement|повернен відшкод
        cart basket|кошик
        checkout|оформлен чекаут
        pay payment payments charge|оплат платіж платеж
        tax taxes vat|подат пдв
        discount sale coupon promotion promo|знижк купон промо акці
        delivery shipping shipment dispatch|достав відправ відвантаж
        address destination|адрес призначен
        duration time window hours minutes days deadline|годин хвили строк термін тривал днів час
        status state progress|статус стан прогрес
        assignee owner responsible ownership|виконав відповідальн відповіда власник
        ticket issue task story stories|тікет тікет задач завдан
        release rollout launch deploy deployment|реліз випуск запуск розгорт депло
        requirement requirements specification spec|вимог специфікаці
        question questions clarify clarification|питан уточнен
        open unresolved pending|відкрит невирішен
        decision decided agreed approved approval|рішенн виріш домовил погод затвер
        bug defect failure error exception crash|помилк збій збої виняток дефект падін
        retry retries attempts attempt|спроб повтор
        limit maximum cap threshold|ліміт межа поріг максимал
        notification notifications alert alerts|сповіщ повідомлен
        user users account profile|користува обліков профіл
        auth login authentication signin|вхід вход авторизац автентифікац логін
        role permission permissions access|доступ прав рол
        validation validate validator|валідац валіду перевірк
        configuration config settings preference preferences|налаштуван конфігурац
        cache caching cached|кеш
        save store persistence persist|зберіг зберег
        delete remove removal|видал прибрат
        translate translation localization locale language|переклад локаліз мов
        date calendar timestamp|дата дату календар
        render display show visible|відображ показу
        button action click|кнопк натис
        image images photo gallery picture|зображ фото галере картинк
        external remote outside|зовніш віддален
        format formatted formatting formatter|формат
        parse resolve extract decode|розбир розіб парс розпізн
        card cards credit debit|картк картц кредитн дебетов
        type types kind brand|тип види різновид
        identify determine detect recognize|визнач розпізна
        default defaults|замовчув
        redirect redirects redirecting|перенаправ редирект
        guest anonymous|гост незареєстр
        carousel slider|карусел слайдер
        test tests testing spec|тест
        """
    struct Entry {
        let english: [String]
        let ukrainian: [String]
    }
    private static let entries: [Entry] = lexicon.split(separator: "\n").map { line in
        let pair = line.split(separator: "|")
        return Entry(english: pair[0].split(separator: " ").map(String.init),
                     ukrainian: pair[1].split(separator: " ").map(String.init))
    }
    static func entry(_ token: String) -> Entry? {
        if token.allSatisfy(\.isASCII) {
            return entries.first { $0.english.contains(token) }
        }
        return entries.first { entry in entry.ukrainian.contains(where: token.hasPrefix) }
    }
}

/// A plan belongs to a single on-device query, never to remote search, chat history or logs.
struct LocalQuestion {
    struct Concept {
        let name: String
        let variants: [String]
        let weight: Double
    }
    let concepts: [Concept]
    let keys: [String]
    let previous: [String]
    let code: Bool
    /// The words ask where something is in the code. A product name such as OneTrust does not.
    let locatesCode: Bool
    let prose: Bool
    let tests: Bool
    let networkIntent: Bool
    let glossary: [String]
    let questionNumber: Bool
    let ownerRequested: Bool
    static func assignment(_ text:String) -> Bool {
        text.range(of:#"(?i)(?:\b(?:owns?|owned|assignee|assigned|owner|responsible|lead|maintainer|DRI)\b|відповідальн|відповідає|відповідають|власни[кц]|виконав(?:ець|иця|ці)|признач(?:ено|или)|доруч(?:ено|или))"#,options:.regularExpression) != nil
    }
    let literal: [String]
    let identifiers: Set<String>
    let expression: NSRegularExpression?
    let exactTerms: [String: Int]
    let total: Double
    let candidates: [String]

    private static let filler = Set("""
        для тут там так хоч хочу робить працює мені через реалізоване реалізовано реалізує формується виконується який
        обробляє викликається залишились коли про саме потрібен відповідає що де показати нашому нам вас нас покажіть
        яка цей хочу від куди між звідки щодо треба чому тому проєкті функції задається типом типу часом звідси
        перед вже буде якої щодо мало всі зараз після яким також треба хочу все під час яка коді питання другий
        please want need works work using based long after before much many find implementation implemented how code
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    init(text: String, terms: [String], currentCount: Int, keys: [String], semantic: Bool, glossary: [String] = []) {
        let primary = currentCount > 0 ? currentCount : terms.count
        let values = Array(terms.prefix(primary))
        let lower = text.lowercased()
        self.keys = keys
        self.glossary = glossary.map { $0.lowercased() }
        networkIntent = lower.range(of: #"(сервер|бекенд|завантаж|запит|отриму|беремо|звідки|load|fetch|api|request|backend|server)"#,options:.regularExpression) != nil
        ownerRequested = lower.range(of:#"(?:хто (?:за це |буде )?відповіда|хто (?:власник|виконавець)|кому (?:признач|доруч)|who (?:owns|is (?:the )?(?:owner|assignee|responsible|assigned)))"#,options:.regularExpression) != nil
        questionNumber = lower.range(of: #"(номер|ідентифікатор|which issue|which ticket|ticket number|issue number|\bid\b)"#,options:.regularExpression) != nil
        previous = Array(terms.dropFirst(primary))
        literal = values
        let words = text.split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" }
        identifiers = Set(words.compactMap { raw -> String? in
            guard raw.count >= 4, raw.contains(where: \.isLowercase),
                  (raw.dropFirst().contains(where: \.isUppercase) || raw.contains("_")) else { return nil }
            return raw.lowercased()
        })
        let wantsDocs = lower.range(of: #"\b(?:вимог\w*|рішенн\w*|специфікац\w*|питання|задач\w*|документац\w*|handoff|docs?|specification|requirements?|policy|manual|decisions?|fsd|srd)\b"#, options:.regularExpression) != nil
        let wantsCode = lower.range(of: #"\b(?:код\w*|де|куди|звідки|функці\w*|хук\w*|реаліз\w*|клас\w*|метод\w*|виклика\w*|обробля\w*|параметр\w*|implementation|implemented|source|code|where|method|class|function|hook|defined|define|handler|backend|api)\b"#, options:.regularExpression) != nil
        code = !wantsDocs && (wantsCode || !identifiers.isEmpty)
        locatesCode = !wantsDocs && wantsCode
        prose = wantsDocs
        tests = lower.range(of: #"\b(tests?|testing|тест\w*)\b"#, options:.regularExpression) != nil
        var rawTerms = values
        if semantic {
            // The common parser omits command words. Some of those words are also searchable concepts.
            for token in words.map({ $0.lowercased() }) where !rawTerms.contains(token) && token.count >= 3 {
                guard LocalConcepts.entry(token) != nil else { continue }
                if ["пошук","search","show","task","order"].contains(token) && lower.hasPrefix(token+" ") { continue }
                rawTerms.append(token)
            }
            if lower.contains("тип") && (lower.contains("покуп") || lower.contains("клієнт")) ||
                lower.contains("customer type") || lower.contains("тип користувача") ||
                (lower.contains("дилер") && lower.contains("покуп")) { rawTerms.append("persona") }
            if lower.contains("дешев") && lower.contains("дорог") ||
                lower.contains("lowest") && lower.contains("highest") { rawTerms.append("sort") }
            if (lower.contains("друку") || lower.contains("ввод") || lower.contains("typing")) &&
                (lower.contains("пошук") || lower.contains("search")) { rawTerms.append("autocomplete") }
        }
        var result = [Concept]()
        var used = Set<String>()
        for raw in rawTerms.prefix(20) {
            let entry = semantic ? LocalConcepts.entry(raw) : nil
            let name = entry?.english.first ?? raw
            if rawTerms.count > 1 && semantic && entry == nil && Self.filler.contains(raw) { continue }
            guard used.insert(name).inserted else { continue }
            var options = [raw]
            if let entry {
                options += entry.english.filter { $0 != raw }
                options += entry.ukrainian.filter { $0.count >= 4 && $0 != raw }
            }
            let weight: Double
            if identifiers.contains(raw) || raw.contains(" ") || raw.contains("_") { weight = 2.3 }
            else if ["sort","suggest","persona","set","cancellation"].contains(name) { weight = 1.7 }
            else if ["page","request","server","map","status","customer","time","user"].contains(name) { weight = 0.65 }
            else if entry == nil && !raw.allSatisfy(\.isASCII) { weight = 0.5 }
            else { weight = 1.0 }
            result.append(Concept(name:name, variants:options, weight:weight))
        }
        concepts = result
        total = max(0.5, result.reduce(0) { $0 + $1.weight })
        var lookup = [String:Int]()
        for (i, group) in result.enumerated() {
            for option in group.variants where lookup[option] == nil { lookup[option] = i }
        }
        exactTerms = lookup
        let ranked = lookup.keys.sorted { a,b in a.count == b.count ? a < b : a.count > b.count }
        let tokens = ranked.map { term -> String in
            let escaped = NSRegularExpression.escapedPattern(for: term)
            if !term.allSatisfy(\.isASCII) { return #"(?<![\p{L}])"# + escaped }
            return #"(?<![\p{L}\p{N}])"# + escaped + #"(?![\p{L}\p{N}])"#
        }
        expression = tokens.isEmpty ? nil : try? NSRegularExpression(pattern: "(?i)(?:" + tokens.joined(separator: "|") + ")")
        let evidence = keys.map { key in key.hasPrefix("pr #") || key.hasPrefix("confluence ") ? String(key.filter(\.isNumber)) : key }
        if !evidence.isEmpty { candidates = evidence }
        else {
            var seen = Set<String>()
            candidates = (values + result.flatMap(\.variants)).filter { seen.insert($0).inserted }
        }
    }

    func matches(_ text: String) -> Set<Int> {
        guard let expression else { return [] }
        var result = Set<Int>()
        expression.enumerateMatches(in: text,range:NSRange(text.startIndex...,in:text)) { match, _, _ in
            if let match, let range = Range(match.range,in:text), let i = exactTerms[text[range].lowercased()] {
                result.insert(i)
            }
        }
        return result
    }

    func mass(_ indices: Set<Int>) -> Double {
        indices.reduce(0.0) { $0 + concepts[$1].weight } / total
    }
}
