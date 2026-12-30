import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor final class TernWindow: NSWindowController, NSWindowDelegate {
    private let voice:TernVoice
    init(_ app:Assistant,shortcut:Bool) {
        voice=TernVoice(app)
        let panel=NSWindow(contentRect:NSRect(x:0,y:0,width:740,height:710),
            styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        super.init(window:panel)
        panel.title="Tern · Background Context"
        panel.isReleasedWhenClosed=false
        panel.isRestorable=false
        panel.contentMinSize=NSSize(width:610,height:490)
        panel.delegate=self
        let view=NSHostingView(rootView:TernView(app:app,voice:voice,shortcut:shortcut))
        view.sizingOptions=[]
        panel.contentView=view
        panel.center()
    }
    required init?(coder:NSCoder) {nil}
    func resumeReview() {voice.recoverReport()}
    func present(record:Bool) {
        guard window?.attachedSheet == nil else {return}
        NSApp.activate(ignoringOtherApps:true)
        window?.makeKeyAndOrderFront(nil)
        if record {voice.microphone()} else {voice.open()}
    }
    func windowWillClose(_ notification:Notification) {voice.closeWindow()}
    func windowWillMiniaturize(_ notification:Notification) {
        if voice.capturing {voice.stop()}
    }
}

private struct TernView: View {
    @ObservedObject var app:Assistant
    @ObservedObject var voice:TernVoice
    let shortcut:Bool
    @FocusState private var typing:Bool
    private var locked:Bool {voice.busy || voice.blocked != nil}
    private var talking:Bool {voice.phase == .speaking || voice.phase == .preparing}
    private var inProgress:Bool {voice.phase == .working || voice.phase == .applying}
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Image(systemName:"waveform.circle.fill").font(.system(size:32)).foregroundStyle(.tint)
                VStack(alignment:.leading,spacing:3) {
                    Text("Tern").font(.title2.bold())
                    Label(app.project?.name ?? "Проєкт не вибрано",systemImage:"folder")
                        .lineLimit(1).foregroundStyle(.secondary).help(voice.root?.path ?? "")
                }
                Spacer()
                Toggle("Озвучувати",isOn:$voice.spoken).toggleStyle(.switch).controlSize(.small)
                    .help("Модель і голос у профілі Tern або налаштуваннях Background Context")
                Button {voice.showHelp.toggle()} label: {Image(systemName:"questionmark.circle")}
                    .buttonStyle(.plain).font(.title2).help("Приклади команд")
            }.padding(.horizontal,22).padding(.vertical,14)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    controls
                    if voice.pairAvailable {pairControls}
                    if voice.showHelp {helpText}
                    runs
                    agents
                    plan
                }.padding(20).frame(maxWidth:.infinity,alignment:.leading)
            }
            Divider()
            HStack {
                Text("Українська  ·  OpenRouter  ·  без звуку програм").help(voice.voiceInfo)
                Spacer()
                Text(shortcut ? "Одна команда   ⌃⌥T" : "Клавіші ⌃⌥T зайняті")
            }.font(.callout).foregroundStyle(.secondary).padding(.horizontal,20).padding(.vertical,10)
        }
        .onChange(of:voice.spoken) {if !voice.spoken && talking {voice.stop()}}
        .onChange(of:voice.root) {voice.planVisible=false;voice.reset();voice.recoverReport()}
        .onChange(of:app.isLocal) {voice.planVisible=false;voice.reset();voice.recoverReport()}
        .onChange(of:app.microphoneOff) {if app.microphoneOff && voice.capturing {voice.stop()}}
        .onChange(of:voice.blocked) {
            if voice.blocked != nil {voice.watch=false;voice.clearPending();if voice.capturing || talking {voice.stop()}}
        }
        .task(id:voice.watch) {
            guard voice.watch else {return}
            while !Task.isCancelled {
                do {try await Task.sleep(for:.seconds(7))} catch {return}
                if !locked && voice.watch && voice.pending==nil && !voice.planVisible {voice.refresh(watching:true)}
            }
        }
        .sheet(isPresented:$voice.planVisible) {
            VStack(alignment:.leading,spacing:12) {
                Text(voice.plan?.name ?? "План").font(.headline)
                ScrollView([.horizontal,.vertical]) {
                    Text(String(decoding:voice.plan?.content ?? Data(),as:UTF8.self))
                        .textSelection(.enabled).font(.system(.callout,design:.monospaced)).fixedSize()
                }.frame(width:620,height:400)
                HStack {Spacer();Button("Закрити") {voice.planVisible=false}.keyboardShortcut(.cancelAction)}
            }.padding(22)
        }
    }
    private var pairControls:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Button {voice.submit("Запусти подвійне рев’ю")} label:{
                    Label("За профілем",systemImage:"person.2.fill")
                }.buttonStyle(.borderedProminent).disabled(locked || voice.pending != nil || voice.following)
                Button("Своє завдання") {voice.draft="Запусти подвійне рев’ю, "; typing=true}
                    .disabled(locked || voice.pending != nil || voice.following)
                Text("2 Cursor → Fable 5.2").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if let t=voice.ticket {
                    Text(t.id).font(.system(.callout,design:.monospaced))
                    Button("Озвуч звіт") {voice.submit("Озвуч звіт")}.disabled(locked || voice.pending != nil)
                }
            }
            if voice.following {
                Text("Стежу за рев’ю. Після завершення надам звіт.").foregroundStyle(.secondary)
            } else if let result=voice.reviewReport {
                Text(result.details).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                if let location=result.location {Button("Відкрити матеріали рев’ю") {NSWorkspace.shared.open(location)}}
            } else {
                Text("Скажіть «Запусти подвійне рев’ю, перевір зміну кількості в кошику» або введіть власне завдання. Без завдання виконається готовий профіль.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
    private var controls:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(alignment:.top,spacing:16) {
                Button {voice.microphone()} label: {
                    Image(systemName:voice.capturing ? "stop.fill" : "mic.fill")
                        .font(.system(size:23)).foregroundStyle(.white).frame(width:54,height:54)
                        .background(voice.capturing ? Color.red : Color.accentColor,in:Circle())
                        .overlay(Circle().stroke(Color.red.opacity(voice.level),lineWidth:5))
                }.buttonStyle(.plain).disabled(inProgress || voice.blocked != nil)
                    .accessibilityLabel(voice.capturing ? "Зупинити запис" : "Сказати команду")
                    .help("Одна репліка до паузи. Повторне натискання скасує запис.")
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        if inProgress || voice.phase == .preparing {ProgressView().controlSize(.small)}
                        Text(voice.phase.rawValue).font(.headline).foregroundStyle(.secondary)
                        Spacer()
                        if talking {Button("Зупинити голос") {voice.stop()}}
                        else {Button {voice.replay()} label:{Image(systemName:"speaker.wave.2")}.disabled(locked).help("Повторити голосом")}
                    }
                    if !voice.transcript.isEmpty {Text(voice.transcript).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)}
                    Text(voice.answer).font(.system(size:16,weight:.medium)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }
            }
            if let reason=voice.blocked {Label(reason,systemImage:"lock.fill").foregroundStyle(.orange)}
            else if !voice.issue.isEmpty {Label(voice.issue,systemImage:"exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)}
            if let pending=voice.pending {confirmation(pending)}
            HStack {
                TextField("Введіть команду або натисніть мікрофон",text:$voice.draft)
                    .textFieldStyle(.roundedBorder).focused($typing).onSubmit {if !locked {voice.submitDraft()}}
                Button("Надіслати") {voice.submitDraft()}.disabled(locked || voice.draft.trimmed.isEmpty)
            }.controlSize(.large)
            HStack {
                Button("Покажи запуски") {voice.submit("Покажи запуски")}
                Button("Покажи агентів") {voice.submit("Покажи агентів")}
                Button("Статус вибраного") {voice.submit("Статус")}.disabled(voice.current==nil)
            }.disabled(locked || voice.pending != nil)
        }.padding(16).background(.background,in:RoundedRectangle(cornerRadius:14))
    }
    private func confirmation(_ request:TernConfirmation) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Label(request.change.title,systemImage:"hand.raised.fill").font(.headline)
            Text(request.project.path).lineLimit(2).font(.callout).foregroundStyle(.secondary)
            Text(request.change.preview).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            Text("Скажіть окремо «Підтверджую» або «Не треба». Є 75 секунд.").font(.callout)
            HStack {
                Button("Відмінити") {voice.decide(false)}
                if case .start=request.change {Button("Переглянути YAML") {voice.planVisible=true}}
                Spacer()
                Button("Підтвердити") {voice.decide(true)}.buttonStyle(.borderedProminent)
            }.disabled(locked && !talking)
        }.padding(12).background(.orange.opacity(0.12),in:RoundedRectangle(cornerRadius:10))
    }
    private var runs:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Runs · \(voice.snapshot.runs.count)").font(.title3.bold())
                Button {voice.refresh()} label: {Image(systemName:"arrow.clockwise")}.buttonStyle(.plain).help("Оновити")
                Spacer()
                Toggle("Стежити за вибраним",isOn:$voice.watch).disabled(voice.current==nil)
                    .help("Перевіряти кожні 7 секунд і повідомляти про зміни статусу й запити на схвалення")
            }
            if voice.snapshot.runs.isEmpty {Text("Немає завантажених запусків").foregroundStyle(.secondary)}
            ForEach(Array(voice.snapshot.runs.enumerated()),id:\.element.id) { index,run in
                let chosen=run.id==voice.selected
                VStack(alignment:.leading,spacing:8) {
                    Button {voice.choose(run.id)} label: {
                        HStack {
                            Image(systemName:chosen ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor)
                            Text("\(index+1). \(run.name)").fontWeight(.medium).lineLimit(1)
                            Text(run.id).font(.system(.callout,design:.monospaced)).foregroundStyle(.secondary)
                            Spacer()
                            Text("\(run.done)/\(run.tasks.count)").monospacedDigit()
                            status(run.status)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if chosen {
                        Divider()
                        actions(run,nil)
                        ForEach(Array(run.tasks.enumerated()),id:\.element.id) {i,step in
                            HStack {
                                Text("\(i+1). \(step.id)").lineLimit(1).textSelection(.enabled)
                                Spacer()
                                actions(run,step)
                                status(step.status)
                            }.font(.callout)
                        }
                    }
                }.padding(12).background(chosen ? Color.accentColor.opacity(0.09) : Color.secondary.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
            }
        }.disabled(locked || voice.pending != nil)
    }
    private func status(_ state:String) -> some View {
        Text(state).font(.system(.callout,design:.monospaced)).foregroundStyle(state=="done" ? Color.green :
            (["failed","approval","blocked"].contains(state) ? Color.orange : Color.primary))
    }
    private func actions(_ run:TernRun,_ step:TernRun.Step?) -> some View {
        HStack(spacing:6) {
            ForEach(TernOperation.allCases.filter {$0.stepAction == (step != nil) && $0.allowed(run,step:step)},id:\.rawValue) {op in
                Button(op.title) {
                    let number=step.flatMap {run.tasks.firstIndex(of:$0)}.map {String($0+1)} ?? ""
                    voice.perform(.change(op,run.id,number))
                }
            }
        }.controlSize(.small)
    }
    private var agents:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Сесії агентів · \(voice.snapshot.sessions.count)").font(.title3.bold())
            ForEach(voice.snapshot.sessions) {session in
                HStack {
                    Text(session.agent ?? "Термінал").fontWeight(.medium)
                    Text(session.id).lineLimit(1).foregroundStyle(.secondary)
                    Spacer()
                    status(session.status)
                }
            }
            HStack {
                ForEach(["Cursor","Codex","Claude Code","Fable Advisor"],id:\.self) {name in
                    Button {voice.draft="Запусти \(name), ";typing=true} label: {Label(name,systemImage:"plus")}
                }
            }.disabled(locked || voice.pending != nil)
        }
    }
    private var plan:some View {
        VStack(alignment:.leading,spacing:8) {
            Divider()
            HStack {
                Button("Вибрати YAML…") {
                    let panel=NSOpenPanel()
                    panel.allowedContentTypes=[.yaml]
                    panel.allowsMultipleSelection=false
                    if panel.runModal() == .OK,let url=panel.url {voice.pick(url)}
                }
                if let plan=voice.plan {
                    Button(plan.name) {voice.planVisible=true}
                    Text(plan.summary).lineLimit(1).foregroundStyle(.secondary)
                    Spacer()
                    Button("Запустити план") {voice.submit("Запусти план")}
                } else {Text("Перевірка плану через Tern перед запуском").foregroundStyle(.secondary)}
            }.disabled(locked || voice.pending != nil)
        }
    }
    private var helpText:some View {
        VStack(alignment:.leading,spacing:7) {
            Text("Приклади команд").font(.headline)
            Text("«Запусти подвійне рев’ю, перевір логіку знижок» · «Озвуч звіт»\n«Запусти Курсор, перевір тести кошика без змін коду»\n«Статус останнього запуску» · «Постав запуск два на паузу»\n«Продовж запуск» · «Скасуй запуск» · «Запусти план»\n«Схвали крок два» · «Відхили крок» · «Повтори крок три»\n«Стеж за запуском» · «Вимкни сповіщення»")
            Text("Номери відповідають списку. Зміни потребують підтвердження. Агенти й плани мають свої дозволи.").foregroundStyle(.secondary)
            Text("Запис однієї команди та текст голосової відповіді обробляє OpenRouter. Не диктуйте секретів.").foregroundStyle(.secondary)
        }.textSelection(.enabled)
    }
}
