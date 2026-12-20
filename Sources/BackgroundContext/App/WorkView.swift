import SwiftUI

struct WorkView: View {
    @ObservedObject var model: Assistant
    var body: some View {
        ScrollView {
            VStack(alignment:.leading, spacing:12) {
                if let p = model.project {
                    if let draft = model.editor {
                        let binding = Binding(get:{model.editor?.id == draft.id ? (model.editor ?? draft) : draft},
                                              set:{ if model.editor?.id == draft.id { model.editor = $0 } })
                        EditorView(model:model, item:binding, project:p).id(binding.wrappedValue.id)
                    } else {
                        HStack {
                            Text("Задачі · \(p.tasks.count)").font(.headline)
                            Spacer()
                            if p.activeWebhook != nil && !model.isLocal {
                                if p.inbox == nil {
                                    Button("Отримати із Zapier") { model.pullWebhooks() }.disabled(model.locked || model.busy).overlayCheck(model,"pull-zapier")
                                } else {
                                    Menu("Отримати") {
                                        Button("Отримати із Zapier") { model.pullWebhooks() }
                                        Button("Чернетки Telegram, PLAUD і MCP") { model.pullInbox() }
                                    }.disabled(model.locked || model.busy)
                                }
                            } else if p.inbox != nil && !model.isLocal {
                                Button("Отримати"){model.pullInbox()}.disabled(model.locked || model.busy).help("Отримати вхідні чернетки")
                            }
                            Button("Нова задача") { model.draft() }
                        }
                        if p.tasks.isEmpty {
                            Text("Визначте мету й результат. Чернетка зберігається на цьому Mac. Виконання потребує окремого підтвердження.")
                                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                        ForEach(p.tasks) { card in
                            Button { model.editor = card } label: {
                                VStack(alignment:.leading,spacing:6) {
                                    Text(card.goal).lineLimit(3).multilineTextAlignment(.leading).font(.headline)
                                    if card.intakeRef != nil {Text(card.context).font(.caption).lineLimit(1).foregroundStyle(.secondary)}
                                    Text(card.worker.title).font(.caption).foregroundStyle(.secondary)
                                    Text(card.state.rawValue).foregroundStyle(Color.lagoon)
                                }.frame(maxWidth:.infinity,alignment:.leading).padding(12).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:12)).panelHover()
                            }.buttonStyle(.plain)
                        }
                    }
                } else { Button("Закріпити проєкт…") { model.pickFolder() } }
            }.padding(15).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}

struct EditorView: View {
    @ObservedObject var model: Assistant
    @Binding var item: WorkCard
    let project: Project
    @PanelState private var confirm: WorkCard?
    var explanation: String {
        switch item.worker {
        case .unassigned: return "Виберіть виконавця для цієї задачі."
        case .acp(let adapter): return adapter.unavailableReason ?? "Нова сесія ACP у \(project.path). Агент може отримати дані проєкту та змінити його файли в межах підтвердженої задачі."
        case .brief: return "Застосунок підбере збіги в локальних файлах і збереже огляд у картці."
        case .cli(let cli) where !cli.canEditFiles:
            return "Виконавець отримає текст картки без доступу до папки та поверне текстову відповідь."
        case .cli: return "Агент отримає картку й доступ на зміну файлів у \(project.path). Може передавати дані своєму провайдеру."
        case let .harness(id,_):
            guard let (binding,server)=project.harness(id) else {return "Підключення недоступне. Перевірте дозволи в налаштуваннях."}
            return "Текст картки отримає "+server.url+" · "+binding.tool+" ("+binding.field+"). Інструмент може змінити дані."
        case let .mcp(sid,_,_):
            let endpoint = project.servers.first { $0.id == sid }?.url ?? "Недоступний сервер"
            return "Весь текст картки буде передано на \(endpoint). Сервер створить задачу та призначить її агенту."
        }
    }
    var body: some View {
        HStack {
            Button { model.editor = nil } label: { Label("До списку",systemImage: "chevron.left") }.buttonStyle(.link)
            Spacer()
            Text(item.state.rawValue).foregroundStyle(Color.lagoon)
        }
        if let id=item.noteID, project.notes.contains(where:{$0.id==id}) {
            Button("Відкрити пов’язану нотатку") {model.selectedNote=id;model.page = .notes}.buttonStyle(.link)
        }
        if item.state == .draft {
            field("Мета", $item.goal)
                .onChange(of:item.goal) { _,_ in if !project.manualWorker && (item.reason != "" || item.goal.count <= 1) { model.suggest(&item) } }
            field("Очікуваний результат",$item.expected)
            field("Контекст",$item.context)
            field("Уточнення",$item.clarifications)
            field("Як перевірити результат",$item.verification)
            HStack {
                field("Відповідальний",Binding(get:{item.owner ?? ""},set:{item.owner=$0.trimmed.isEmpty ? nil : $0}))
                field("Строк",Binding(get:{item.deadline ?? ""},set:{item.deadline=$0.trimmed.isEmpty ? nil : $0}))
            }
            DisclosureGroup("Чернетка для Jira та Multica") {
                Text(item.jiraDraft).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                Button("Скопіювати для Jira") { model.copyJira(item) }.disabled(!item.ready)
                Text("Для Multica оберіть сервер і виконавця нижче. Публікація потребує підтвердження.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SkillChoice(model:model,selected:$item.skillID,topic:item.goal + " " + item.context)
            if let skill = model.effectiveGuidance.skill(item.skillID), !skill.expected.isEmpty {
                Button("Взяти очікуваний результат із навички") { item.expected = skill.expected }.buttonStyle(.link)
            }
            worker
            if item.worker != .brief && item.worker != .unassigned {
                DisclosureGroup("Що отримає виконавець") {
                    Text(model.effectiveGuidance.taskBody(item)).textSelection(.enabled).font(.callout).fixedSize(horizontal:false,vertical:true)
                }
            }
            Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if project.duplicate(of: item) {
                Text("Уже є задача з такою самою метою. Уточніть мету перед запуском.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Зберегти чернетку") { if model.storeDraft(item) { model.editor = nil } }.disabled(item.key.isEmpty)
                Spacer()
                Button("Запустити…") { confirm = item }.buttonStyle(.borderedProminent)
                    .disabled(!item.canStart(model.access, model.prefs.mode, confirmed:true) || project.duplicate(of: item) || model.locked || model.busy)
            }
            if model.access == .assistant { Text("Для запуску виберіть «Виконавець».").font(.caption) }
        } else {
            Text(item.details).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            Divider()
            Text(item.worker.title).font(.headline)
            Text(item.progress).textSelection(.enabled)
            if let id = item.remoteID {
                Text(id).textSelection(.enabled)
                if item.state == .sent {
                    Button("Оновити статус") {
                        model.poll?.cancel()
                        model.poll = Task { await model.refresh(item); if !Task.isCancelled { model.resumePolling() } }
                    }.disabled(model.isLocal)
                }
            }
            if !item.result.isEmpty { Text(item.result).textSelection(.enabled).fixedSize(horizontal:false,vertical:true) }
            if item.state == .review {
                Button("Перевірено · завершити") { model.update(item.id) { $0.state = .done; $0.progress = "Користувач підтвердив результат." } }
            }
            if item.state == .uncertain {
                Button("Звірено · закрити без повтору") { model.update(item.id) { $0.state = .failed } }
            }
            if item.state == .running && item.worker != .brief {
                if !model.acpProgress.isEmpty { Text(model.acpProgress).font(.callout).foregroundStyle(.secondary) }
                Button("Скасувати запуск") { model.cancelWork(item.id) }
            }
        }
        Color.clear.frame(height:1)
            .alert("Запустити через \(item.worker.title)?", isPresented: Binding(get:{confirm != nil},set:{ if !$0 { confirm = nil } }),presenting:confirm) { approved in
                Button("Підтвердити запуск") { if item == approved { model.run(approved,confirmed:true) } }
                Button("Скасувати",role:.cancel) {}
            } message: { approved in Text(approved.goal + "\n\n" + explanation) }
    }
    func field(_ label: String,_ binding: Binding<String>) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label).font(.caption.bold()).foregroundStyle(.secondary)
            TextField(label,text:binding,axis:.vertical).lineLimit(1...5).accessibilityLabel(label)
        }
    }
    @ViewBuilder var worker: some View {
        HStack {
            Menu {
                Button("Застосунок · огляд") { choose(.brief) }
                if !model.isLocal {
                    ForEach(LocalAgent.allCases) { agent in
                        Button(agent.title) { choose(.cli(agent)) }.disabled(!agent.isInstalled)
                    }
                    ForEach(ACPAdapter.allCases) { adapter in
                        Button(adapter.title) { choose(.acp(adapter)) }.disabled(adapter.unavailableReason != nil)
                    }
                    ForEach(project.harnesses ?? []){ harness in
                        Button("Harness · "+harness.name){choose(.harness(harness.id,harness.name))}
                            .disabled(project.harness(harness.id)==nil)
                    }
                    ForEach(project.servers.filter({ $0.enabled && $0.allowRead && $0.allowWrite && $0.isValidated })) { server in
                        Menu(server.name) {
                            Button("Отримати агентів") { model.loadAgents(server) }
                            ForEach(model.remoteOptions[server.id] ?? []) { agent in
                                Button(agent.name) { choose(.mcp(server.id,agent.id,agent.name)) }
                            }
                        }
                    }
                }
            } label: { Text(item.worker.title).lineLimit(1) }
            if !project.manualWorker { Button("Порадити") { model.suggest(&item) } }
        }
        if !item.reason.isEmpty { Text(item.reason).font(.caption).foregroundStyle(Color.lagoon) }
    }
    func choose(_ worker: Worker) { item.worker = worker; item.reason = "" }
}

