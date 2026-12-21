import SwiftUI

enum PetStyle:String,Codable,CaseIterable {
    case mint="М’ята",sun="Персик",orb="Сфера",custom="Мій Pet"
}
enum PetSize:String,Codable,CaseIterable {
    case small="Малий",medium="Середній",large="Великий"
    var points:CGFloat { switch self {case .small:90;case .medium:134;case .large:184} }
}
enum PetMood:Equatable {
    case idle,sleeping,starting,listening,thinking,answer,speaking,paused,problem
    var phase:RoomPhase {
        switch self {
        case .idle,.sleeping:return .waiting
        case .starting:return .starting
        case .listening:return .listening
        case .thinking:return .thinking
        case .answer:return .done
        case .speaking:return .speaking
        case .paused:return .stopped
        case .problem:return .problem
        }
    }
    var sprite:(row:Int,count:Int) {
        switch self {
        case .idle,.sleeping:return (0,6)
        case .starting,.paused:return (6,6)
        case .listening:return (8,6)
        case .thinking:return (7,6)
        case .answer:return (4,5)
        case .speaking:return (3,4)
        case .problem:return (5,8)
        }
    }
}

extension Assistant {
    var petDiameter:CGFloat {(prefs.petSize ?? .medium).points}
    var petStyle:PetStyle {
        let choice=prefs.petStyle ?? .mint
        return choice == .custom && petAtlas==nil ? .mint : choice
    }
    var petMood:PetMood {
        if paused {return .paused}
        if starting {return .starting}
        if recognizing || busy || executing != nil || networkAction || petImporting || loadingFiles {return .thinking}
        if roomSpeaking {return .speaking}
        if loadingVoice {return .thinking}
        if petMessage != nil {return .answer}
        if listening {return .listening}
        if !notice.isEmpty {return .problem}
        if continuous {return .starting}
        return .idle
    }
    var petMessage:Exchange? {
        guard let id=petMessageID,let item=latestContext,item.id==id,!item.restored else {return nil}
        return item
    }
    var petCaption:String? {
        guard let item=petMessage else {return nil}
        if prefs.petPrivate==true || item.displayOnly || ResearchText.sensitive(item.text) || item.text != item.text.withoutSecrets {
            return item.hint ? "Нова підказка. Відкрити в чаті" : "Відповідь готова. Відкрити в чаті"
        }
        return String(item.text.prefix(260)).split(whereSeparator:\.isWhitespace).joined(separator:" ")
    }
    func presentPetMessage(_ item:Exchange) {
        guard layout == .pet else {return}
        if item.mine {dismissPetMessage();return}
        guard !item.restored,latestContext?.id==item.id else {return}
        petTimeout?.cancel()
        petMessageID=item.id
        let id=item.id
        petTimeout=Task { [weak self] in
            do {try await Task.sleep(for:.seconds(18))} catch {return}
            if self?.petMessageID==id {self?.dismissPetMessage()}
        }
    }
    func dismissPetMessage(){
        petTimeout?.cancel();petTimeout=nil
        if petMessageID != nil {petMessageID=nil}
    }
    var petButtonTitle:String {
        if continuous {
            if paused {return retryPhrase ? "Повторити" : "Unmute"}
            if starting {return "Запуск"}
            if recognizing {return "Розпізнаю"}
            if roomSpeaking {return "Відповідаю"}
            if loadingVoice {return "Готую голос"}
            if busy {return "Думаю"}
            if roomExport != nil {return "Озвучення"}
            return listening ? "Слухаю" : "Діалог"
        }
        if starting {return "Запуск"}
        if recognizing {return "Розпізнаю"}
        if active {return direct ? "Питання" : "Слухаю"}
        if roomSpeaking {return "Відповідаю"}
        if loadingVoice {return "Озвучую"}
        if petMood == .thinking {return "Думаю"}
        return "Діалог"
    }
    var petActionHelp:String {
        if petImporting || pickingFiles {return "Завершіть вибір файлу або імпорт персонажа."}
        if microphoneOff {return "Відкрити текстовий чат. Мікрофон залишиться вимкненим."}
        if continuous {
            if paused {return retryPhrase ? "Повторити перерване розпізнавання і продовжити" : "Увімкнути мікрофон і відновити діалог"}
            if roomExport != nil {return "Відкрити голосову панель для вибору озвучення"}
            return "Призупинити діалог, вимкнути мікрофон і озвучення"
        }
        if active || busy || locked || loadingVoice || loadingFiles {return "Показати поточну дію на повній панелі"}
        return isLocal ? "Почати голосовий діалог на Mac" : "Почати діалог · Мікрофон і голос через OpenRouter"
    }
    var petStopHelp:String {
        if continuous {return "Завершити голосовий діалог і зупинити озвучення."}
        if active {return AudioControlHelp.stop}
        if busy {return "Скасувати підготовку відповіді."}
        return "Зупинити озвучення відповіді."
    }
    func petAction(){
        guard layout == .pet,!petImporting,!pickingFiles else {return}
        if microphoneOff {askInChat();return}
        if continuous {
            if paused {resumeConversation()}
            else if roomExport != nil {chooseLayout(.full)}
            else {pauseConversation()}
        } else if active || busy || locked || loadingVoice || loadingFiles {
            chooseLayout(.full)
        } else {
            configuration=nil
            enterRoom()
            beginConversation()
        }
    }
    func petStop(){
        if continuous {endConversation()}
        else if active {stop()}
        else if busy {cancelReply()}
        else if loadingVoice {stopVoiceOutput()}
        if voiceRoom {exitRoom()}
    }
}

