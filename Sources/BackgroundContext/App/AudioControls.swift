import SwiftUI

struct TimedLine: Identifiable {
    let id = UUID()
    let text: String
    let source: VoiceSource
    let time: Date
    var rawSpeech:String? = nil
    var label: String { source == .microphone ? "Я · мікрофон" : "Співрозмовники · програма" }
    var stamp: String { time.formatted(date:.omitted,time:.standard) }
    var context: String { "[\(stamp)] \(label): \(text)" }
}

extension Assistant {
    var voiceWait: String? {
        if starting { return "Запуск мікрофона. Перевірте запит дозволу macOS." }
        if busy { return "Готую відповідь. Зачекайте або зупиніть запит." }
        if executing != nil { return "Виконується задача. Зупинити її можна в картці." }
        if networkAction { return "Триває перевірка підключення. Дочекайтеся завершення." }
        if loadingFiles { return "Додаю матеріали. Дочекайтеся завершення." }
        return nil
    }
    var listenEnabled:Bool { active || voiceWait == nil }
    var askEnabled:Bool { voiceWait == nil }

    var appLabel: String {
        if !prefs.includeSystem || single { return "Лише мікрофон" }
        guard let id = prefs.audio.outputApp else { return "Усі програми" }
        return NSWorkspace.shared.runningApplications.first(where:{ $0.bundleIdentifier == id })?.localizedName ?? id
    }
    func configureOutput(_ app: String?, include: Bool) {
        guard !active, app != "" else { return }
        // Disarm first. Never leave the all-app setting armed while switching sources.
        var changed = prefs
        changed.includeSystem = include
        changed.audio.outputApp = include ? app : nil
        prefs = changed
    }
    func storeLine(_ segment: VoiceSegment, normalized text: String) {
        let raw=String(segment.text.withoutSecrets.prefix(700))
        let line = TimedLine(text:String(text.withoutSecrets.prefix(700)), source:segment.source,time:segment.time,rawSpeech:raw==text ? nil : raw)
        transcript.append(line)
        if transcript.count > 1, transcript[transcript.count - 2].time > line.time {
            transcript.sort { $0.time < $1.time }
        }
        if transcript.count > MeetingSearch.transcriptLimit { transcript.removeFirst(); transcriptOverflow = true }
        updateMenu?()
        lines = Array(transcript.suffix(8))
        voiceContext = String(lines.map(\.context).joined(separator:"\n").suffix(1600))
        snippet = String(line.context.suffix(165))
    }
}

struct SourceChooser: View {
    @ObservedObject var model: Assistant
    @PanelState private var show = false
    @PanelState private var applications = [VoiceSourceChoice]()
    var settings = false
    var body: some View {
        Button {
            model.refreshRoutes()
            if !model.active { refresh() }
            show = true
        } label: {
            if settings {
                Label("Джерела · \(model.appLabel)",systemImage:"slider.horizontal.3").lineLimit(1)
            } else {
                Image(systemName:"chevron.down").font(.system(size:10,weight:.bold)).frame(width:21,height:23)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain).accessibilityLabel("Джерела аудіо").help("Мікрофон та звук програм")
        .popover(isPresented:$show) {
            VStack(alignment:.leading,spacing:12) {
                Text("Джерела аудіо").font(.headline)
                HStack{DeviceRoutes(app:model)}
                if !model.routeError.isEmpty {Text(model.routeError).font(.caption).foregroundStyle(.orange)}
                if model.active {
                    Text(model.appLabel).font(.callout)
                    Text("Для зміни захоплення звуку програм спочатку зупиніть слухання.")
                        .fixedSize(horizontal:false,vertical:true)
                    Button("Зупинити слухання") { model.stop(); refresh() }
                } else {
                    Picker("Додатково",selection:Binding(get:{
                        model.prefs.includeSystem ? (model.prefs.audio.outputApp ?? "*") : "-"
                    },set:{ id in model.configureOutput(id == "-" || id == "*" ? nil : id,include:id != "-") })) {
                        Text("Вимкнено").tag("-")
                        Text("Усі програми").tag("*")
                        Divider()
                        ForEach(applications) { app in Text(app.name).tag(app.id) }
                        if let id = model.prefs.audio.outputApp, !applications.contains(where:{ $0.id == id }) {
                            Text("Недоступно · " + id).tag(id)
                        }
                    }
                    if model.prefs.includeSystem {
                        Text(model.prefs.audio.outputApp == nil
                             ? "Ви почуєте й розпізнаєте всі програми, включно зі сповіщеннями."
                             : "Для Meet оберіть браузер. Враховується звук усіх його вкладок. Перед стартом програма має відтворювати звук.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    HStack {
                        Button("Оновити список") { refresh() }
                        Spacer()
                        Button("Готово") { show = false }
                    }
                }
            }.padding(15).frame(width:324)
        }
    }
    func refresh() {
        applications = model.voice.availableApplications
    }
}

struct MicControls: View {
    @ObservedObject var model: Assistant
    @PanelState private var confirm = false
    var body: some View {
        HStack(spacing:1) {
            Button {
                if model.active { model.stop() }
                else if model.prefs.includeSystem { confirm = true }
                else { model.start() }
            } label: {
                Label(model.active ? "Стоп" : "Слухати",systemImage:model.active ? "stop.circle.fill" : "mic")
                    .foregroundStyle(model.active ? Color.red : Color.lagoon)
                    .frame(minHeight:26).contentShape(Rectangle())
            }.disabled(!model.listenEnabled)
             .accessibilityIdentifier("listen-or-stop")
             .help(model.active ? "Зупинити слухання" : model.voiceWait ?? "Слухати без проєкту або з джерелами")
            SourceChooser(model:model)
        }
        .alert("Слухати мікрофон і звук програм?",isPresented:$confirm) {
            Button("Почати слухання") { model.start(approvedOutput:true) }
            Button("Скасувати",role:.cancel) {}
        } message: {
            Text("Джерело — \(model.appLabel). Для браузера це всі вкладки. Отримайте згоду учасників. " +
                 (model.isLocal ? "Обробка на Mac." : "Звук надходитиме до OpenRouter. До запитань у чаті додаються дотичні репліки для обраного агента."))
        }
    }
}

struct StreamStatus: View {
    @ObservedObject var model: Assistant
    @PanelState private var expanded = false
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:10) {
                indicator("Я", model.microphoneTalking)
                if model.prefs.includeSystem && !model.direct {
                    indicator(model.appLabel,model.applicationTalking)
                }
                Spacer()
                if !model.lines.isEmpty {
                    Button("Останні фрази") { expanded.toggle() }.buttonStyle(.link)
                        .popover(isPresented:$expanded) {
                            ScrollView {
                                VStack(alignment:.leading,spacing:10) {
                                    ForEach(model.lines) { line in
                                        Text(line.label + " · " + line.stamp).font(.caption).foregroundStyle(Color.lagoon)
                                        Text(line.text).fixedSize(horizontal:false,vertical:true)
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading).padding()
                            }.frame(width:315,height:255)
                        }
                }
            }
            if model.direct || !model.lines.isEmpty {
                Text(model.direct ? "Поставте запитання одним реченням" : model.lines.last?.context ?? "")
                    .lineLimit(2).foregroundStyle(.secondary)
            }
        }.font(.caption).padding(.horizontal,16).padding(.vertical,6)
    }
    func indicator(_ label:String,_ live:Bool) -> some View {
        HStack(spacing:5) {
            Circle().fill(live ? Color.lagoon : Color.secondary.opacity(0.32)).frame(width:7,height:7)
            Text(label).lineLimit(1)
        }
    }
}
