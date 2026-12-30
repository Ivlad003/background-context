import SwiftUI

enum AudioControlHelp {
    static let stop = "Зупинити слухання й очистити репліки без підсумку."
    static let finish = "Зупинити слухання й захоплення вікна. Відкрити огляд зустрічі без автоматичного збереження."
    static let stopWindow = "Припинити захоплення й очистити тимчасові кадри вікна. Звук не зміниться."
}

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
        if ternAudioActive {return "Зупиніть голос у вікні Tern."}
        if starting { return microphoneOff ? "Перевірте дозвіл macOS на запис системного аудіо." : "Запуск мікрофона. Перевірте запит дозволу macOS." }
        if busy { return answerProgress ?? "Готую відповідь. Зачекайте або зупиніть запит." }
        if executing != nil { return "Виконується задача. Зупинити її можна в картці." }
        if networkAction { return "Триває перевірка підключення. Дочекайтеся завершення." }
        if loadingFiles { return "Додаю матеріали. Дочекайтеся завершення." }
        return nil
    }
    var listenEnabled:Bool { active || voiceWait == nil }
    var askEnabled:Bool { microphoneOff || (!switchingMic && voiceWait == nil) }

    var appLabel: String {
        if missingApplication { return "Виберіть програму" }
        if !prefs.includeSystem || single { return "Лише мікрофон" }
        guard let id = prefs.audio.outputApp else { return "Усі програми" }
        if interfaceOnly && id == "test.browser" { return "Тестовий браузер" }
        return NSWorkspace.shared.runningApplications.first(where:{ $0.bundleIdentifier == id })?.localizedName ?? id
    }
    func configureOutput(_ app: String?, include: Bool) {
        guard !active, app != "" else { return }
        // Disarm first. Never leave the all-app setting armed while switching sources.
        waitingForApplication = false
        if notice == applicationPrompt { notice = "" }
        var changed = prefs
        changed.includeSystem = include
        changed.audio.outputApp = include ? app : nil
        prefs = changed
    }
    func storeLine(_ segment: VoiceSegment, normalized text: String) {
        let raw=String(segment.text.withoutSecrets.prefix(700))
        let line = TimedLine(text:String(text.withoutSecrets.prefix(700)), source:segment.source,time:segment.time,rawSpeech:raw==text ? nil : raw)
        transcript.append(line)
        heardRevision += 1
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
    @ObservedObject var model:Assistant
    @PanelState private var show=false
    var settings=false
    var body:some View {
        Button { show = true } label: {
            if settings {
                Label("Джерела · \(model.listeningLabel)",systemImage:"slider.horizontal.3").lineLimit(1)
            } else {
                HStack(spacing:3) {
                    Text("Джерела").font(.system(size:11.5,weight:.medium))
                    Image(systemName:"chevron.down").font(.system(size:9,weight:.bold))
                }
                .foregroundStyle(model.microphoneOff || model.waitingForApplication ? Color.lagoon : .secondary)
                .frame(minHeight:26).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain).accessibilityLabel("Джерела аудіо")
        .accessibilityValue(model.listeningLabel)
        .help(model.active ? "Переглянути джерела звуку й стан мікрофона. Для зміни програми зупиніть слухання." :
            "Вибрати мікрофон, звук програм або обидва джерела. Зараз — " + model.listeningLabel + ".")
        .overlayCheck(model,settings ? "audio-settings-sources" : "audio-sources")
        .popover(isPresented:$show) { SourceOptions(model:model) { show=false } }
    }
}

struct SourceOptions: View {
    @ObservedObject var model:Assistant
    var close:()->Void
    @PanelState private var applications=[VoiceSourceChoice]()
    var body:some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Text("Джерела аудіо").font(.headline)
                Spacer()
                Button("Готово",action:close).controlSize(.small).overlayCheck(model,"source-done")
                    .help("Закрити вибір джерел. Зміни вже застосовано.")
            }
            if !model.active {
                VStack(spacing:3) {
                    ForEach(ListeningMode.allCases,id:\.self) { mode in
                        let selected = model.listeningMode == mode
                        Button { model.selectListeningMode(mode) } label: {
                            HStack {
                                Image(systemName:selected ? "checkmark.circle.fill" : "circle")
                                Text(mode.rawValue)
                                Spacer(minLength:0)
                            }.padding(.vertical,6).padding(.horizontal,9)
                             .foregroundStyle(selected ? Color.lagoon : Color.primary)
                             .background(selected ? Color.lagoon.opacity(0.11) : Color.clear,in:RoundedRectangle(cornerRadius:8))
                             .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(mode.rawValue)
                         .accessibilityValue(selected ? "Вибрано" : "")
                         .help(mode.helpText)
                         .overlayCheck(model,mode.rawValue)
                    }
                }
                if model.listeningMode != .microphone {
                    Picker("Джерело",selection:Binding(get:{
                        model.prefs.includeSystem ? (model.prefs.audio.outputApp ?? "*") : "-"
                    },set:{ id in
                        guard id != "-" else {return}
                        model.configureOutput(id == "*" ? nil : id,include:true)
                    })) {
                        if !model.prefs.includeSystem { Text("Виберіть програму…").tag("-") }
                        ForEach(applications) { app in Text(app.name).tag(app.id) }
                        if let id=model.prefs.audio.outputApp,!applications.contains(where:{$0.id==id}) {
                            Text("Недоступно · " + id).tag(id)
                        }
                        Divider()
                        Text("Усі програми").tag("*")
                    }
                    .accessibilityLabel("Програма для слухання")
                    .help("Виберіть запущену програму. Для браузера буде чутно всі вкладки, а для «Усі програми» також системні сповіщення.")
                    Text("Для Meet чи YouTube виберіть браузер. Чутно всі його вкладки. Увімкніть відтворення перед стартом.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Text("Потрібен дозвіл macOS на запис системного аудіо. «Усі програми» включає сповіщення.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Button("Оновити список"){ refresh() }.buttonStyle(.link)
                        .accessibilityLabel("Оновити список програм")
                        .help("Знайти щойно запущену програму. Якщо її немає, увімкніть у ній відтворення й оновіть список.")
                }
            } else {
                Text(model.listeningLabel).font(.callout.weight(.medium))
                Text("Щоб вибрати іншу програму, спершу зупиніть слухання.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            MeetingMicToggle(model:model)
            if !model.microphoneOff {
                HStack { DeviceRoutes(app:model) }
            } else {
                Text("Мікрофон вимкнено тільки в Background Context. «Запитати» відкриває текстовий чат.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if !model.routeError.isEmpty { Text(model.routeError).font(.caption).foregroundStyle(.orange) }
            if model.active {
                Button("Зупинити слухання"){model.stop();close()}.help(AudioControlHelp.stop)
            }
        }.padding(15).frame(width:333).tint(.lagoon)
         .background(model.interfaceOnly ? Color(nsColor:.windowBackgroundColor) : Color.clear)
         .overlayCheck(model,"audio-source-base")
         .onAppear { refresh() }
         .onChange(of:model.microphoneOff) { _,off in if !off { model.refreshRoutes() } }
    }
    func refresh() {
        if !model.microphoneOff { model.refreshRoutes() }
        if !model.active {
            applications = model.interfaceOnly ? [.init(id:"test.browser",name:"Тестовий браузер")] : model.voice.availableApplications
        }
    }
}

struct MicControls: View {
    @ObservedObject var model:Assistant
    @PanelState private var confirm=false
    private var listenHelp:String {
        if model.active { return AudioControlHelp.stop }
        if let reason=model.voiceWait { return reason }
        if model.missingApplication { return model.applicationPrompt }
        let start = model.prefs.includeSystem ? "Підтвердити джерело й почати слухання" : "Почати слухання"
        return start + " · " + model.listeningLabel + (model.isLocal ? ". Обробка на Mac." : ". Звук надходитиме до OpenRouter.")
    }
    var body:some View {
        HStack(spacing:6) {
            Button {
                if model.active { model.stop() }
                else if model.missingApplication {model.notice=model.applicationPrompt}
                else if model.prefs.includeSystem { confirm = true }
                else { model.start() }
            } label: {
                Label(model.active ? "Стоп" : "Слухати",systemImage:model.active ? "stop.circle.fill" : model.microphoneOff ? "speaker.wave.2" : "mic")
                    .foregroundStyle(model.active ? Color.red : Color.lagoon)
                    .frame(minHeight:26).contentShape(Rectangle())
            }.disabled(!model.listenEnabled)
             .accessibilityIdentifier("listen-or-stop").overlayCheck(model,"listen-or-stop")
             .accessibilityLabel(model.active ? "Зупинити слухання" : "Слухати")
             .panelTip(listenHelp)
            SourceChooser(model:model)
        }
        .alert(model.microphoneOff ? "Слухати лише звук програм?" : "Слухати мікрофон і звук програм?",isPresented:$confirm) {
            Button("Почати слухання") { model.start(approvedOutput:true) }
                .help("Дозволити слухання вибраних джерел для цього сеансу.")
            Button("Скасувати",role:.cancel) {}.help("Закрити запит без запуску слухання.")
        } message: {
            Text("Джерело — \(model.appLabel). " + (model.microphoneOff ? "Мікрофон вимкнено. " : "") +
                 (model.prefs.audio.outputApp == nil ? "Усі програми, включно зі сповіщеннями. " : "Для браузера це всі вкладки. ") +
                 "Потрібен дозвіл macOS на системне аудіо. Отримайте згоду учасників. " +
                 (model.isLocal ? "Обробка на Mac." : "Звук надходитиме до OpenRouter. До запитань у чаті додаються дотичні репліки для обраного агента."))
        }
    }
}

struct StreamStatus: View {
    @ObservedObject var model:Assistant
    @PanelState private var expanded=false
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                if model.prefs.includeSystem && !model.single {
                    MeetingMicToggle(model:model)
                    if model.switchingMic {
                        ProgressView().controlSize(.mini).accessibilityLabel("Перемикання мікрофона")
                            .help("Триває перемикання мікрофона. Звук програм продовжує надходити.")
                    }
                } else { indicator("Я",model.microphoneTalking) }
                if model.prefs.includeSystem && !model.direct && !model.single {
                    indicator(model.appLabel,model.applicationTalking)
                }
                Spacer(minLength:0)
                TimelineView(.periodic(from:.now,by:0.13)) { _ in
                    ProgressView(value:max(model.signal.power,model.applicationMeter.power))
                        .frame(width:38).tint(.lagoon).accessibilityLabel("Рівень звуку")
                        .help("Найвищий поточний рівень сигналу серед увімкнених джерел.")
                }
                if !model.lines.isEmpty {
                    Button("Останні фрази") { expanded.toggle() }.buttonStyle(.link).fixedSize()
                        .help("Переглянути до восьми останніх реплік із часом і джерелом звуку.")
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
            if model.direct {
                Text("Поставте запитання одним реченням").foregroundStyle(.secondary)
            } else if let last=model.lines.last {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text(last.stamp).monospacedDigit().foregroundStyle(.secondary)
                    (Text((last.source == .application ? "Програма" : "Я") + "  ").foregroundColor(.lagoon).bold() +
                        Text(last.text)).lineLimit(2)
                        .help("Повний текст репліки можна переглянути в «Останні фрази».")
                }
            }
        }.font(.caption).padding(.horizontal,16).padding(.vertical,6)
    }
    func indicator(_ label:String,_ live:Bool) -> some View {
        HStack(spacing:5) {
            Circle().fill(live ? Color.lagoon : Color.secondary.opacity(0.32)).frame(width:7,height:7)
            Text(label).lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(label)
        .accessibilityValue(live ? "Є звук" : "Тиша")
        .help(label + (live ? " · є звуковий сигнал." : " · зараз тихо. Слухання триває."))
    }
}
