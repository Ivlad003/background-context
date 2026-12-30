import Foundation

struct TernProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct TernSession: Decodable, Equatable, Identifiable {
    let id: String
    let agent: String?
    let status: String
}

struct TernRun: Decodable, Equatable, Identifiable {
    struct Step: Decodable, Equatable, Identifiable {
        let id: String
        let status: String
        let attempt: Int?
        var summary: String? = nil
    }
    let id: String
    let name: String
    let status: String
    let created: Int64
    let finish: String?
    let steps: [Step]?
    var rev: Int? = nil
    var tasks: [Step] { steps ?? [] }
    var done: Int { tasks.filter { $0.status == "done" }.count }
    var approvals: [Step] { tasks.filter { $0.status == "approval" } }
    var live: Bool { ["running", "pending", "paused", "checking"].contains(status) }
    var description: String {
        let state: String
        switch status {
        case "done": state = "Запуск завершено."
        case "paused": state = "Запуск на паузі."
        case "failed": state = "Запуск завершився з помилкою."
        case "cancelled", "canceled": state = "Запуск скасовано."
        case "blocked": state = "Запуск заблоковано."
        case "running": state = "Запуск триває."
        case "pending": state = "Запуск у черзі."
        default: state = "Перевірте стан у Терн."
        }
        let approval = approvals.isEmpty ? "" : " Очікують на схвалення: \(approvals.count)."
        return "\(state) Виконано \(done) з \(tasks.count) кроків." + approval
    }
}

enum TernOperation: String, CaseIterable {
    case pause, resume, cancel, approve, reject, retry
    var stepAction: Bool { [.approve, .reject, .retry].contains(self) }
    var title: String {
        switch self {
        case .pause: return "Поставити на паузу"
        case .resume: return "Продовжити"
        case .cancel: return "Скасувати запуск"
        case .approve: return "Схвалити крок"
        case .reject: return "Відхилити крок"
        case .retry: return "Повторити крок"
        }
    }
    func allowed(_ run: TernRun, step: TernRun.Step? = nil) -> Bool {
        switch self {
        case .pause: return run.status == "running"
        case .resume: return run.status == "paused"
        case .cancel: return run.live
        case .approve, .reject: return step?.status == "approval"
        case .retry: return ["failed", "blocked", "cancelled", "canceled"].contains(step?.status ?? "")
        }
    }
}

enum TernIntent: Equatable {
    case runs, sessions, help, confirm, dismiss, startPlan, watch(Bool), pair, report
    case taskReview(String)
    case inspect(String)
    case agent(String, String)
    case change(TernOperation, String, String)

