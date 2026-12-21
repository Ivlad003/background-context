import SwiftUI

extension Assistant {
    static let connectionPrompt="Reply with just BC_READY. Do not call any tools or access files."
    func cancelConnection() {
        connectionTask?.cancel()
        connectionTask=nil
        if let probing {connectionReport[probing]="Перевірку скасовано"}
        probing=nil
    }
    func connect(_ agent:LocalAgent) {
        guard !isLocal,!interfaceOnly,!busy,!locked,!active,!continuous,probing==nil,
              answerPlan==nil,meetingReview==nil else {return}
        let token=session, projectID=project?.id
        let probe=calls.agent
        probing=agent
        connectionReport[agent]="Перевіряю…"
        connectionTask=Task { [weak self] in
            do {
                let reply:String
                if agent == .cursor {
                    // Cursor is executor-only. Test its login in a disposable folder, never in the user's project.
                    let folder=FileManager.default.temporaryDirectory.appending(path:"BC-Probe-\(UUID())")
                    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                    defer {try? FileManager.default.removeItem(at:folder)}
                    reply=try await probe(Self.connectionPrompt,agent,folder,.online,.executor,true)
                } else {
                    reply=try await probe(Self.connectionPrompt,agent,nil,.online,.assistant,false)
                }
                guard reply.trimmed == "BC_READY" else {throw UIError("CLI не підтвердив готовність. Перевірте вхід і формат відповіді.")}
                try Task.checkCancellation()
                guard let self,self.session==token,self.project?.id==projectID,!self.isLocal,self.probing==agent else {return}
                defer { self.probing=nil;self.connectionTask=nil }
                guard !self.busy,!self.locked,!self.active,!self.continuous,self.answerPlan==nil else {
                    self.connectionReport[agent]="Стан змінився. Повторіть перевірку.";return
                }
                let before=self.prefs
                if projectID != nil {
                    self.editProject {
                        if agent.supportsAssistant {$0.agent=agent}
                        $0.preferredWorker=agent
                    }
                } else if agent.supportsAssistant { self.prefs.defaultAgent=agent }
                guard self.storageOK else {self.prefs=before;self.connectionReport[agent]="Не вдалося зберегти вибір.";return}
                self.connectionReport[agent]="Відповідь перевірено"
                self.notice=agent.title+" · "+(agent.supportsAssistant ? "підключено до чату" : "вибрано для задач")
            } catch {
                guard !Task.isCancelled,let self,self.probing==agent,self.session==token else {return}
                self.probing=nil;self.connectionTask=nil
                if agent == .kiro && (error as? AgentError) == .failed {
                    self.connectionReport[agent]="Перевірте вхід через kiro-cli login або ключ KIRO_API_KEY."
                } else if (error as? AgentError) == .authorization {
                    self.connectionReport[agent]="Увійдіть у "+agent.title+" та повторіть перевірку."
                } else {self.connectionReport[agent]=error.localizedDescription}
            }
        }
    }
}

