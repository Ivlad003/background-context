import Foundation
import CryptoKit

/// A plan is checked and started from the same bytes. Never re-read a path on confirmation.
struct TernPlan: Equatable {
    let name: String
    let content: Data
    let summary: String
    var review:TernReview? = nil
    var task:String? = nil
    var hash: String { SHA256.hash(data:content).map { String(format:"%02x",$0) }.joined() }
}

enum TernChange: Equatable {
    case agent(String,String,String)
    case start(TernPlan)
    case run(TernOperation,TernRun,TernRun.Step?)
    var title: String {
        switch self {
        case .agent(let a,_,_):return "Запустити \(TernIntent.agents[a] ?? a) в окремій робочій копії"
        case .start(let p):return p.review != nil ? "Подвійне рев’ю · 2 Cursor → Fable 5.2" : "Запустити план «\(p.name)»"
        case .run(let op,_,_):return op.title
        }
    }
    var preview:String {
        switch self {
        case let .agent(_,prompt,task):return "\(task) · нова гілка Tern\n\(prompt)\nАгент отримає це доручення і працюватиме з дозволами свого профілю."
        case .start(let plan):
            if let task=plan.task,let r=plan.review {
                return "Завдання: \(task)\nHEAD · \(r.revision.prefix(10)) · тільки закомічені файли. Два Cursor самі доберуть локальні скіли й файли. Fable звірить докази. Тільки читання, без злиття. Використовується квота агентів."
            }
            if let r=plan.review {return "Коміт \(r.revision.prefix(10))\nДві окремі копії для Cursor, потім Fable читає 4 файли. Без злиття й публікації. Використовується квота агентів."}
            return "\(plan.summary) · SHA-256 \(plan.hash.prefix(12))\nПлан виконує свої команди й може змінювати Git."
        case let .run(op,r,step):
            let target = step.map { " → \($0.id)" } ?? ""
            let finish = r.finish ?? "за планом"
            let report = step?.summary.map { "\nЗвіт агента\n" + String($0.withoutSecrets.prefix(1200)) } ?? ""
            return "\(r.name) · \(r.id)\(target)\n\(r.description) Фінал — \(finish)." +
                (op == .reject || op == .retry ? " Можливий повторний платний виклик." : "") + report
        }
    }
    var question:String {
        switch self {
        case let .agent(a,_,_): return "Запустити \(TernIntent.agents[a] ?? "агента") в окремій копії проєкту?"
        case .start(let p):
            if p.task != nil {return "Перевірте завдання у вікні. Запустити двох агентів Курсор з автоматичним вибором скілів і перевіркою Фейбл?"}
            return p.review != nil ? "Запустити двох агентів Курсор і радника Фейбл? Після перевірки я підготую звіт." : "Запустити вибраний план? Перевірте його команди й умови завершення у вікні."
        case .run(let op,let run,let step):
            let index = step.flatMap { s in run.tasks.firstIndex(where:{$0.id==s.id}) }
            return op.title + (index.map{" номер \($0+1)"} ?? "") + "? Перевірте вибраний запуск."
        }
    }
    func invocation(current:[TernRun]) throws -> ([String],Data?) {
        switch self {
        case .agent(let name,let text,let id):
            guard TernIntent.agents[name] != nil,!text.trimmed.isEmpty else {throw TernProblem("Перевірте назву агента й доручення.")}
            return (["new","--agent",name,"--task",id,"--prompt="+text,"-json"],nil)
        case .start(let plan):
            return (["orchestrate","start","-"],plan.content)
        case let .run(operation,run,step):
            guard current.first(where:{$0.id==run.id})==run,
                  operation.stepAction == (step != nil),operation.allowed(run,step:step),
                  step.map(run.tasks.contains) ?? true else {
                throw TernProblem("Стан змінився. Оновіть список і повторіть команду.")
            }
            if let step { return (["step",operation.rawValue,run.id,step.id],nil) }
            return (["orchestrate",operation.rawValue,run.id],nil)
        }
    }
}

struct TernConfirmation {
    let change:TernChange
    let project:URL
    let expires:Date
    init(_ change:TernChange, project:URL, now:Date = Date()) {
        self.change=change
        self.project=project
        self.expires=now.addingTimeInterval(75)
    }
    func valid(project:URL, now:Date = Date()) -> Bool { self.project==project && now<expires }
}

