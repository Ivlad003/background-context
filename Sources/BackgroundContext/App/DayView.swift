import SwiftUI
import EventKit
import Translation

struct DayEvent:Identifiable {
    let id=UUID()
    let name:String
    let start:Date
    let end:Date
    let allDay:Bool
}
struct ProjectDay {
    let open:[WorkCard]
    let done:[WorkCard]
    let prior:[WorkCard]
    let notes:[ProjectNote]
    let blockers:[WorkCard]
    init(_ p:Project,now:Date=Date(),calendar:Calendar = .current) {
        let sorted=p.tasks.sorted{$0.updated>$1.updated}
        open=sorted.filter{![.done,.failed].contains($0.state)}
        done=sorted.filter{$0.state == .done && calendar.isDate($0.updated,inSameDayAs:now)}
        let yesterday=calendar.date(byAdding:.day,value:-1,to:now) ?? now
        prior=sorted.filter{$0.state == .done && calendar.isDate($0.updated,inSameDayAs:yesterday)}
        blockers=sorted.filter{$0.state == .uncertain || ($0.state == .failed && calendar.isDate($0.updated,inSameDayAs:now)) ||
            ($0.state != .done && ($0.progress+" "+$0.clarifications).range(of:#"(?i)(blocked|блокер|заблокован|чекаємо на)"#,options:.regularExpression) != nil)}
        notes=p.notes.filter{$0.retired != true && $0.resolvedBy==nil && (calendar.isDate($0.date,inSameDayAs:now) || calendar.isDate($0.date,inSameDayAs:yesterday))}
    }
    func text(english:Bool,evening:Bool=false) -> String {
        let lists:[(String,[WorkCard])]=[
            (english ? (evening ? "Completed today" : "Completed yesterday") : (evening ? "Завершено сьогодні" : "Завершено вчора"), evening ? done : prior),
            (english ? "Open work" : "У роботі та чернетках",open),
            (english ? "Needs attention" : "Потребує уваги",blockers)]
        return lists.map { name,items in
            let lines=items.prefix(8).map { "• "+String($0.goal.prefix(135)) }.joined(separator:"\n")
            return name+"\n"+(lines.isEmpty ? (english ? "No entries" : "Немає записів") : lines)
        }.joined(separator:"\n\n").withoutSecrets
    }
}
extension Assistant {
    func resetBriefing() {
        prepID=UUID();prepTask?.cancel();preparing=false
        dayDraft="";agenda=[];reviews=[];prepTopic="";prepHits=[];dayStatus="";briefing=MeetingBrief();prepKeys=[]
    }
    func dayRequest(_ mode:String, operation:@escaping @MainActor (Project,UUID) async throws -> Void) {
        guard let p=project,!preparing else {return}
        let key=UUID()
        prepID=key;preparing=true;dayStatus=mode
        prepTask=Task { [weak self] in
            guard let self,self.prepID==key else {return}
            defer {if self.prepID==key {self.preparing=false}}
            do {try await operation(p,key)} catch {
                guard !Task.isCancelled,self.prepID==key else {return}
                self.dayStatus="Джерело недоступне. "+error.localizedDescription
            }
        }
    }
    func prepareBriefing(_ raw:String) {
        let topic=String(raw.trimmed.withoutSecrets.prefix(250))
        guard !topic.isEmpty,!preparing else {return}
        prepTopic=topic;prepHits=[];briefing=MeetingBrief();prepKeys=[]
        dayRequest("Пошук на Mac…"){ [weak self] p,key in
            let (brief,found)=await MeetingBrief.collect(topic,p:p)
            guard let self,self.prepID==key,self.project?.id==p.id,self.project?.sources==p.sources,!Task.isCancelled else {return}
            self.briefing=brief;self.prepKeys=brief.keys
            self.prepHits=found
            self.dayStatus=found.isEmpty ? "Для цієї теми немає локальних підтверджень." : "До зустрічі · \(found.count) джерел на Mac"
        }
    }
    func loadToday() {
        guard !interfaceOnly, Bundle.main.object(forInfoDictionaryKey:"NSCalendarsFullAccessUsageDescription") != nil else {
            dayStatus="Календар доступний у встановленій програмі.";return
        }
        agenda=[]
        dayRequest("Запит доступу до Календаря…"){ [weak self] p,key in
            let store=EKEventStore()
            guard try await store.requestFullAccessToEvents() else {throw UIError("Немає доступу до подій. Можна ввести тему вручну.")}
            guard let self,self.prepID==key,self.project?.id==p.id,!Task.isCancelled,
                  let interval=Calendar.current.dateInterval(of:.day,for:Date()) else {return}
            let predicate=store.predicateForEvents(withStart:interval.start,end:interval.end,calendars:nil)
            self.agenda=store.events(matching:predicate).filter{$0.status != .canceled && $0.endDate>Date()}.sorted{$0.startDate<$1.startDate}.prefix(25).map {
                DayEvent(name:String(($0.title ?? "Подія").withoutSecrets.prefix(160)),start:$0.startDate,end:$0.endDate,allDay:$0.isAllDay)
            }
            self.dayStatus=self.agenda.isEmpty ? "Сьогодні більше немає зустрічей." : "Події лише на Mac."
            if let event=self.agenda.first(where:{!$0.allDay}) {
                Task { @MainActor in
                    if self.prepID==key && self.project?.id==p.id {self.prepareBriefing(event.name)}
                }
            }
        }
    }
    func loadReviews() {
        guard !interfaceOnly,!isLocal,project?.sources.github==true else {return}
        reviews=[]
        dayRequest("Читаю запити на рев’ю…"){ [weak self] p,key in
            let result=try await ResearchConnector.reviews(repository:p.sources.repository,mode:.online,allowed:p.sources.github)
            guard let self,!self.isLocal,self.prepID==key,self.project?.id==p.id,self.project?.sources==p.sources,!Task.isCancelled else {return}
            self.reviews=result;self.dayStatus="GitHub · на рев’ю \(result.count)"
        }
    }
}
enum DailyEnglish {
    static func convert(_ input:String) async throws -> String {
        guard #available(macOS 26.0,*) else {throw UIError("Потрібен локальний переклад у macOS 26 або новішій.")}
        let src=Locale.Language(identifier:"uk"), dst=Locale.Language(identifier:"en")
        guard await LanguageAvailability().status(from:src,to:dst) == .installed else {throw UIError("Для перекладу потрібна встановлена пара українська → англійська.")}
        let session=TranslationSession(installedSource:src,target:dst)
        var output=[String]()
        for line in input.components(separatedBy:"\n") {
            try Task.checkCancellation()
            guard line.range(of:#"[А-Яа-яІіЇїҐґЄє]"#,options:.regularExpression) != nil else {output.append(line);continue}
            let result=try await session.translate(line).targetText
            guard !result.trimmed.isEmpty, ResearchText.exactKeys(line).allSatisfy({ResearchText.includesKey($0,in:result)}),
                  line.filter(\.isNumber)==result.filter(\.isNumber)
            else {throw UIError("У перекладі змінився ключ або число. Залишено вихідний текст.")}
            output.append(result)
        }
        return output.joined(separator:"\n")
    }
}

struct DayView:View {
    @ObservedObject var model:Assistant
    @PanelState private var evening=false
    @PanelState private var english=true
    @PanelState private var calendar=false
    @PanelState private var translating=false
    @PanelState private var validNotes=Set<UUID>()
    @PanelState private var languageJob:Task<Void,Never>?
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if let p=model.project {
                    let day=ProjectDay(p)
                    HStack {
                        Text(Date.now.formatted(.dateTime.day().month(.wide).weekday(.wide).locale(Locale(identifier:"uk_UA")))).font(.headline)
                        Spacer()
                        Button("Очистити огляд") {model.resetBriefing()}.buttonStyle(.link)
                            .help("Скасувати підготовку й очистити огляд, події, результати пошуку та незбережений текст дня.")
                    }
                    Text("\(day.open.count) відкрито  ·  \(day.blockers.count) потребують уваги  ·  \(day.done.count) завершено сьогодні")
                        .foregroundStyle(Color.lagoon).font(.callout.bold())
                    meeting
                    if !model.dayStatus.isEmpty {Text(model.dayStatus).font(.caption).foregroundStyle(.secondary)}
                    BriefingView(model:model,p:p)
                    ForEach(model.prepHits) {hit in
                        Button {model.openHit(hit)} label: {
                            VStack(alignment:.leading,spacing:3) {
                                Text(hit.title).foregroundStyle(Color.lagoon).lineLimit(2)
                                Text(hit.detail).lineLimit(4)
                            }.font(.callout).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain).panelHover()
                            .accessibilityLabel("Джерело зустрічі · \(hit.title)").help("Відкрити джерело, знайдене для зустрічі.")
                    }
                    Divider()
                    PersonalView(model:model,project:p)
                    DisclosureGroup("Daily та вечірній підсумок") {
                        VStack(alignment:.leading,spacing:8) {
                            Toggle("Підсумок за сьогодні",isOn:$evening)
                                .help("Під час заповнення з карток показувати завершені сьогодні задачі замість учорашніх.")
                            Toggle("Англійські заголовки",isOn:$english)
                                .help("Під час заповнення з карток додати англійські назви розділів.")
                            HStack {
                                Button("Заповнити з карток") {model.dayDraft=day.text(english:english,evening:evening)}
                                    .help("Замінити текст чернетки підсумком із карток цього проєкту.")
                                Button(translating ? "Переклад…" : "Англійською на Mac") {
                                    let input=model.dayDraft, token=model.session
                                    translating=true
                                    languageJob=Task { @MainActor in
                                        defer {translating=false}
                                        do {
                                            let result=try await DailyEnglish.convert(input)
                                            guard !Task.isCancelled, model.session==token, model.dayDraft==input else {return}
                                            model.dayDraft=result
                                        } catch {if !Task.isCancelled, model.session==token {model.notice=error.localizedDescription}}
                                    }
                                }.disabled(translating || model.dayDraft.trimmed.isEmpty)
                                    .accessibilityLabel("Перекласти підсумок англійською на Mac").help(translating ? "Переклад триває." : model.dayDraft.trimmed.isEmpty ? "Заповніть чернетку перед перекладом." : "Замінити текст локальним перекладом з української. Потрібен мовний пакет macOS.")
                            }
                            TextField("Текст для перевірки",text:$model.dayDraft,axis:.vertical).lineLimit(3...12)
                                .accessibilityLabel("Чернетка підсумку дня").help("Звірте текст із картками перед копіюванням або збереженням.")
                            HStack {
                                Button("Скопіювати") {
                                    let pb=NSPasteboard.general
                                    pb.prepareForNewContents(with:.currentHostOnly)
                                    _=pb.setString(model.dayDraft.withoutSecrets,forType:.string)
                                }
                                    .accessibilityLabel("Скопіювати підсумок дня").help(model.dayDraft.trimmed.isEmpty ? "Спочатку заповніть чернетку." : "Скопіювати підсумок у буфер обміну на цьому Mac.")
                                Button("Зберегти підсумок") {
                                    model.saveNote(model.dayDraft,as:.summary,origin:"День · "+ProjectMemory.stamp(Date()))
                                    model.selectedNote=nil;model.page = .notes
                                }.disabled(model.dayDraft.count>1200)
                                    .help(model.dayDraft.trimmed.isEmpty ? "Спочатку заповніть чернетку." : model.dayDraft.count > 1200 ? "Скоротіть підсумок до 1200 символів." : "Додати підсумок до нотаток проєкту.")
                            }.disabled(model.dayDraft.trimmed.isEmpty)
                            Text("Звірте переклад із картками. До 1200 символів для нотатки.").font(.caption)
                        }
                    }
                        .help("Підготувати текст до щоденної зустрічі або огляд за сьогодні.")
                    Text("Задачі та блокери").font(.headline)
                    ForEach(day.blockers+day.open.filter{card in !day.blockers.contains{$0.id==card.id}}) {card in
                        Button {
                            guard model.editor==nil || model.editor==card else { model.notice="Збережіть відкриту чернетку.";return }
                            model.editor=card;model.page = .work
                        } label: {
                            VStack(alignment:.leading){
                                Text(card.goal).lineLimit(2)
                                Text([card.state.rawValue,card.owner,card.deadline].compactMap{$0}.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                            }.multilineTextAlignment(.leading)
                        }.buttonStyle(.plain).panelHover()
                            .help(model.editor != nil && model.editor != card ? "Спочатку збережіть відкриту чернетку." : "Відкрити картку задачі, статус і результати.")
                    }
                    if day.open.isEmpty && day.blockers.isEmpty {Text("Немає відкритих карток.").font(.callout)}
                    Text("Рішення та нотатки за два дні").font(.headline)
                    let recent=day.notes.filter{($0.files ?? []).isEmpty || validNotes.contains($0.id)}
                    ForEach(recent.prefix(12)) { note in
                        Button {model.selectedNote=note.id;model.page = .notes} label: {
                            Text(note.text).multilineTextAlignment(.leading).lineLimit(3)
                        }.buttonStyle(.plain).panelHover()
                            .help("Перейти до повної нотатки з її джерелами та пов’язаними задачами.")
                    }
                    if recent.isEmpty {Text("Поки немає записів.").font(.callout)}
                    Divider()
                    Text("GitHub · мої рев’ю").font(.headline)
                    if !model.isLocal && p.sources.github && ResearchRequest.validRepository(p.sources.repository) {
                        Button("Оновити · "+p.sources.repository) {model.loadReviews()}.disabled(model.preparing)
                            .accessibilityLabel("Оновити запити на рев’ю в \(p.sources.repository)").help(model.preparing ? "Дочекайтеся завершення підготовки." : "Запитати в GitHub список запитів на ваше рев’ю.")
                        ForEach(model.reviews){hit in Button(hit.title+" · "+hit.detail){model.openHit(hit)}.buttonStyle(.link).help("Відкрити запит на рев’ю в GitHub.") }
                    } else {Text("Потрібен онлайн-режим і дозвіл GitHub для репозиторію проєкту.").font(.caption)}
                } else {Button("Вибрати проєкт"){model.pickFolder()}.help("Закріпити папку для огляду задач і нотаток.") }
            }.padding(15).frame(maxWidth:.infinity,alignment:.leading)
        }.task(id:model.project?.id){
            guard let p=model.project else {return}
            let unavailable=await Task.detached{MemoryFile.staleIDs(p)}.value
            if !Task.isCancelled {validNotes=Set(p.notes.map(\.id)).subtracting(unavailable)}
        }.onAppear{model.defaultBriefing()}.onChange(of:model.session){_,_ in model.dayDraft="";languageJob?.cancel()}.onDisappear{languageJob?.cancel()}
    }
    var meeting:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("Підготовка до зустрічі").font(.headline)
                Spacer()
                Button("Календар…"){calendar=true}.buttonStyle(.link)
                    .accessibilityLabel("Прочитати події календаря").help("Показати умови доступу до подій Календаря на сьогодні.")
            }
            ForEach(model.agenda) { event in
                Button((event.allDay ? "Увесь день" : event.start.formatted(date:.omitted,time:.shortened))+"  "+event.name) {
                    model.prepareBriefing(event.name)
                }.buttonStyle(.plain).lineLimit(2)
                    .help("Підготувати огляд за назвою зустрічі з локальних джерел.")
            }
            HStack {
                TextField("Тема, PR або номер задачі",text:$model.prepTopic)
                    .onSubmit{model.prepareBriefing(model.prepTopic)}
                        .accessibilityLabel("Тема підготовки до зустрічі").help("Уведіть тему й натисніть Return для пошуку на Mac.")
                Button("Підготувати") {model.prepareBriefing(model.prepTopic)}.disabled(model.prepTopic.trimmed.isEmpty).panelHover()
                    .accessibilityLabel("Підготувати огляд зустрічі").help(model.preparing ? "Триває підготовка огляду." : model.prepTopic.trimmed.isEmpty ? "Спочатку введіть тему, PR або номер задачі." : "Знайти джерела за темою та підготувати огляд на Mac.")
            }
        }.disabled(model.preparing)
        .alert("Прочитати сьогоднішні події?",isPresented:$calendar) {
            Button("Показати на Mac") {model.loadToday()}
                .help("Запросити доступ до Календаря й показати назви та час подій.")
            Button("Скасувати",role:.cancel){}
                .help("Повернутися до ручного введення теми.")
        } message:{Text("macOS запитає повний доступ. Програма тільки читає назви та час подій, не зберігає їх у профілі й не надсилає моделі.")}
    }
}