struct QuickAgents:View {
    @ObservedObject var model:Assistant
    @PanelState private var revision=0
    @PanelState private var selecting=false
    var unavailable:Bool {
        model.isLocal || model.locked || model.busy || model.active || model.continuous ||
        model.probing != nil || model.meetingReview != nil || model.answerPlan != nil || selecting
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Label(model.project?.name ?? "Чат без проєкту",systemImage:"bolt.fill").font(.headline)
            Text("Підключення надсилає один тест BC_READY без ваших файлів. Можлива оплата за тарифом CLI. Після відповіді агент стає основним для чату та нових задач.").font(.caption).foregroundStyle(.secondary)
            if model.isLocal {Text("Щоб підключити CLI, виберіть «Голос → Онлайн».").font(.caption)}
            ForEach(LocalAgent.allCases) { agent in row(agent) }.id(revision)
            if let worker=model.project?.preferredWorker {
                Button("Повернути автодобір задач замість \(worker.title)") {model.editProject{$0.preferredWorker=nil}}.buttonStyle(.link).disabled(unavailable)
                    .help(unavailable ? "Завершіть активну дію та виберіть онлайн-режим." : "Знову пропонувати виконавця за метою кожної задачі.")
            }
            DisclosureGroup("Ключі й власний CLI") {
                VStack(alignment:.leading,spacing:6) {
                    Text("Kiro CLI · вхід через kiro-cli login або ключ").font(.caption)
                    KeyEditor(label:"KIRO_API_KEY",exists:{AgentService.hasKiroKey},save:AgentService.setKiroKey)
                    Text("Cursor CLI · лише задачі").font(.caption)
                    KeyEditor(label:"CURSOR_API_KEY",exists:{AgentService.hasCursorKey},save:AgentService.setCursorKey)
                    Text("Власний CLI має приймати текст зі stdin та повертати відповідь через stdout. Вибирайте лише довірений нативний файл. Зміна файла потребує повторного вибору.").font(.caption)
                    Button("Вибрати виконуваний файл…"){pickCLI()}
                        .accessibilityLabel("Вибрати власний CLI").help("Вибрати довірену нативну програму, яка приймає текст через стандартний ввід.")
                    if let record=CommandProfile.current {
                        Text(record.path).font(.caption).textSelection(.enabled)
                        Button("Забути файл"){CommandProfile.forget();model.connectionReport[.cli]=nil;revision+=1}
                            .accessibilityLabel("Забути вибраний файл CLI").help("Прибрати прив’язку до програми. Файл залишиться на Mac.")
                    }
                }.disabled(unavailable)
            }
                .help("Налаштувати ключі Kiro, Cursor і власну командну програму.")
            Divider()
        }
    }
    @ViewBuilder func row(_ agent:LocalAgent)->some View {
        let installed=agent.isInstalled
        let active=agent==model.chatAgent
        let worker=model.project?.preferredWorker==agent
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:7) {
                Image(systemName:installed ? (active || worker ? "checkmark.circle.fill":"circle") : "circle.dotted")
                    .foregroundStyle(installed ? Color.lagoon : .secondary)
                VStack(alignment:.leading,spacing:1) {
                    Text(agent.title).font(.callout.bold())
                    Text(!installed ? "Не знайдено" : active ? (worker ? "Чат і задачі" : "Вибрано для чату") : worker ? "Для задач" : (agent.canEditFiles ? "Доступний" : "Текстові відповіді")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.probing==agent {
                    Button("Скасувати"){model.cancelConnection()}
                        .accessibilityLabel("Скасувати перевірку \(agent.title)").help("Зупинити тест підключення.")
                } else if installed {
                    Button(model.connectionReport[agent]=="Відповідь перевірено" && (active || worker) ? "Перевірити":"Підключити") {model.connect(agent)}
                        .disabled(unavailable || (agent == .cursor && model.project==nil))
                            .accessibilityLabel("Перевірити підключення \(agent.title)").help(model.isLocal ? "У розділі «Голос» виберіть «Онлайн»." : agent == .cursor && model.project == nil ? "Спочатку закріпіть папку проєкту для задач Cursor." : unavailable ? "Завершіть поточну дію перед перевіркою." : "Надіслати тест BC_READY і вибрати агента після відповіді. Можлива оплата.")
                } else if let link=agent.setup {
                    Link("Встановити ↗",destination:link).disabled(model.isLocal)
                        .accessibilityLabel("Відкрити інструкцію для \(agent.title)").help(model.isLocal ? "Сторінка встановлення доступна онлайн." : "Відкрити інструкцію зі встановлення у браузері.")
                } else {
                    Button("Вибрати…"){pickCLI()}.disabled(unavailable)
                        .accessibilityLabel("Вибрати файл власного CLI").help(unavailable ? "Завершіть поточну дію й увімкніть онлайн-режим." : "Указати довірений виконуваний файл macOS.")
                }
            }
            if let status=model.connectionReport[agent] {
                Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.padding(8).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:10))
    }
    func pickCLI() {
        guard !unavailable,!model.interfaceOnly else {return}
        let panel=NSOpenPanel()
        panel.prompt="Вибрати CLI"
        panel.canChooseDirectories=false
        panel.allowsMultipleSelection=false
        panel.showsHiddenFiles=true
        guard panel.runModal() == .OK,let url=panel.url else {return}
        selecting=true
        Task { @MainActor in
            defer {selecting=false}
            do {
                let record=try await Task.detached {try CommandProfile(file:url)}.value
                try record.register()
                model.connectionReport[.cli]=nil
                revision+=1
            } catch {model.notice="Потрібен окремий виконуваний файл macOS без оболонки чи скрипту."}
        }
    }
}
