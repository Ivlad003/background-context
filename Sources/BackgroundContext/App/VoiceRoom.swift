import SwiftUI

@MainActor final class RoomSignal {
    var power = 0.0
    var previewTime:Double?
}

enum RoomPhase:String {
    case waiting = "Готовий слухати", starting = "Вмикаю мікрофон…", listening = "Слухаю"
    case thinking = "Шукаю відповідь", preparing = "Готую голос", speaking = "Відповідаю"
    case stopped = "Зупинено", problem = "Потрібна увага", done = "Відповідь у чаті"
    var helpText:String {
        switch self {
        case .waiting: return "Виберіть «Почати діалог» або «Разове питання», щоб увімкнути мікрофон."
        case .starting: return "Дочекайтеся сигналу «Слухаю». Якщо macOS просить доступ, перевірте дозвіл на мікрофон."
        case .listening: return "Говоріть у мікрофон. Пауза наприкінці фрази завершує запитання."
        case .thinking: return "Триває пошук відповіді. Ви можете повернутися до чату."
        case .preparing: return "OpenRouter готує озвучення відповіді."
        case .speaking: return "Відповідь звучить через вибрані динаміки або навушники."
        case .stopped: return "Щоб поставити нове запитання, знову почніть діалог або виберіть разове питання."
        case .problem: return "Перевірте повідомлення в чаті, перш ніж повторити запит."
        case .done: return "Відкрийте чат, щоб прочитати відповідь і переглянути доступні джерела."
        }
    }
    var moving:Bool {
        switch self {
        case .starting,.listening,.thinking,.preparing,.speaking:return true
        default:return false
        }
    }
}

extension Assistant {
    var roomPhase:RoomPhase {
        if paused {return .stopped}
        if starting {return .starting}
        if recognizing {return .thinking}
        if listening {return .listening}
        if roomSpeaking {return .speaking}
        if loadingVoice {return .preparing}
        if busy {return .thinking}
        if roomStopped {return .stopped}
        if !notice.isEmpty {return .problem}
        return roomLine == nil ? .waiting : .done
    }
    func enterRoom() {
        guard !microphoneOff else { notice=microphonePrompt; return }
        guard !active,!busy,!loadingVoice,!locked else {return}
        roomStopped=false;roomLine=nil;roomExport=nil;voiceRoom=true
    }
    func toggleTurn() {
        guard voiceRoom else {return}
        if continuous {endConversation();return}
        if roomPhase.moving {
            if active {stop()}
            if busy {cancelReply()}
            stopVoiceOutput()
            roomStopped=true
        } else {
            roomLine=nil; roomExport=nil; roomStopped=false
            start(directly:true)
        }
    }
    func exitRoom() {
        guard voiceRoom else {return}
        if continuous {endConversation()}
        if active {stop()}
        stopVoiceOutput()
        voiceRoom=false;roomExport=nil; roomStopped=false; roomLine=nil
        // Let an in-flight search finish in chat. It no longer has permission to speak.
    }
    var dialogueSettings:AudioSettings {
        var s=prefs.audio
        s.ttsModel=prefs.dialogueModel ?? DialogueSpeech.model
        s.ttsVoice=prefs.dialogueVoice ?? DialogueSpeech.voice
        return s
    }
    func offerRoomSpeech(_ item:Exchange,text:String,allowLocal:Bool,sentSources:[SourceHit]?=nil) {
        guard voiceRoom,canReuse(item),!interfaceOnly else {return}
        // The spoken string is the remote answer only. Exclude local badges, file hits and withheld placeholders.
        let evidence = isLocal ? item.hits : (sentSources ?? item.hits)
        guard DialogueSpeech.safe(text),evidence.allSatisfy({hit in
            if hit.memoryID != nil {return false}
            if hit.live == .window {return shareWindowText}
            if let id=hit.contextID {return sharedItems.contains(id)}
            if hit.location.hasPrefix("/") {return project?.shareSnippets==true}
            return !hit.displayOnly
        }) else {notice="У відповіді є приватний контекст. Доступний лише текст.";return}
        if isLocal {
            if allowLocal {roomExport=item.id}
            else {notice="Локальні матеріали не передано на озвучення. Відповідь у чаті."}
            return
        }
        playDialogue(text)
    }
    func readRoomOnce(_ id:UUID) {
        guard voiceRoom,isLocal,roomExport==id,roomLine==id,!busy,project==nil,allContext.isEmpty,
              let item=messages.first(where:{$0.id==id}),!item.mine,item.hits.isEmpty,
              canReuse(item),DialogueSpeech.safe(item.text) else {return}
        roomExport=nil
        playDialogue(item.text)
    }
    func playDialogue(_ text:String) {
        guard !interfaceOnly,!paused,canSpeak,!locked,!active,DialogueSpeech.safe(text) else {return}
        let settings=dialogueSettings,token=UUID()
        guard (try? catalog.require(.tts,settings)) != nil else {
            notice="Голос OpenRouter недоступний. Перевірте вибрану модель і голос розмови."
            return
        }
        speechID=token;loadingVoice=true;notice=""
        speaking=Task { [weak self] in
            guard let self,!Task.isCancelled,self.speechID==token else {return}
            defer {if self.speechID==token {
                self.roomSpeaking=false; self.loadingVoice=false; self.signal.power=0; self.voice.releaseRoomKey();self.continueAfterReply()
            }}
            do {
                try await self.voice.dialogue(text,settings:settings) { [weak self] playing,level in
                    guard let self,self.speechID==token else {return}
                    if self.roomSpeaking != playing {self.roomSpeaking=playing}
                    self.signal.power=level
                }
            } catch {
                if !Task.isCancelled && self.speechID==token {
                    self.notice="Озвучення OpenRouter недоступне. "+error.localizedDescription
                }
            }
        }
    }
}

