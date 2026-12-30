import SwiftUI

@MainActor final class TernVoice: ObservableObject {
    enum Phase: String {
        case ready="Готово", opening="Вмикаю мікрофон", listening="Слухаю", recognizing="Розпізнаю",
             working="Перевіряю", applying="Виконую", preparing="Готую голос", speaking="Озвучую"
    }
    let app:Assistant
    private let client:TernClient
    private let engine:VoiceEngine
    @Published var draft=""
    @Published var transcript=""
    @Published var answer="Скажіть «Покажи запуски» або введіть команду."
    @Published var issue=""
    @Published var phase=Phase.ready
    @Published var snapshot=TernSnapshot()
    @Published var selected:String?
    @Published var pending:TernConfirmation?
    @Published var plan:TernPlan?
    @Published var level=0.0
    @Published var spoken=true
    @Published var watch=false
    @Published var showHelp=false
    @Published var planVisible=false
    var root:URL? { app.project?.url.standardizedFileURL }
    var busy:Bool {phase != .ready}
    var capturing:Bool { [.listening,.opening,.recognizing].contains(phase) }
    var current:TernRun? {snapshot.runs.first { $0.id==selected }}
    var blocked: String? {
        if app.isLocal {return "У режимі «Лише на Mac» Tern і OpenRouter вимкнені. Перейдіть у режим онлайн."}
        if root==nil {return "Спершу виберіть Git-проєкт у Background Context."}
        if app.active || app.voiceRoom || app.checkingInput || app.loadingVoice || app.busy || app.switchingMic {
            return "Спершу завершіть активне слухання, діалог чи відповідь Background Context."
        }
        return nil
    }
    private let profile:TernReviewProfile?
    private var audio:AudioSettings {profile?.audio(app.prefs.audio) ?? app.prefs.audio}
    var pairAvailable:Bool {profile?.supports(root)==true}
    var voiceInfo:String {audio.sttModel+" · "+audio.ttsModel+" / "+audio.ttsVoice}
    var ticketURL:URL {app.archive.directory.appending(path:"TernReview-Last.json")}
    @Published private(set) var ticket:TernReview.Ticket?
    @Published private(set) var reviewReport:TernReview.Summary?
    private var watcher:Task<Void,Never>?
    var following:Bool {ticket?.delivered==false}
    func recoverReport() {
        guard pairAvailable,!app.isLocal,let item=TernReview.Ticket.load(from:ticketURL),item.project==root?.path else {return}
        if context==nil {context=root}
        ticket=item
        if !item.delivered && watcher==nil {follow(item)}
    }
    func closeWindow() {
        if !following && phase != .applying {reset();return}
        if phase != .applying {stop()}
        clearPending();plan=nil;draft="";transcript="";watch=false;planVisible=false
    }
    private func follow(_ item:TernReview.Ticket) {
        watcher?.cancel()
        watcher=Task { [weak self] in
            var missing=0
            while !Task.isCancelled {
                do {try await Task.sleep(for:.seconds(5))} catch {return}
                guard let self,self.ticket==item else {return}
                guard self.root?.path==item.project,self.blocked==nil,!self.busy,self.pending==nil else {continue}
                guard let root=self.root,let profile=self.profile else {return}
                do {
                    let state=try await self.client.snapshot(root)
                    guard !Task.isCancelled,self.ticket==item,self.root==root,self.blocked==nil,
                          !self.busy,self.pending==nil else {continue}
                    self.snapshot=state
                    guard let run=state.runs.first(where:item.matches) else {
                        missing+=1
                        if missing>=3 {
                            var lost=item
                            lost.delivered=true
                            self.ticket=lost
                            try? lost.save(to:self.ticketURL)
                            self.watcher=nil
                            self.issue="Запуск \(item.id) недоступний. Перевірте його в Tern перед повтором."
                            return
                        }
                        self.issue="Чекаю на дані запуску \(item.id). Перевірте стан у Tern."
                        continue
                    }
                    missing=0
                    guard ["done","failed","cancelled","canceled","blocked"].contains(run.status) else {continue}
                    guard let token=self.begin(.working) else {continue}
                    self.watcher=nil
                    self.job=Task {await self.report(item,run,profile,token)}
                    return
                } catch {
                    if !Task.isCancelled {self.issue="Не вдалося оновити рев’ю. Спробую ще раз."}
                }
            }
        }
    }
    private func report(_ item:TernReview.Ticket,_ run:TernRun,_ profile:TernReviewProfile,_ id:UUID) async {
        guard still(id),item.matches(run) else {return}
        let report=TernReview.report(item,run:run,profile:profile)
        var saved=item
        saved.delivered=true
        ticket=saved;reviewReport=report
        do {try saved.save(to:ticketURL)} catch {issue="Не вдалося зберегти стан звіту."}
        await reply(report.spoken,id)
    }
    private var job:Task<Void,Never>?
    private var timeout:Task<Void,Never>?
    private var expiry:Task<Void,Never>?
    private var token=UUID()
    private var context:URL?
    init(_ app:Assistant, client:TernClient = TernClient(), engine:VoiceEngine? = nil) {
        self.app=app
        self.profile=TernReviewProfile.load(from:app.archive.directory)
        self.client=client
        self.engine=engine ?? VoiceEngine()
    }
    func clearPending() {expiry?.cancel();expiry=nil;pending=nil}
    func stop() {
        token=UUID()
        job?.cancel(); job=nil
        timeout?.cancel(); timeout=nil
        engine.stop();engine.releaseRoomKey()
        level=0;app.ternAudioActive=false
        if phase == .applying {issue="Запит уже міг дійти до Tern. Перевірте стан перед повтором."}
        phase = .ready
    }
    func reset() {
        stop();clearPending()
        watcher?.cancel();watcher=nil;ticket=nil;reviewReport=nil
        context=nil;draft="";transcript="";issue="";watch=false;selected=nil
        snapshot=TernSnapshot();plan=nil;planVisible=false
        answer="Скажіть «Покажи запуски» або введіть команду."
    }
    func open() {
        guard !busy else {return}
        if root != context {reset();context=root}
        recoverReport()
        if blocked==nil {refresh()}
    }
    func choose(_ id:String) {
        guard !busy else {return}
        clearPending();selected=id;issue=""
        if let current {answer=current.description}
    }
    private func still(_ id:UUID) -> Bool {
        id==token && !Task.isCancelled && root==context && !app.isLocal
    }
    private func begin(_ next:Phase) -> UUID? {
        if let blocked {issue=blocked;return nil}
        if root != context {reset();context=root}
        guard !busy else {return nil}
        if ticket==nil {recoverReport()}
        token=UUID();phase=next;issue=""
        return token
    }
    func refresh(watching:Bool=false) {
        guard pending==nil,let root,let id=begin(.working) else {return}
        let old=current
        job=Task {
            do {
                let state=try await client.snapshot(root)
                guard still(id) else {return}
                snapshot=state
                if let ticket,ticket.delivered,reviewReport==nil,let profile,let past=state.runs.first(where:ticket.matches), !past.live {
                    reviewReport=TernReview.report(ticket,run:past,profile:profile)
                }
                if current==nil {
                    if watching {watch=false;selected=nil;await reply("Вибраного запуску більше немає у списку. Сповіщення вимкнено.",id);return}
                    selected=state.runs.first?.id
                }
                if watching,let old,let new=current,(!following || new.id != ticket?.id),old.id==new.id,old != new,
                   old.status != new.status || old.approvals != new.approvals {
                    await reply(new.description,id)
                } else {phase = .ready}
            } catch {if still(id) {issue=error.localizedDescription;phase = .ready}}
        }
    }
    func pick(_ url:URL) {
        guard let root,let id=begin(.working) else {return}
        clearPending();plan=nil
        job=Task {
            do {
                let verified=try await client.check(url,root:root)
                guard still(id) else {return}
                plan=verified;answer="План перевірено. Для запуску скажіть «Запусти план»."
                phase = .ready
            } catch {if still(id) {issue=error.localizedDescription;phase = .ready}}
        }
    }
    func microphone() {
        if capturing {stop();return}
        if phase == .speaking || phase == .preparing {stop()}
        guard !app.microphoneOff else {issue=app.microphonePrompt;return}
        guard let id=begin(.opening) else {return}
        app.ternAudioActive=true
        engine.catalog=app.catalog
        engine.onInputLevel={ [weak self] power in
            guard let self,self.token==id else {return}
            self.level=min(1,max(0,power))
        }
        timeout=Task { [weak self] in
            do {try await Task.sleep(for:.seconds(35))} catch {return}
            guard let self,self.token==id,self.capturing else {return}
            self.stop();self.issue="Час очікування минув. Натисніть мікрофон і повторіть команду."
        }
        job=Task { [weak self] in
            guard let self else {return}
            do {
                try await engine.start(mode:.online,settings:audio,includeSystem:false,language:.ukrainian,
                    room:true,progress:{[weak self] message in
                        guard let self,self.token==id else {return}
                        if message.hasPrefix("Розпізнаю") {self.phase = .recognizing;self.level=0}
                    },onSegment:{[weak self] segment in
                        guard let self,self.token==id,self.capturing,segment.source == .microphone else {return}
                        self.stop()
                        guard !self.app.microphoneOff,!self.app.isLocal,self.context==self.root else {return}
                        self.submit(segment.text)
                    },onActivity:{_,_ in},onError:{[weak self] message in
                        guard let self,self.token==id else {return}
                        self.stop();self.issue=message
                    })
                guard still(id),phase == .opening else {return}
                phase = .listening
            } catch {if still(id) {stop();issue=error.localizedDescription}}
        }
    }
    func submit(_ text:String) {
        guard !busy else {return}
        if root != context {reset();context=root}
        transcript=text.trimmed
        do {perform(try TernIntent.parse(text))}
        catch {
            clearPending()
            guard let id=begin(.working) else {return}
            job=Task {await reply(error.localizedDescription,id)}
        }
    }
    func decide(_ confirm:Bool) {
        if phase == .speaking || phase == .preparing {stop()}
        guard pending != nil,!busy else {return}
        perform(confirm ? .confirm : .dismiss)
    }
    func submitDraft() {
        let input=draft
        draft=""
        submit(input)
    }
    func perform(_ command:TernIntent) {
        guard let root,let id=begin(.working) else {return}
        let request=pending
        clearPending()
        job=Task {
            do {
                switch command {
                case .confirm:
                    guard let request,request.valid(project:root) else {throw TernProblem("Немає чинної команди для підтвердження.")}
                    guard still(id) else {return}
                    if let blocked {throw TernProblem(blocked)}
                    phase = .applying
                    let answer:String
                    if case .start(let p)=request.change,p.review != nil,let profile {
                        let item=try await client.launchReview(p,root:root,profile:profile)
                        do {try item.save(to:ticketURL)} catch {issue="Відкрийте вікно до завершення. Зберегти номер не вдалося."}
                        guard still(id) else {return}
                        ticket=item;selected=item.id;watch=false;reviewReport=nil;follow(item)
                        answer="Подвійне рев’ю запущено. Я повідомлю про результат після перевірки."
                    } else {answer=try await client.apply(request.change,root:root)}
                    guard still(id) else {return}
                    if case .start(let started)=request.change {plan=nil;if started.review==nil {selected=nil}}
                    if let latest=try? await client.snapshot(root),still(id) {
                        snapshot=latest
                        if current==nil && !following {selected=latest.runs.first?.id}
                    }
                    await reply(answer,id)
                case .pair, .taskReview:
                    guard let profile,pairAvailable else {throw TernProblem("Для цього проєкту не налаштовано подвійне рев’ю.")}
                    guard !following else {throw TernProblem("Уже стежу за попереднім рев’ю. Дочекайтеся звіту.")}
                    let task:String?
                    if case .taskReview(let value)=command {task=value} else {task=nil}
                    let prepared=try await client.pairPlan(root,profile:profile,task:task)
                    guard still(id) else {return}
                    plan=prepared
                    await propose(.start(prepared),id)
                case .report:
                    guard let ticket,let profile,ticket.project==root.path else {throw TernProblem("У цьому проєкті ще немає голосового рев’ю.")}
                    let state=try await client.snapshot(root)
                    guard still(id) else {return}
                    snapshot=state
                    guard let run=state.runs.first(where:ticket.matches) else {throw TernProblem("Не знайшов відповідного запуску.")}
                    selected=run.id
                    if run.live {await reply(run.description,id)}
                    else {watcher?.cancel();watcher=nil;await report(ticket,run,profile,id)}
                case .watch(let enabled):
                    if enabled && current==nil {throw TernProblem("Спершу виберіть запуск для сповіщень.")}
                    watch=enabled
                    await reply(enabled ? "Повідомлю, коли зміниться стан запуску або знадобиться схвалення." : "Сповіщення вимкнено.",id)
                case .dismiss: await reply("Команду скасовано.",id)
                case .help:
                    showHelp=true
                    await reply("Скажіть «запусти подвійне рев’ю» і додайте завдання. Також можна запитати статус останнього запуску.",id)
                case .agent(let agent,let prompt):
                    guard !ResearchText.sensitive(prompt),prompt==prompt.withoutSecrets else {throw TernProblem("Приберіть із запиту можливі секрети.")}
                    await propose(.agent(agent,prompt,"voice-"+UUID().uuidString.lowercased().prefix(10)),id)
                case .startPlan:
                    guard let plan else {throw TernProblem("Оберіть і перевірте файл плану у вікні Терн.")}
                    await propose(.start(plan),id)
                case .change(let op,let ref,let stepRef):
                    if snapshot.runs.isEmpty {
                        let fresh=try await client.snapshot(root)
                        guard still(id) else {return}
                        snapshot=fresh
                    }
                    let run=try snapshot.run(ref,selected:selected)
                    let step=op.stepAction ? try snapshot.step(stepRef,in:run,for:op) : nil
                    guard op.allowed(run,step:step) else {throw TernProblem("Ця дія недоступна для поточного стану. Оновіть список.")}
                    selected=run.id
                    await propose(.run(op,run,step),id)
                case .runs,.sessions,.inspect:
                    let previous=snapshot
                    let new=try await client.snapshot(root)
                    guard still(id) else {return}
                    snapshot=new
                    switch command {
                    case .runs:
                        if current==nil {selected=new.runs.first?.id}
                        let active=new.runs.filter(\.live).count
                        let total=new.runs.count
                        let approvals=new.runs.flatMap(\.approvals).count
                        var summary:String
                        switch total {
                        case 0:summary="У цьому проєкті ще немає запусків."
                        case 1:summary="У проєкті один запуск. " + (new.runs.first?.description ?? "")
                        case 2 where new.runs.allSatisfy({$0.status=="done"}):summary="У проєкті два запуски. Обидва завершено."
                        default:summary="Усього запусків у проєкті — \(total). Активних або на паузі — \(active)."
                        }
                        if total>1 {summary += approvals==0 ? " Нічого не чекає на схвалення." : " Кроків на схвалення — \(approvals)."}
                        await reply(summary,id)
                    case .sessions:
                        let sessions=new.sessions
                        let waiting=sessions.filter {["needs","wait"].contains($0.status)}.count
                        let running=sessions.filter {$0.status=="run"}.count
                        await reply("Відкритих агентів: \(sessions.count). Зараз працюють: \(running). Очікують на вас: \(waiting).",id)
                    default:
                        if case let .inspect(ref)=command {
                            var named=ref
                            if TernIntent.number(ref) != nil,!previous.runs.isEmpty {named=try previous.run(ref,selected:selected).id}
                            let run=try new.run(named,selected:selected)
                            selected=run.id
                            await reply(run.description,id)
                        }
                    }
                }
            } catch {
                guard still(id) else {return}
                await reply((error as? TernProblem)?.message ?? "Не вдалося виконати команду. Перевірте стан у Терн.",id)
            }
        }
    }
    private func propose(_ change:TernChange,_ id:UUID) async {
        guard let root,still(id) else {return}
        let proposal=TernConfirmation(change,project:root)
        pending=proposal
        expiry=Task { [weak self] in
            do {try await Task.sleep(for:.seconds(75))} catch {return}
            if self?.pending?.expires==proposal.expires {self?.pending=nil;self?.answer="Час підтвердження минув."}
        }
        await reply(change.question,id)
    }
    func replay() {
        guard let id=begin(.working) else {return}
        job=Task {await reply(answer,id,force:true)}
    }
    private func reply(_ text:String,_ id:UUID,force:Bool=false) async {
        guard still(id) else {return}
        answer=text
        guard (spoken || force),blocked==nil,DialogueSpeech.safe(text) else {phase = .ready;return}
        phase = .preparing
        app.ternAudioActive=true
        engine.catalog=app.catalog
        do {
            try await engine.dialogue(text,settings:audio) { [weak self] playing,_ in
                if playing,self?.token==id {self?.phase = .speaking}
            }
        } catch {
            if still(id) {issue="Відповідь доступна текстом. "+error.localizedDescription}
        }
        guard id==token else {return}
        engine.releaseRoomKey();app.ternAudioActive=false;phase = .ready
    }
}