struct PetPanel:View {
    @ObservedObject var app:Assistant
    @Environment(\.accessibilityReduceMotion) private var reduce
    @PanelState private var over=false
    private let mint=Color(red:0.44,green:0.99,blue:0.85)
    private let ink=Color(red:0.035,green:0.097,blue:0.143)
    var body:some View {
        VStack(spacing:0) {
            if app.petMessageID != nil {
                if let item=app.petMessage,let caption=app.petCaption {
                    bubble(item,caption).id(item.id).revealPanel().frame(height:113)
                } else {Color.clear.frame(height:113)}
            }
            ZStack(alignment:.topTrailing) {
                PetFigure(app:app,hovered:over && !reduce){value in
                    over=value
                    if app.interfaceOnly {app.checkPetOver=value}
                }
                    .background(Circle().inset(by:5).fill(mint.opacity(over ? 0.14 : 0)).shadow(color:mint.opacity(over ? 0.45 : 0),radius:6).allowsHitTesting(false))
                    .scaleEffect(HoverMotion.scale(over,reduce:reduce,amount:0.035),anchor:.bottom)
                    .animation(reduce ? nil : .spring(duration:0.29,bounce:0.22),value:over)
                    .frame(width:app.petDiameter,height:app.petDiameter)
                    .contentShape(Rectangle())
                    .onDisappear{over=false}
                    .help("Перетягніть персонажа. Клік відкриє чат"+(app.continuous ? " й зупинить діалог." : "."))
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel("Відкрити чат · " + app.petStyle.rawValue)
                    .accessibilityValue(app.paused ? "Діалог на паузі" : app.petMood.phase.rawValue)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction {app.openChat?()}
                if app.windowSession != nil || !app.notice.isEmpty || app.pendingPhrase != nil {
                    Button {app.chooseLayout(.full)} label:{
                        Image(systemName:app.pendingPhrase != nil ? "waveform.badge.plus" : !app.notice.isEmpty ? "exclamationmark" : "macwindow")
                            .font(.system(size:12,weight:.bold)).foregroundStyle(ink).frame(width:24,height:24)
                            .background(.orange,in:Circle())
                    }.buttonStyle(PanelPress())
                        .accessibilityLabel(app.pendingPhrase != nil ? "Дії зі збереженою фразою" : !app.notice.isEmpty ? "Показати повідомлення" : "Керувати захопленням вікна")
                        .help(app.pendingPhrase != nil ? "Розгорнути панель і вибрати, що робити з фразою в пам’яті." :
                            !app.notice.isEmpty ? "Прочитати повідомлення на повній панелі." : "Розгорнути панель і переглянути стан захоплення вікна.")
                }
            }
            controls.padding(.top,3)
        }.frame(width:app.panelSize.width,height:app.panelSize.height,alignment:.top)
        .foregroundStyle(Color.white).onAppear{app.refreshRoutes()}
    }
    private var controls:some View {
        let stop=app.continuous || app.active || app.busy || app.loadingVoice
        let symbol=app.continuous ? (app.paused ? "play.fill" : app.roomExport != nil ? "speaker.wave.2" : "pause.fill") :
            (app.active ? "waveform" : app.petMood == .thinking ? "ellipsis" : "mic.fill")
        return HStack(spacing:4) {
            Button {app.openChat?()} label:{
                Image(systemName:"bubble.left.and.bubble.right.fill").frame(width:26,height:30)
            }.buttonStyle(PanelPress()).accessibilityLabel("Відкрити чат").help(app.continuous ? "Відкрити чат і завершити діалог" : "Відкрити чат")
            Button {app.petAction()} label:{
                HStack(spacing:4) {
                    Image(systemName:symbol).font(.system(size:11,weight:.bold))
                    Text(app.petButtonTitle).lineLimit(1).minimumScaleFactor(0.8)
                }.font(.system(size:12,weight:.semibold,design:.rounded)).padding(.horizontal,7)
                    .foregroundStyle(ink).frame(width:stop ? 94 : 88,height:30)
                    .background(app.paused ? Color.white : mint,in:Capsule())
            }.buttonStyle(PanelPress()).accessibilityLabel(app.petActionHelp).help(app.petActionHelp)
                .disabled(app.petImporting || app.pickingFiles).overlayCheck(app,"pet-voice")
            if stop {
                Button {app.petStop()} label: {
                    Image(systemName:"stop.fill").font(.system(size:11)).foregroundStyle(Color(red:1,green:0.59,blue:0.52))
                        .frame(width:24,height:30)
                }.buttonStyle(PanelPress()).accessibilityLabel("Стоп").help(app.petStopHelp).overlayCheck(app,"pet-stop")
            }
            Menu { options } label:{
                Image(systemName:"ellipsis").frame(width:24,height:30).contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .environment(\.colorScheme,.dark).onHover{if $0 {app.refreshRoutes()}}.accessibilityLabel("Параметри Pet Mode").help("Мікрофон, динаміки, персонаж і вигляд")
        }.font(.system(size:13,weight:.semibold)).padding(.horizontal,8).padding(.vertical,6)
            .background(ink,in:Capsule()).overlay(Capsule().stroke(.white.opacity(0.20),lineWidth:1))
            .shadow(color:.black.opacity(0.27),radius:4,y:3)
            .animation(reduce ? nil : .easeOut(duration:0.17),value:stop)
    }
    @ViewBuilder private var options:some View {
        DeviceRoutes(app:app,compact:true)
        Section("Персонаж") {
            ForEach(PetStyle.allCases,id:\.self){style in
                if style != .custom || app.petAtlas != nil {
                    Button {app.prefs.petStyle=style} label:{
                        Label(style == .custom ? app.petAtlas?.name ?? style.rawValue : style.rawValue,
                              systemImage:app.petStyle==style ? "checkmark" : style == .orb ? "circle.dotted" : "pawprint")
                    }
                    .accessibilityValue(app.petStyle == style ? "Вибрано" : "")
                    .help(app.petStyle == style ? "Поточний персонаж." : "Показувати цього персонажа поверх вікон.")
                }
            }
            Button("Імпортувати Codex Pet…"){app.importPet()}
                .disabled(app.active || app.busy || app.continuous || app.loadingVoice || app.petImporting || app.locked)
                .help("Вибрати pet.json, PNG або WebP. Імпорт замінить попередню локальну копію персонажа.")
            Menu("Розмір"){
                ForEach(PetSize.allCases,id:\.self){size in
                    Button{app.prefs.petSize=size}label:{Label(size.rawValue,systemImage:(app.prefs.petSize ?? .medium)==size ? "checkmark" : "circle")}
                        .accessibilityLabel(size.rawValue)
                        .accessibilityValue((app.prefs.petSize ?? .medium) == size ? "Вибрано" : "")
                        .help("Змінити розмір персонажа до \(Int(size.points)) пунктів.")
                }
            }
            .help("Вибрати розмір персонажа на екрані.")
            Toggle("Приховувати текст",isOn:Binding(get:{app.prefs.petPrivate==true},set:{app.prefs.petPrivate=$0}))
                .help("Показувати біля персонажа лише сповіщення. Текст відповіді або підказки можна прочитати в чаті.")
        }
        Section("Голос і чат") {
            Button("Голосова панель"){app.chooseLayout(.full);app.configuration=nil;if !app.voiceRoom {app.enterRoom()}}
                .disabled(!app.voiceRoom && (app.active || app.busy || app.loadingVoice || app.locked))
                .help(app.microphoneOff ? "Для голосового діалогу ввімкніть мікрофон у меню «Джерела»." :
                    "Розгорнути голосову панель із керуванням діалогом.")
            if app.paused && app.pendingPhrase != nil {
                Button("Відкинути фразу й слухати далі"){app.resumeConversation(usePhrase:false)}
                    .help("Прибрати перервану фразу з пам’яті й увімкнути мікрофон для наступного запитання.")
            }
            Button("Відкрити чат"){app.openChat?()}
                .help(app.continuous ? "Завершити діалог і перейти до чату." : "Розгорнути чат і перейти до поля запиту.")
            if app.windowSession != nil {
                Button("Зупинити захоплення вікна"){app.stopWindow()}.help(AudioControlHelp.stopWindow)
            }
        }
        Section("Вигляд") {
            ForEach(PanelLayout.allCases.filter{$0 != .pet},id:\.self){layout in
                Button {app.chooseLayout(layout)} label:{Label(layout.rawValue,systemImage:layout.symbol)}
                    .help(layout.helpText)
            }
        }
    }
    private func bubble(_ item:Exchange,_ text:String)->some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Label(item.hint ? "Підказка" : "У чаті",systemImage:item.hint ? "sparkles" : "bubble.left.fill")
                    .foregroundStyle(mint).font(.system(size:12,weight:.bold,design:.rounded))
                if !item.hits.isEmpty {Text("· \(item.hits.count) джер.").font(.caption).foregroundStyle(.white.opacity(0.72))}
                Spacer()
                Button {app.dismissPetMessage()} label:{Image(systemName:"xmark").frame(width:22,height:20)}
                    .buttonStyle(PanelPress()).help("Закрити сповіщення біля персонажа. Повідомлення залишиться в чаті.")
                    .accessibilityLabel(item.hint ? "Приховати підказку" : "Приховати відповідь").overlayCheck(app,"pet-dismiss")
            }
            Button {app.discuss(item.id)} label:{
                Text(verbatim:text).font(.system(size:14,weight:.medium)).lineLimit(3)
                    .multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(PanelPress()).help("Відкрити це повідомлення в чаті, щоб поставити уточнення.")
                .accessibilityHint("Відкрити в чаті").overlayCheck(app,"pet-discuss")
        }.padding(.horizontal,14).padding(.vertical,9).frame(width:272,height:98,alignment:.top)
            .background(ink,in:RoundedRectangle(cornerRadius:20,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:20).stroke(.white.opacity(0.2)))
            .overlay(alignment:.bottom){RoundedRectangle(cornerRadius:3).fill(ink).frame(width:16,height:16).rotationEffect(.degrees(45)).offset(y:6)}
            .shadow(color:.black.opacity(0.22),radius:4,y:3)
    }
}