/// Only the installed Tern binary can be executed. No shell, no model-selected arguments.
struct TernClient {
    typealias Invoke = @Sendable (URL,[String],Data?) async throws -> Data
    var invoke:Invoke = { root,argv,input in try await TernCLI.execute(root,argv,input) }
    func runs(_ root:URL) async throws -> [TernRun] {
        let data=try await invoke(root,["orchestrate","ls","-json"],nil)
        guard let rows=try? JSONDecoder().decode([TernRun]?.self,from:data) ?? [] else {
            throw TernProblem("Не вдалося розібрати список запусків Терн.")
        }
        return rows.sorted { $0.created == $1.created ? $0.id < $1.id : $0.created > $1.created }
    }
    func snapshot(_ root:URL) async throws -> TernSnapshot {
        let list=try await runs(root)
        try Task.checkCancellation()
        let raw=try await invoke(root,["status","-json"],nil)
        guard let sessions=try? JSONDecoder().decode([TernSession]?.self,from:raw) ?? [] else {
            throw TernProblem("Не вдалося прочитати список агентів.")
        }
        return TernSnapshot(runs:list,sessions:sessions.filter { $0.status != "exit" && $0.agent != nil && $0.agent != "shell" })
    }
    func check(_ file:URL, root:URL) async throws -> TernPlan {
        let values=try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        guard values.isRegularFile==true, (values.fileSize ?? Int.max)<=1_000_000 else {
            throw TernProblem("Оберіть файл YAML розміром до одного мегабайта.")
        }
        let content=try Data(contentsOf:file)
        guard !content.isEmpty,content.count<=1_000_000,String(data:content,encoding:.utf8) != nil else {throw TernProblem("Невірний формат файла.")}
        let result=try await invoke(root,["orchestrate","check","-"],content)
        let text=String(decoding:result.prefix(180),as:UTF8.self)
        return TernPlan(name:file.lastPathComponent,content:content,summary:String(text.split(separator:"\n").first ?? "План перевірено"))
    }
    func apply(_ change:TernChange, root:URL) async throws -> String {
        var status:[TernRun]=[]
        if case .run = change {status=try await runs(root)}
        let (argv,input)=try change.invocation(current:status)
        try Task.checkCancellation()
        let result=try await invoke(root,argv,input)
        switch change {
        case .agent(let agent,_,_):
            struct Created: Decodable {let session:TernSession}
            guard let created=try? JSONDecoder().decode(Created.self,from:result),
                  created.session.agent==agent,!created.session.id.isEmpty,created.session.status != "exit" else {
                return "Команду надіслано, але активну сесію не підтверджено. Перевірте Терн перед повтором."
            }
            return "Терн створив сесію для \(TernIntent.agents[agent] ?? "агента")."
        case .start:
            guard String(decoding:result.prefix(512),as:UTF8.self).contains("started run") else {
                return "Запит надіслано. Перевірте стан у списку запусків."
            }
            return "Терн запустив план. Можете запитати статус останнього запуску."
        case .run(let op,_,_):
            switch op {
            case .pause:return "Терн прийняв команду паузи. Активні кроки можуть продовжувати роботу."
            case .resume:return "Виконання продовжено."
            case .cancel:return "Запуск скасовано. Робочі копії залишено."
            case .approve:return "Крок схвалено."
            case .reject:return "Крок відхилено. Перевірте повторну спробу."
            case .retry:return "Терн прийняв запит на повторення кроку."
            }
        }
    }
}

final class TernCLI: @unchecked Sendable {
    private let process=Process()
    private let lock=NSLock()
    private var stopped=false
    private func stop() {
        lock.lock()
        stopped=true
        if process.isRunning {process.terminate()}
        lock.unlock()
    }
    static func execute(_ root:URL,_ args:[String],_ input:Data?,preparing:Bool=false) async throws -> Data {
        let command=TernCLI()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await Task.detached(priority:.userInitiated) {
                try command.run(root,args,input,preparing)
            }.value
        } onCancel:{command.stop()}
    }
    private func run(_ root:URL,_ args:[String],_ input:Data?,_ preparing:Bool) throws -> Data {
        let fm=FileManager.default
        guard root.isFileURL, fm.fileExists(atPath:root.appendingPathComponent(".git").path) else {
            throw TernProblem("Виберіть кореневу папку Git у проєктах Background Context. Перевірте зовнішній диск.")
        }
        guard let bin=["/opt/homebrew/bin/tern","/usr/local/bin/tern",fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/tern").path].first(where:fm.isExecutableFile(atPath:)) else {
            throw TernProblem("Не бачу встановленого Tern CLI. Перевірте встановлення через Homebrew.")
        }
        let dir=fm.temporaryDirectory.appendingPathComponent("BC-Tern-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:dir)}
        let file=dir.appendingPathComponent("output")
        try Data().write(to:file)
        let out=try FileHandle(forWritingTo:file)
        defer {try? out.close()}
        var source=FileHandle.nullDevice
        if let input {
            let f=dir.appendingPathComponent("plan")
            try input.write(to:f)
            source=try FileHandle(forReadingFrom:f)
        }
        defer {if input != nil {try? source.close()}}
        process.executableURL=URL(fileURLWithPath:preparing ? "/usr/bin/python3" : bin)
        process.currentDirectoryURL=root
        process.arguments=args
        process.standardOutput=out
        process.standardError=FileHandle.nullDevice
        process.standardInput=source
        process.environment=["HOME":fm.homeDirectoryForCurrentUser.path,"USER":NSUserName(),
                             "PATH":"/opt/homebrew/bin:/usr/local/bin:\(fm.homeDirectoryForCurrentUser.path)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                             "LANG":"en_US.UTF-8","SHELL":"/bin/zsh"]
        lock.lock()
        do {
            guard !stopped else {throw CancellationError()}
            try process.run()
            lock.unlock()
        } catch {lock.unlock();throw error}
        let deadline=DispatchTime.now() + 20
        while process.isRunning {
            if DispatchTime.now() > deadline {
                stop()
                throw TernProblem("Терн довго не відповідає. Перед повтором перевірте стан запуску.")
            }
            Thread.sleep(forTimeInterval:0.035)
        }
        guard process.terminationStatus==0 else {
            if preparing {throw TernProblem("Не вдалося підготувати рев’ю. Перевірте гілку, скіли й авторизацію Claude Code.")}
            if args.prefix(2)==["orchestrate","check"] {throw TernProblem("Терн відхилив план. Перевірте його у вікні Runs.")}
            throw TernProblem("Терн не підтвердив команду. Перевірте проєкт, агента й стан у Runs перед повтором.")
        }
        guard try out.offset()<=32_000_000 else {throw TernProblem("Завеликий журнал запусків. Відкрийте Терн.")}
        return try Data(contentsOf:file)
    }
}