enum DialogueSpeech {
    static let model="elevenlabs/eleven-multilingual-v2",voice="sarah"
    static let sample="Привіт! Твій потяг вирушає о п’ятій. Маєш час спокійно випити кави."
    static func safe(_ text:String)->Bool {
        !text.trimmed.isEmpty && !text.contains("[приховано]") && !ResearchText.sensitive(text)
        && text==text.withoutSecrets && !text.contains("/Users/") && !text.contains("/private/")
    }
    static func parts(_ text:String)->[String] {
        var value=text
            .replacingOccurrences(of:#"(?s)\x60{3}.*?(?:\x60{3}|\z)"#,with:" ",options:.regularExpression)
            .replacingOccurrences(of:#"!?\[([^\]]+)\]\([^)]+\)"#,with:"$1",options:.regularExpression)
            .replacingOccurrences(of:#"https?://\S+|\[[^\]\n]*\]|<[^>]*>|(?m)^\s*(?:#{1,6}|[-*+>•]|\d+[.)])\s+|[*_\x60~]"#,with:" ",options:.regularExpression)
            .replacingOccurrences(of:#"\s+([.,?!…])"#,with:"$1",options:.regularExpression)
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression).trimmed
        if value.count>1800 {
            let bounded=value.prefix(1798)
            if let end=bounded.lastIndex(where:{".!?…".contains($0)}) {value=String(bounded[...end])}
            else if let space=bounded.lastIndex(of:" ") {value=String(bounded[..<space])+"…"}
            else {return []}
        }
        guard !value.isEmpty else {return []}
        guard value.count>330,let cut=value.range(of:#"(?<=[.!?…])\s+"#,options:.regularExpression,
              range:value.index(value.startIndex,offsetBy:115)..<value.endIndex),
              value[cut.upperBound...].count>=90 else {return [value]}
        return [String(value[..<cut.lowerBound]),String(value[cut.upperBound...])]
    }
}

struct DialogueSettings:View {
    @ObservedObject var app:Assistant
    var body:some View {
        let selected=app.dialogueSettings
        let available=app.catalog.rows(.tts)
        VStack(alignment:.leading,spacing:10) {
            Text("Голос розмови · OpenRouter").font(.headline)
            HStack{DeviceRoutes(app:app)}.onAppear{app.refreshRoutes()}
            Picker("Модель",selection:Binding(get:{selected.ttsModel},set:{name in
                guard let row=available.first(where:{$0.id==name}),let first=row.voices.first else {return}
                var choice=app.prefs
                choice.dialogueModel=name
                choice.dialogueVoice=row.voices.contains(DialogueSpeech.voice) ? DialogueSpeech.voice : first
                app.prefs=choice
            })) {
                ForEach(available){Text($0.name).tag($0.id)}
            }.disabled(app.loadingVoice || app.busy || app.active)
            .accessibilityLabel("Модель озвучення діалогу")
            .help("Вибрати модель OpenRouter для озвучення. Зміна моделі також вибере сумісний голос.")
            Picker("Голос",selection:Binding(get:{selected.ttsVoice},set:{app.prefs.dialogueVoice=$0})) {
                ForEach(app.catalog.find(.tts,selected.ttsModel)?.voices ?? [],id:\.self){Text($0).tag($0)}
            }.disabled(app.loadingVoice || app.busy || app.active)
            .accessibilityLabel("Голос для діалогу")
            .help("Вибрати один із голосів, які підтримує обрана модель озвучення.")
            Text("Зразок надішле лише коротку вигадану фразу. Може списуватися плата за тарифом моделі.").font(.caption).fixedSize(horizontal:false,vertical:true)
            Button(app.loadingVoice ? "Зупинити" : "Прослухати зразок через OpenRouter") {
                if app.loadingVoice {app.stopVoiceOutput()} else {app.playDialogue(DialogueSpeech.sample)}
            }.disabled(app.active || app.busy || app.locked)
             .accessibilityLabel(app.loadingVoice ? "Зупинити озвучення" : "Прослухати зразок голосу")
             .help(app.loadingVoice ? "Зупинити підготовку або відтворення зразка." :
                 "Надіслати коротку тестову фразу в OpenRouter. За озвучення можлива плата.")
            if app.isLocal {Text("Запитання й аналіз залишаються на Mac. Кожна придатна відповідь потребує окремої згоди на озвучення.").font(.caption).fixedSize(horizontal:false,vertical:true)}
        }
    }
}

struct VoiceRoom:View {
    @ObservedObject var app:Assistant
    @PanelState private var options=false
    var body:some View {
        let phase=app.roomPhase
        let line=app.messages.first(where:{$0.id==app.roomLine})
        VStack(spacing:0) {
            HStack {
                Button { app.exitRoom() } label: {Label("До чату",systemImage:"chevron.left")}
                    .buttonStyle(.plain).foregroundStyle(Color(red:0.52,green:0.95,blue:0.87))
                    .accessibilityLabel("Повернутися до чату")
                    .help("Вийти з голосової панелі, зупинити слухання й озвучення та відкрити чат.")
                Spacer()
                Button {options=true} label: {
                    Label(app.dialogueSettings.ttsVoice.capitalized+" · OpenRouter",systemImage:"waveform")
                }.buttonStyle(.plain).disabled(app.active || app.busy || app.continuous)
                 .accessibilityLabel("Налаштування голосу розмови")
                 .accessibilityValue(app.dialogueSettings.ttsVoice)
                 .help(app.active || app.busy || app.continuous ? "Щоб змінити голос, завершіть діалог або дочекайтеся відповіді." :
                     "Вибрати модель і голос OpenRouter або прослухати зразок.")
                 .popover(isPresented:$options){DialogueSettings(app:app).padding(16).frame(width:340).foregroundStyle(Color.primary)}
                    .font(.callout).foregroundStyle(.white.opacity(0.74))
            }
            RoomMic(app:app)
            if !app.routeError.isEmpty {Text(app.routeError).font(.caption).foregroundStyle(.orange)}
            Spacer(minLength:0)
            ParticleOrb(phase:phase,signal:app.signal,hidden:app.layout == .pet)
                .frame(maxWidth:.infinity,maxHeight:247).accessibilityHidden(true)
            Text(app.paused ? "Мікрофон на паузі" : app.recognizing ? "Розпізнаю запитання…" : phase == .starting ? app.openingStage : phase.rawValue).font(.system(size:20,weight:.semibold,design:.rounded))
                .id(app.paused ? "paused" : phase.rawValue+String(app.recognizing)).revealPanel()
                .accessibilityAddTraits(.isHeader)
                .help(app.paused ? "Мікрофон і озвучення на паузі. Відновіть діалог або завершіть його." :
                    app.checkingInput ? "Перевірка рівня сигналу на Mac без розпізнавання." :
                    app.recognizing ? "Перетворюю ваше голосове запитання на текст." : phase.helpText)
            Group {
                if app.paused {
                    Text("Захоплення та озвучення вимкнено.").frame(height:30)
                } else if let line,phase != .listening {
                    ScrollView { Text(line.text).textSelection(.enabled).frame(maxWidth:.infinity) }.frame(height:58)
                } else {
                    Text(app.checkingInput ? "Лише індикатор рівня. Без розпізнавання." : phase == .listening ? "Поставте запитання й зробіть паузу." : (app.isLocal ? "Обробка на Mac. Озвучення онлайн лише за окремою згодою." : "Діалог слухає знову після відповіді.\nГолос і відповіді через OpenRouter."))
                        .frame(height:50)
                }
            }.multilineTextAlignment(.center).font(.system(size:14)).lineSpacing(3)
                .foregroundStyle(.white.opacity(0.84)).padding(.top,6)
            Spacer(minLength:8)
            if let id=app.roomExport,!phase.moving,!app.paused {
                Button("Надіслати цей текст в OpenRouter й озвучити") {app.readRoomOnce(id)}
                    .buttonStyle(.plain).font(.callout).padding(.bottom,6)
                    .help("Дозволити OpenRouter озвучити лише цю відповідь. За озвучення можлива плата.")
                if app.continuous {
                    Button("Пропустити й слухати далі"){app.roomExport=nil;app.continueAfterReply()}.buttonStyle(.plain).font(.caption)
                        .help("Продовжити слухання без надсилання цієї відповіді на озвучення.")
                }
            }
            ConversationButtons(app:app)
            Text(app.isLocal ? "Whisper  ·  Ollama  ·  Локальна обробка" : "Розпізнавання й аналіз через OpenRouter")
                .font(.system(size:11)).foregroundStyle(.white.opacity(0.64)).padding(.top,12)
                .help(app.isLocal ? "Whisper розпізнає мову, Ollama готує відповідь на Mac. Онлайн-озвучення потребує окремої згоди." :
                    "OpenRouter отримує звук для розпізнавання й текст для підготовки відповіді.")
        }.padding(18).frame(maxWidth:.infinity,maxHeight:.infinity).foregroundStyle(.white)
         .background(LinearGradient(colors:[Color(red:0.028,green:0.091,blue:0.133),Color(red:0.017,green:0.048,blue:0.087)],startPoint:.top,endPoint:.bottom))
         .clipShape(RoundedRectangle(cornerRadius:16)).padding([.bottom,.horizontal],9)
    }
}