struct NotesView: View {
    @ObservedObject var model:Assistant
    @PanelState private var text=""
    @PanelState private var query=""
    @PanelState private var editing:UUID?
    @PanelState private var revised=""
    @PanelState private var history=false
    @PanelState private var deleting:UUID?
    @PanelState private var kind: NoteType = .decision
    private func visible(_ project:Project) -> [ProjectNote] {
        project.notes.filter { n in
            if let focus=model.selectedNote {return n.id==focus}
            return (history || (n.retired != true && n.resolvedBy==nil)) && (query.trimmed.isEmpty ||
                (n.text+" "+(n.origin ?? "")).localizedCaseInsensitiveContains(query.trimmed))
        }
    }
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:12) {
                if let p=model.project {
                    if model.selectedNote != nil {
                        Button("Усі нотатки"){model.selectedNote=nil;query=""}.buttonStyle(.link)
                    } else {
                        TextField("Пошук у нотатках",text:$query).textFieldStyle(.roundedBorder)
                        DisclosureGroup("Нова нотатка",isExpanded:Binding(get:{!text.isEmpty || p.notes.isEmpty || expanded},set:{expanded=$0})) {
                            Picker("Тип",selection:$kind) {
                                ForEach(NoteType.allCases,id:\.self){Text($0.rawValue).tag($0)}
                            }.pickerStyle(.segmented).labelsHidden()
                            TextField("Коротко зафіксуйте домовленість…",text:$text,axis:.vertical).lineLimit(2...5)
                            Button("Зберегти на Mac") {
                                model.saveNote(text,as:kind)
                                if model.storageOK {text="";query="";expanded=false}
                            }.disabled(text.trimmed.isEmpty || text.count>1200)
                        }
                        Toggle("Показати попередні версії",isOn:$history).font(.caption)
                    }
                    ForEach(visible(p)) { n in
                        Divider()
                        HStack {
                            Text(n.retired==true || n.resolvedBy != nil ? "Замінено" : n.kind.rawValue).foregroundStyle(Color.lagoon)
                            Text(ProjectMemory.stamp(n.date)).foregroundStyle(.secondary)
                            Spacer()
                            Glyph("trash","Видалити нотатку"){deleting=n.id}.disabled(model.busy || model.locked)
                        }.font(.caption)
                        if let origin=n.origin {Text(origin).font(.caption.bold()).textSelection(.enabled)}
                        NoteEvidenceView(model:model,note:n,project:p)
                        if editing==n.id {
                            TextField("Уточнення",text:$revised,axis:.vertical).lineLimit(2...10)
                            HStack {
                                Button("Скасувати"){editing=nil}
                                Button("Зберегти нову версію"){model.replaceNote(n,with:revised);editing=nil}
                                    .disabled(revised.trimmed.isEmpty || revised.count>1200 || model.busy || model.locked)
                            }
                        } else {
                            Text(n.text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                            if n.retired != true && n.resolvedBy==nil {
                                HStack {
                                    Button("Уточнити"){revised=n.text;editing=n.id}
                                    Button("До задачі"){model.prepareTask(n.text,origin:n.origin ?? ProjectMemory.stamp(n.date),noteID:n.id)}
                                }.buttonStyle(.link)
                            }
                            ForEach(p.tasks.filter{$0.noteID==n.id}) { task in
                                Button("Пов’язана задача · "+task.goal) {
                                    guard model.editor==nil || model.editor==task else {model.notice="Збережіть відкриту чернетку.";return}
                                    model.editor=task;model.page = .work
                                }.buttonStyle(.link)
                            }
                        }
                    }
                } else {Button("Закріпити проєкт…"){model.pickFolder()}}
            }.padding(15).frame(maxWidth:.infinity,alignment:.leading)
        }.alert("Видалити цю версію нотатки?",isPresented:Binding(get:{deleting != nil},set:{if !$0 {deleting=nil}}),presenting:deleting) { id in
            Button("Видалити",role:.destructive){model.deleteNote(id)}
            Button("Скасувати",role:.cancel){}
        } message:{_ in Text("Текст, перенесений у збережені картки або інші версії, залишиться в них.")}
        .onChange(of:model.session){_,_ in text="";query="";editing=nil;revised="";history=false;expanded=false}
    }
    @PanelState private var expanded=false
}