    static let agents = ["cursor-agent":"Cursor", "claude":"Claude Code", "codex":"Codex", "advisor":"Fable Advisor"]
    static let numbers = ["перший":1, "першого":1, "один":1, "другий":2, "другого":2, "два":2,
                          "третій":3, "третього":3, "три":3, "четвертий":4, "чотири":4,
                          "пʼятий":5, "п'ятий":5, "п’ятий":5, "п'ять":5, "шість":6, "сім":7, "вісім":8,
                          "дев'ять":9, "десять":10]
    static func number(_ s: String) -> Int? { numbers[s.replacingOccurrences(of:"’",with:"'").replacingOccurrences(of:"ʼ",with:"'")] ?? Int(s) }
    static func parse(_ original: String) throws -> Self {
        let clean = original.trimmed.trimmingCharacters(in: CharacterSet(charactersIn:"!?.,… "))
        guard !clean.isEmpty, clean.utf8.count <= 6000,
              !clean.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw TernProblem("Скажіть одну коротку команду без перенесень рядка.")
        }
        let text = clean.replacingOccurrences(of: #"(?i)^(?:терн|терен|tern)[,\s:!]+"#, with:"", options:.regularExpression)
        let lower = text.lowercased()
        func match(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern:"^(?:" + pattern + ")$",options:.caseInsensitive),
                  let m = re.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else { return nil }
            return (1..<m.numberOfRanges).map {
                if let r = Range(m.range(at:$0),in:text) { return String(text[r]).trimmed }
                return ""
            }
        }
        let normalized=lower.replacingOccurrences(of:#"[’ʼ']"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"[\s,–—-]+"#,with:" ",options:.regularExpression).trimmed
        if ["озвуч звіт","прочитай звіт","покажи звіт","звіт про ревю","повтори звіт","озвуч останній звіт"].contains(normalized) {return .report}
        if normalized.range(of:#"^(?:запусти|розпочни|почни) (?:(?:подвійне|подвійний) ревю|(?:ран |run |запуск |ревю )?(?:(?:з |із )?(?:двома|двох|два|2) (?:курсорами|курсори|курсорів|cursor(?: ?ами| ?ів)?|cursor agents?) (?:і|й|та|з|із|and|\+) (?:фейбл|fable)(?: ?ом)?(?: (?:advisor|адвайз[ое]р|адвізор)(?: ?ом| ?а)?)?))$"#,options:.regularExpression) != nil {return .pair}
        // Keep task punctuation, case and identifiers. Never turn an inline confirmation into a launch.
        if let parts=match(#"(?:запусти|почни|розпочни)\s+(?:(?:подвійне|подвійний)\s+рев[’ʼ']?ю|(?:ран|run|запуск)(?:\s+(?:з|із)\s+(?:двома|2)\s+(?:курсорами|cursor(?:ами)?)\s+(?:і|й|та)\s+(?:фейбл|fable)(?:\s+(?:advisor|адвайзером|адвізором))?)?)[\s,:.‑—–-]+(?:(?:завдання|задача|із завданням|з завданням)[\s,:.‑—–-]+)?(.+)"#) {
            let task=parts[0].trimmed
            guard task.count>=5,task.count<=800,
                  task.range(of:#"(?i)\b(?:підтверджую|підтвердити|скасуй|не треба)\b"#,options:.regularExpression)==nil,
                  !ResearchText.sensitive(task),task==task.withoutSecrets else {
                throw TernProblem("Сформулюйте одне завдання для рев’ю без секретів. Підтвердження скажіть окремо.")
            }
            return .taskReview(task)
        }
        if ["стеж за запуском","стеж за вибраним запуском","стеж за обраним запуском","сповіщай про зміни"].contains(lower) {return .watch(true)}
        if ["не стеж за запуском","вимкни сповіщення","припини стежити"].contains(lower) {return .watch(false)}
        if ["підтверджую","підтвердити","так, підтверджую","так підтверджую"].contains(lower) { return .confirm }
        if ["ні","не підтверджую","ні, не підтверджую","відміна","скасуй","не треба","скасуй команду","стоп"].contains(lower) { return .dismiss }
        if ["допомога","команди","що ти вмієш","що можна сказати"].contains(lower) { return .help }
        if match(#"(?:покажи |список |стан |статус |які |скільки )?(?:усі |всі |активні |активних )?(?:агенти|агентів|сесії|сесій|agents)(?: працюють| активні| зараз)?"#) != nil { return .sessions }
        if match(#"(?:покажи |список |стан |статус |які |скільки )?(?:усі |всі |активні |активних )?(?:запуски|запусків|процеси|рани|ранів|runs)(?: зараз)?"#) != nil { return .runs }
        if match(#"(?:запусти|стартуй|виконай) (?:обраний |вибраний |цей )?(?:план|план терн|план tern|новий запуск|новий ран|новий run)"#) != nil { return .startPlan }
        if let m=match(#"(?:запусти|створи|стартуй|відкрий)\s+(?:агента?\s+)?(курсор(?:а)?|керсор|cursor(?: agent)?|кодекс|кодекса|codex|claude(?: code)?|клод(?:а)?(?: код)?|fable(?: advisor)?|фейбл|адвайзер|advisor)(?:[\s,.:—-]+(?:(?:із |з )?завданням?[\s,.:—-]+)?(.+))?"#) {
            let label=m[0].lowercased()
            let agent:String
            if ["курсор","курсора","керсор","cursor","cursor agent"].contains(label) { agent="cursor-agent" }
            else if ["codex","кодекс","кодекса"].contains(label) { agent="codex" }
            else if label.hasPrefix("клод") || label.hasPrefix("claude") { agent="claude" }
            else { agent="advisor" }
            guard m[1].count>=3 else {throw TernProblem("Додайте доручення після назви агента. Наприклад, запусти Курсор, перевір тести кошика.")}
            return .agent(agent,m[1])
        }
        let noun = #"(?:запуск(?:у|ом)?|ран(?:у)?|run)"#
        let target = #"(?:останній|останнього|остання|останнє|останню|поточний|поточного|вибраний|обраний|перший|першого|другий|другого|третій|третього|четвертий|п[’ʼ']ятий)"#
        func ref(_ s:String) -> String {
            let value=s.lowercased().replacingOccurrences(of:#"\b(?:запуск|запуску|ран|рану|run|номер|у|в|для)\b"#,with:" ",options:.regularExpression).trimmed
            if ["останній","останнього","остання","останнє","останню"].contains(value) {return "latest"}
            if ["поточний","поточного","вибраний","обраний"].contains(value) { return "" }
            return value
        }
        if ["статус","стан","що зараз","що зі статусом","як справи"].contains(lower) {return .inspect("")}
        let id = #"(?:[a-z0-9][a-z0-9._-]*|перший|другий|третій|четвертий|п[’ʼ']ятий|один|два|три|чотири|п[’ʼ']ять|шість|сім|вісім|дев[’ʼ']ять|десять)"#
        let run = "(?:" + target + " )?" + noun + "(?: (?:номер )?" + id + ")?"
        if let m=match(#"(?:покажи |перевір |скажи |який )?(?:статус |стан |результат |як там )?("# + run + ")") {
            return .inspect(ref(m[0]))
        }
        if let m=match(#"(постав на паузу|призупини|пауза|продовж|продовжи|віднови|скасуй|зупини) ("# + run + ")") {
            let action=m[0].lowercased()
            let op:TernOperation = ["скасуй","зупини"].contains(action) ? .cancel :
                (["продовж","продовжи","віднови"].contains(action) ? .resume : .pause)
            return .change(op,ref(m[1]),"")
        }
        if let m=match("(" + #"(?:постав|поставити)"# + ") (" + run + ") на паузу") {
            return .change(.pause,ref(m[1]),"")
        }
        if let m=match(#"(схвали|погодь|відхили|повтори) (?:крок|етап)(?: (?:номер )?("# + id + "))?(?: (?:у |в |для )?(" + run + "))?") {
            let op:TernOperation = m[0].lowercased()=="повтори" ? .retry : (m[0].lowercased()=="відхили" ? .reject : .approve)
            return .change(op,ref(m[2]),m[1].lowercased())
        }
        throw TernProblem("Не розпізнав команду. Скажіть «покажи запуски», «покажи агентів» або «допомога».")
    }
}

struct TernSnapshot: Equatable {
    var runs: [TernRun] = []
    var sessions: [TernSession] = []
    func run(_ ref:String, selected:String?) throws -> TernRun {
        guard !runs.isEmpty else {throw TernProblem("У цьому проєкті ще немає запусків.")}
        if ref=="latest" {return runs[0]}
        if ref.isEmpty {
            if let selected,let value=runs.first(where:{$0.id==selected}) {return value}
            if selected==nil && runs.count==1 {return runs[0]}
            throw TernProblem("Оберіть запуск у списку або назвіть його номер.")
        }
        if let n=TernIntent.number(ref),ref.count<8,n>0,n<=runs.count {return runs[n-1]}
        let matches=runs.filter { $0.id.lowercased()==ref || $0.name.lowercased()==ref }
        guard matches.count==1,let value=matches.first else {throw TernProblem("Не знайшов однозначного збігу. Назвіть номер зі списку.")}
        return value
    }
    func step(_ ref:String, in run:TernRun, for op:TernOperation) throws -> TernRun.Step {
        let matches=run.tasks.enumerated().filter { idx,item in
            if ref.isEmpty {return op.allowed(run,step:item)}
            if let n=TernIntent.number(ref) {return n==idx+1}
            return item.id.lowercased()==ref
        }
        guard matches.count==1,let value=matches.first?.element else {throw TernProblem("Уточніть номер потрібного кроку в цьому запуску.")}
        return value
    }
}
