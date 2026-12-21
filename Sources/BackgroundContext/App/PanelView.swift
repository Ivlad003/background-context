import SwiftUI
import AppKit

extension Color {
    static let lagoon = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua,.darkAqua]) == .darkAqua ?
            NSColor(srgbRed: 0.25, green: 0.86, blue: 0.77, alpha: 1) :
            NSColor(srgbRed: 0.02, green: 0.40, blue: 0.36, alpha: 1)
    })
    static let paper = Color(nsColor: .windowBackgroundColor)
    static let tintPanel = Color.primary.opacity(0.045)
}
struct DragArea: NSViewRepresentable {
    class Surface: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> NSView { let view=Surface();view.toolTip="Перетягніть заголовок, щоб перемістити панель.";return view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
struct Glyph: View {
    let symbol: String
    let label: String
    var primary = false
    let tip:String
    let action: () -> Void
    init(_ symbol: String, _ label: String, primary: Bool = false, tip:String?=nil, action: @escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.primary = primary; self.tip = tip ?? label; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 27, height: 27)
                .foregroundStyle(primary ? Color.white : .primary)
                .background(primary ? Color(red: 0.025, green: 0.42, blue: 0.38) : Color.tintPanel, in: Circle())
                .contentShape(Circle())
        }.buttonStyle(PanelPress()).panelTip(tip).accessibilityLabel(label)
    }
}
struct Brand: View {
    var body: some View {
        HStack(spacing: 2.5) {
            ForEach([6,13,20,10,15,7], id: \.self) { h in
                Capsule().fill(.white).frame(width: 2.4, height: CGFloat(h))
            }
        }.frame(width: 35,height: 35)
            .background(LinearGradient(colors: [Color(red: 0.05,green: 0.63,blue: 0.54), Color(red: 0.015,green: 0.28,blue: 0.32)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 11))
    }
}
struct PanelView: View {
    static let fullSize = NSSize(width: 420, height: 564)
    static let smallSize = NSSize(width: 322, height: 56)
    @ObservedObject var model: Assistant
    @PanelState private var releaseFolder = false
    private var size: NSSize { model.collapsed ? Self.smallSize : Self.fullSize }
    var stateText: String {
        if model.windowSession != nil { return "Вікно · \(model.prefs.captureInterval) с" + (model.active ? " · " + audioText : "") }
        return audioText
    }
    var audioText: String {
        if model.starting { return model.openingStage }
        if model.recognizing {return "Мікрофон вимкнено · розпізнаю"}
        if model.direct { return model.continuous ? "Діалог · мікрофон увімкнено" : "Говоріть · одне запитання" }
        if model.listening { return model.prefs.includeSystem ? model.listeningLabel : "Слухаю · мікрофон" }
        if model.microphoneOff { return "Мікрофон вимкнено · " + model.appLabel }
        return model.isLocal ? "Мікрофон вимкнено · локально" : "Мікрофон вимкнено"
    }
    var body: some View {
        // Keep in-progress fields in place, including unsaved settings.
        ZStack(alignment: .topLeading) {
            TranslationHost(model:model)
            standardPanel
                .opacity(model.layout.isOverlay ? 0 : 1)
                .allowsHitTesting(!model.layout.isOverlay)
                .accessibilityHidden(model.layout.isOverlay)
            if model.layout == .mini { MiniPanel(model:model, status:stateText) }
            if model.layout == .text { CaptionOverlay(model:model, status:stateText) }
            if model.layout == .pet { PetPanel(app:model) }
        }
        .frame(width:model.panelSize.width,height:model.panelSize.height,alignment:.topLeading)
        .clipped()
        .alert(item:$model.pendingProject) { change in
            Alert(title:Text("Перейти до «\(change.url.lastPathComponent)»?"),
                message:Text("Поточний чат, незбережений ввід і тимчасові вкладення буде очищено. Збережені проєкти й задачі залишаться. " + (model.active ? "Слухання зупиниться." : "")),
                primaryButton:.destructive(Text(model.active ? "Зупинити й перейти" : "Перейти")) { model.confirmProject(change) },
                secondaryButton:.cancel(Text("Скасувати")))
        }
    }
    private var standardPanel: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, model.collapsed ? 10 : 15).frame(height: model.collapsed ? 56 : 64)
            if !model.collapsed {
                if let plan=model.answerPlan {
                    EvidenceReviewView(model:model,plan:plan).revealPanel()
                } else if let config = model.configuration {
                    SettingsView(model: model, page: config).revealPanel()
                } else if model.meetingReview != nil && model.meetingReviewVisible {
                    MeetingReviewView(model:model).revealPanel()
                } else if model.voiceRoom {
                    VoiceRoom(app:model).revealPanel()
                } else {
                    controls
                    Divider()
                    if model.meetingReview != nil || model.canFinishMeeting {
                        HStack {
                            Button(model.canFinishMeeting ? "Завершити й підсумувати" : "Огляд зустрічі · не збережено") {
                                if model.canFinishMeeting {model.finishMeeting()} else {model.openMeetingReview()}
                            }.buttonStyle(.link).help(model.canFinishMeeting ? ChatHelp.finish : "Повернутися до незбереженого огляду зустрічі")
                            Spacer()
                            if model.canFinishMeeting { Text("Стоп видаляє репліки").foregroundStyle(.secondary) }
                        }.font(.caption).padding(.horizontal,15).frame(height:30).background(Color.lagoon.opacity(0.08))
                    }
                    if let proposed = model.prefs.projects.first(where: { $0.id == model.suggested }) {
                        HStack {
                            Text("Перейти до \(proposed.name)?").lineLimit(1)
                            Spacer()
                            Button("Так") { model.requestProject(proposed.url) }.disabled(model.locked)
                            Button("Ні") { model.suggested = nil }
                        }.font(.caption).padding(9).background(Color.lagoon.opacity(0.08))
                    }
                    switch model.page {
                    case .chat: ChatView(model: model).revealPanel()
                    case .work: WorkView(model: model).revealPanel()
                    case .notes: NotesView(model: model).revealPanel()
                    case .day: DayView(model:model).revealPanel()
                    }
                }
                if !model.notice.isEmpty {
                    HStack(spacing: 9) {
                        Image(systemName: "info.circle").foregroundStyle(.orange)
                        Text(model.notice).font(.callout).lineLimit(4).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button { model.notice = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Закрити повідомлення").help("Приховати це повідомлення")
                    }.padding(11).background(.orange.opacity(0.1))
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background(LinearGradient(colors: [.lagoon.opacity(0.085),.clear,.clear],startPoint: .topLeading,endPoint:.bottomTrailing))
        .background(Color.paper)
        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(Color.primary.opacity(0.17)).allowsHitTesting(false))
        .tint(.lagoon)
        .onChange(of: model.page) { _,_ in model.badge = "" }
    }
    var header: some View {
        HStack(spacing: 9) {
            HStack(spacing: 9) {
                Brand()
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.collapsed && !model.badge.isEmpty ? model.badge : "Background Context")
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded)).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(model.active ? .orange : Color.secondary.opacity(0.6)).frame(width: 6,height: 6)
                        Text(model.collapsed && !model.notice.isEmpty && !model.active ? model.notice : stateText)
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }.overlay(DragArea())
            if model.windowSession != nil {
                Glyph("rectangle.slash","Зупинити захоплення вікна") { model.stopWindow() }
            }
            if model.active && !model.voiceRoom { Glyph("stop.fill", "Зупинити слухання",tip:ChatHelp.stop) { model.stop() } }
            LayoutMenu(model:model)
            if !model.collapsed {
                Glyph(model.configuration == nil ? "gearshape" : "checkmark", model.configuration == nil ? "Налаштування" : "Готово") {
                    model.configuration = model.configuration == nil ? .audio : nil
                }
            }
            Glyph(model.collapsed ? "arrow.up.left.and.arrow.down.right" : "minus", model.collapsed ? "Розгорнути" : "Згорнути") {
                model.collapsed.toggle()
                if !model.collapsed { model.badge = "" }
            }
        }
    }
    var controls: some View {
        VStack(spacing: 11) {
            HStack(spacing: 10) {
                Menu {
                    if model.project != nil {
                        Button("Без проєкту…") { releaseFolder = true }
                        Divider()
                    }
                    ForEach(model.prefs.projects) { profile in
                        Button(profile.name) { model.requestProject(profile.url) }.disabled(profile.id == model.prefs.selected)
                    }
                    Divider()
                    Button("Закріпити папку проєкту…") { model.pickFolder() }
                    Button("Джерела проєкту…") { model.configuration = .project }
                } label: {
                    Label(model.project?.name ?? "Вибрати проєкт", systemImage: model.project == nil ? "folder.badge.plus" : "pin.fill")
                        .lineLimit(1).truncationMode(.middle)
                }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).accessibilityLabel("Вибір проєкту").help("Закріпити папку, змінити проєкт або відкрити його джерела. Зміна проєкту очищає сесію.")
                .alert("Перейти до розмови без проєкту?",isPresented:$releaseFolder) {
                    Button("Перейти") { model.leaveProject() }
                    Button("Скасувати",role:.cancel) {}
                } message: {
                    Text("Поточний чат та тимчасові вкладення буде очищено. Проєкт і його збережені матеріали залишаться у списку.")
                }
                Spacer()
                Picker("Права", selection: $model.access) {
                    Text("Помічник").tag(AccessMode.assistant)
                    Text("Виконавець").tag(AccessMode.executor)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 188).disabled(model.locked).help(model.locked ? "Дочекайтеся завершення дії." : "Помічник читає дані. Виконавець запускає задачі лише після підтвердження.")
            }
            HStack(spacing: 14) {
                ForEach(Page.allCases, id: \.self) { item in
                    Button {
                        model.page = item
                    } label: {
                        Text(item.rawValue).font(.system(size: 13,weight: .semibold))
                            .foregroundStyle(item == model.page ? Color.lagoon : .secondary)
                            .padding(.bottom, 8)
                            .overlay(alignment: .bottom) { if item == model.page { Capsule().fill(Color.lagoon).frame(height: 2) } }
                    }.buttonStyle(.plain).panelHover().help(ChatHelp.page(item))
                }
                Spacer()
                Button { model.configuration = .audio } label: {
                    Label(model.isLocal ? "Локально" : "Онлайн", systemImage: model.isLocal ? "lock.shield" : "network")
                        .font(.caption).foregroundStyle(.secondary).padding(.bottom, 7)
                }.buttonStyle(.plain).help("Відкрити «Голос» і перевірити локальний або онлайн-режим")
            }
        }.padding(.horizontal, 16)
    }
}

struct ChatView: View {
    @ObservedObject var model: Assistant
    @FocusState private var focused: Bool
    @PanelState private var speakText: Exchange?
    @PanelState private var tools = false
    @PanelState private var resetID:UUID?
    @PanelState private var revealFile: SourceHit?
    @PanelState private var dropping = false
    var body: some View {
        VStack(spacing: 0) {
            if let id=resetID {
                resetConfirmation(id)
            } else {
                if model.messages.isEmpty { welcome }
                else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(model.messages) { item in message(item).revealPanel().id(item.id) }
                                if model.busy {
                                    HStack {
                                        ParticleOrb(phase:.thinking,signal:model.signal,compact:true,hidden:model.layout != .full)
                                            .frame(width:34,height:34).background(Color(red:0.02,green:0.10,blue:0.14),in:Circle())
                                        Text(model.answerProgress ?? "Шукаю відповідь…").foregroundStyle(.secondary)
                                    }
                                }
                                Color.clear.frame(height: 1).id("end")
                            }.padding(15)
                        }
                        .onChange(of: model.messages.last?.id, initial: true) { _,_ in
                            guard let item=model.messages.last,model.chatAnchor==nil else {return}
                            // Wait for the evidence sheet to close and the message height to be laid out.
                            DispatchQueue.main.async {
                                guard model.messages.last?.id == item.id,model.chatAnchor==nil,model.page == .chat else {return}
                                if !item.mine && !item.hint { proxy.scrollTo(item.id,anchor:.top) }
                                else { proxy.scrollTo("end",anchor:.bottom) }
                            }
                        }
                        .onChange(of:model.chatAnchor,initial:true) { _,id in
                            guard let id else { return }
                            DispatchQueue.main.async {
                                guard model.chatAnchor == id else { return }
                                proxy.scrollTo(id,anchor:.center)
                                model.chatAnchor = nil
                            }
                        }
                    }
                }
                if model.active { StreamStatus(model:model) }
                if let reason = model.voiceWait,model.answerProgress == nil {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true).padding(.horizontal,16)
                }
                composer
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if dropping { RoundedRectangle(cornerRadius:17).strokeBorder(Color.lagoon,style:StrokeStyle(lineWidth:2,dash:[7,5])).padding(6).allowsHitTesting(false) }
        }
        .dropDestination(for:URL.self) { urls,_ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty, !model.busy, !model.locked else { return false }
            model.loadFiles(files)
            return true
        } isTargeted: { dropping = $0 }
        .alert("Показати вкладення у Finder?",isPresented:Binding(get:{revealFile != nil},set:{ if !$0 { revealFile = nil } }),presenting:revealFile) { item in
            Button("Показати") { model.openHit(item) }
            Button("Скасувати",role:.cancel) {}
        } message: { item in Text(item.location) }
        .onChange(of: model.focus) { _,_ in focused = true }
        .alert("Озвучити через OpenRouter?", isPresented: Binding(get: { speakText != nil }, set: { if !$0 { speakText = nil } }), presenting: speakText) { text in
            Button("Надіслати й озвучити") { model.readAloud(text) }
            Button("Скасувати",role: .cancel) {}
        } message: { _ in Text("Текст відповіді буде передано голосовій моделі. Можлива оплата за тарифом провайдера.") }
    }
    func resetConfirmation(_ id:UUID)->some View {
        VStack(alignment:.leading,spacing:15) {
            Label("Почати нову сесію?",systemImage:"exclamationmark.triangle").font(.headline)
            Text(ChatHelp.consequences).fixedSize(horizontal:false,vertical:true)
            if let reason=model.resetBlocked {Text(reason).font(.caption).foregroundStyle(.secondary)}
            Button("Скасувати") {resetID=nil}
                .keyboardShortcut(.cancelAction)
                .help("Продовжити поточну розмову без змін")
                .overlayCheck(model,"cancel-session")
            Button {
                model.newConversation(confirming:id)
                resetID=nil
            } label: {
                Label("Очистити чат і зупинити слухання",systemImage:"trash")
                    .foregroundStyle(.red)
            }.buttonStyle(.bordered)
             .disabled(model.resetBlocked != nil || id != model.session)
             .help(model.resetBlocked ?? ChatHelp.consequences)
             .overlayCheck(model,"confirm-session")
        }.padding(22).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
    }
    var welcome: some View {
        VStack(spacing: 13) {
            Spacer()
            Image(systemName: model.hasSearchSources && !model.active ? "doc.text.magnifyingglass" : "waveform")
                .font(.system(size: 30, weight: .light)).foregroundStyle(Color.lagoon)
                .frame(width: 60,height: 60).background(Color.lagoon.opacity(0.09), in: Circle())
            Text(model.starting ? model.openingStage : model.active ? "Слухаю" : model.hasSearchSources ? "Що з’ясувати?" : "Про що поговоримо?")
                .font(.system(size: 20, weight: .semibold,design:.rounded))
            if model.microphoneOff {
                Text(model.missingApplication ? model.applicationPrompt : model.active ?
                     "Репліки програми формують контекст.\nВведіть запитання в чаті." :
                     "Лише звук програм · " + model.appLabel + "\nНатисніть «Слухати», щоб почати.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else if model.active {
                Text(model.direct ? "Скажіть запитання в мікрофон." : model.prefs.includeSystem ? "Фрази з програми формують контекст.\nГолосові запитання приймаються з мікрофона." : "Щоб отримати відповідь, натисніть\n«Запитати» або ⌃⌥Пробіл і говоріть.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else if let p = model.project {
                Text("Додайте специфікацію через «+» або\nувімкніть слухання для тихих підказок.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Button("Джерела · \(p.name)") { model.configuration = .project }.buttonStyle(.link).lineLimit(1)
            } else if !model.allContext.isEmpty {
                Text("Матеріали цієї розмови зберігаються в пам’яті.").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("«Запитати» — одне голосове запитання.\n«Слухати» — тримати розмову в контексті.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Text("Проєкт і матеріали через «+» можна додати згодом.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Spacer()
        }.frame(maxWidth:.infinity, maxHeight:.infinity)
    }
    func message(_ item: Exchange) -> some View {
        HStack(alignment: .top) {
            if item.mine { Spacer(minLength: 38) }
            VStack(alignment: .leading, spacing: 8) {
                if item.hint {
                    HStack {
                        Label("Підказка",systemImage:"sparkle").font(.caption.bold()).foregroundStyle(Color.lagoon)
                        Spacer()
                        TranslateHintButton(model:model,item:item)
                    }
                }
                if let kind=item.resultKind {
                    ResultHeader(model:model,item:item,kind:kind)
                } else if let status=item.validation {
                    Label(status.rawValue,systemImage:status == .reviewed ? "checkmark.bubble" : status == .references ? "link" : status == .extract ? "doc.text" : "exclamationmark.circle")
                        .foregroundStyle(status == .references || status == .reviewed || status == .extract ? Color.lagoon : Color.orange)
                        .font(.caption.bold()).help("Перевірка номера посилання не гарантує правильності твердження.")
                }
                Text(item.text).textSelection(.enabled).lineLimit(item.resultKind == .search ? 4 : nil)
                    .fixedSize(horizontal: false,vertical: true)
                    .overlayCheck(model,"body-"+item.id.uuidString)
                if let kind=item.resultKind {
                    if let status=item.validation, kind == .answer {
                        Text(status.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                    if item.partialSearch {
                        Text("Пошук неповний · подробиці нижче").font(.caption).foregroundStyle(.secondary)
                    }
                    if !item.hits.isEmpty || !item.diagnostics.isEmpty || kind == .search {
                        DisclosureGroup {
                            VStack(alignment:.leading,spacing:7) {
                                if kind == .search {
                                    Text(item.text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                                }
                                ForEach(item.diagnostics,id:\.self) { line in
                                    Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                                }
                                sourceRows(item)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        } label: {
                            Label(item.hits.isEmpty ? "Деталі пошуку" : "Джерела · \(item.hits.count)",
                                  systemImage:item.diagnostics.isEmpty ? "doc.text" : "info.circle")
                                .font(.caption.bold()).foregroundStyle(Color.lagoon)
                        }.help("Показати джерела відповіді, дозволи та застереження щодо пошуку").overlayCheck(model,"sources-"+item.id.uuidString)
                    }
                } else {
                    sourceRows(item)
                }
                if !item.mine && item.resultKind != .failed && item.resultKind != .unverified && !item.displayOnly && !item.hits.contains(where: { hit in hit.contextID.map { !model.isLocal && !model.sharedItems.contains($0) } ?? false }) {
                    HStack(spacing: 14) {
                        Button("До задачі") { model.draftReply(item) }.disabled(model.project == nil).help(model.project == nil ? "Спершу виберіть проєкт." : "Підготувати чернетку за цією відповіддю")
                        Menu("Зберегти") {
                            ForEach(NoteType.allCases,id:\.self) { type in
                                Button(type.rawValue) { if model.canReuse(item) { model.remember(item,as:type) } }
                            }
                        }.menuStyle(.borderlessButton).fixedSize().disabled(model.project == nil).help(model.project == nil ? "Виберіть проєкт для нотаток." : "Зберегти рішення або підсумок у нотатках проєкту")
                        Spacer()
                        Button {
                            if model.isLocal { model.readAloud(item) } else { speakText = item }
                        } label: { Image(systemName: "speaker.wave.2") }.disabled(!model.canSpeak).accessibilityLabel("Озвучити відповідь").help(model.canSpeak ? "Озвучити відповідь обраним голосом" : "Зупиніть слухання або дочекайтеся озвучення")
                        Button { model.stopVoiceOutput() } label: { Image(systemName: "speaker.slash") }.accessibilityLabel("Зупинити відтворення").help("Зупинити відтворення відповіді")
                    }.font(.caption).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.padding(11).background(item.mine ? Color.lagoon.opacity(0.13) : Color.tintPanel,in: RoundedRectangle(cornerRadius: 12))
            if !item.mine { Spacer(minLength: 0) }
        }
    }
    @ViewBuilder func sourceRows(_ item:Exchange) -> some View {
        if let query=item.searchQuestion,item.hits.isEmpty,!item.displayOnly {
            Button("Знайти у робочому вікні"){model.workDesk.show(model,query)}
                .buttonStyle(.link).font(.caption).disabled(model.active || model.locked)
        }
        if item.searchQuestion != nil && !item.assistedSearch && !model.isLocal && !item.displayOnly {
            SearchHelpControls(app:model,item:item)
        }
        ForEach(Array(item.hits.enumerated()), id: \.offset) { index, hit in
            if let shown=item.provided, !model.isLocal, !shown.contains(hit.id) {
                Text("Лише на Mac · уривок не надсилали").font(.caption2).foregroundStyle(.secondary)
            }
            if hit.live != nil {
                Label("[\(index+1)] " + hit.title,systemImage:hit.live == .window ? "macwindow" : "waveform")
                    .font(.caption.bold()).foregroundStyle(Color.lagoon)
            } else {
            Button {
                if hit.contextID != nil { revealFile = hit } else { model.openHit(hit) }
            } label: {
                Text("[\(index+1)] " + hit.title + (hit.contextID == nil ? (hit.line.map { " · \($0)" } ?? "") : ""))
                    .font(.caption).lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.link).panelHover().revealPanel().help(hit.location + "\n" + hit.detail)
                .disabled(hit.contextID != nil ? !model.mayReveal(hit) : model.isLocal && hit.location.hasPrefix("https:"))
            }
            if !hit.detail.isEmpty && !item.text.contains(hit.detail) && hit.detail != item.original {
                Text(hit.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
            }
        }
        if !item.mine && !model.isLocal && !item.hits.isEmpty && !item.displayOnly {
            EvidenceControls(app:model,item:item)
        }
    }
    var composer: some View {
        VStack(alignment:.leading,spacing:7) {
            AttachmentsBar(model:model)
            if let skill = model.effectiveGuidance.skill(model.skillID) {
                Button { model.skillID = nil } label: {
                    Label(skill.name,systemImage:"xmark.circle").font(.caption).foregroundStyle(Color.lagoon).lineLimit(1)
                }.buttonStyle(.plain)
            } else if let offer = Guidance.recommend(model.input + " " + model.topic,skills:model.effectiveGuidance.skills) {
                Button { model.skillID = offer.id } label: {
                    Label("Навичка · " + offer.name,systemImage:"lightbulb").font(.caption).lineLimit(1)
                }.buttonStyle(.link)
            }
            VStack(spacing:8) {
                HStack(spacing:7) {
                    AddContextButton(model:model)
                    TextField(model.hasSearchSources ? "Введіть запитання…" : "Запитайте або додайте матеріали…",text:$model.input,axis:.vertical)
                        .lineLimit(1...3).textFieldStyle(.plain).focused($focused)
                        .onSubmit { model.submitText() }
                        .help("Enter готує відповідь за доступними джерелами. Shift + Enter додає рядок.")
                        .accessibilityLabel("Введіть запитання").overlayCheck(model,"chat-field")
                    if model.hasSearchSources {
                        Button { model.send(model.input,searchOnly:true) } label: {
                            Label("Пошук",systemImage:"magnifyingglass").font(.callout).fixedSize()
                        }.buttonStyle(.plain).foregroundStyle(Color.lagoon)
                         .disabled(model.input.trimmed.isEmpty || model.busy || model.locked || model.loadingFiles)
                         .accessibilityLabel("Пошук без відповіді агента")
                         .panelTip(ChatHelp.search)
                         .overlayCheck(model,"source-search")
                    }
                    if model.busy { Glyph("stop.fill","Зупинити запит") { model.cancelReply() } }
                    else {
                        Glyph("arrow.up","Отримати відповідь",primary:true,tip:model.input.trimmed.isEmpty ? "Введіть запитання. "+ChatHelp.submit : model.voiceWait ?? ChatHelp.submit) { model.submitText() }.overlayCheck(model,"submit-answer")
                            .disabled(model.input.trimmed.isEmpty || model.locked || model.loadingFiles)
                    }
                }
                HStack(spacing:4) {
                    MicControls(model:model).fixedSize(horizontal:true,vertical:false)
                    Button { model.address() } label: {
                        Label(model.direct ? "Скасувати" : "Запитати",systemImage:model.microphoneOff ? "keyboard" : "waveform")
                            .frame(minHeight:26).contentShape(Rectangle())
                    }.fixedSize(horizontal:true,vertical:false).disabled(!model.askEnabled)
                        .accessibilityIdentifier("ask-by-voice")
                        .help(model.microphoneOff ? "Ввести запитання в чаті без мікрофона" : model.voiceWait ?? "Одне запитання з мікрофона").overlayCheck(model,"ask-chat")
                    Spacer(minLength:0)
                    Button { model.workDesk.show(model,model.input) } label: {
                        Image(systemName:"desktopcomputer").font(.system(size:15)).frame(width:22,height:26)
                    }.accessibilityLabel("Робоче вікно").help("Знайти на сайті та в коді · Підготувати зміну")
                     .disabled(model.active || model.locked)
                    Button { model.enterRoom() } label: {
                        Image(systemName:"headphones").font(.system(size:16)).frame(width:23,height:26)
                    }.accessibilityLabel("Голосова розмова").help(model.microphoneOff ? model.microphonePrompt : "Діалог із паузою або разове питання")
                        .disabled(model.active || model.busy || model.locked || model.loadingVoice)
                    Button { model.configuration = .window } label: {
                        Image(systemName:"macwindow").font(.system(size:15))
                            .foregroundStyle(model.windowSession != nil ? Color.lagoon : .primary)
                    }.accessibilityLabel("Вікно").help("Вибрати вікно для розпізнавання або аналізу кадру")
                    Button { tools = true } label: { Image(systemName:"ellipsis.circle").font(.system(size:16)) }
                        .accessibilityLabel("Інструменти чату").panelTip(ChatHelp.tools).overlayCheck(model,"chat-tools")
                        .popover(isPresented:$tools) {
                            VStack(alignment:.leading,spacing:12) {
                                Button {
                                    let id=model.session
                                    tools=false
                                    DispatchQueue.main.async { if model.session==id {resetID=id} }
                                }
                                label: {Label("Нова сесія…",systemImage:"square.and.pencil")}
                                    .disabled(model.resetBlocked != nil).panelTip(model.resetBlocked ?? ChatHelp.reset).overlayCheck(model,"new-session")
                                Text(model.resetBlocked ?? "Поточний чат тимчасовий. Збережені підсумки й рішення доступні в «Нотатках».")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                                Divider()
                                SkillChoice(model:model,selected:$model.skillID,topic:model.input + " " + model.topic)
                                if let p = model.project, p.sources.web, !model.isLocal {
                                    Divider()
                                    ManualPublicQuery(model:model,project:p).id(p.id)
                                }
                                Divider()
                                Text(model.microphoneOff ? "⌃⌥Пробіл відкриває чат без увімкнення мікрофона." : "⌃⌥Пробіл відкриває чат. Під час слухання наступна фраза з мікрофона стане запитанням.")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                            }.padding(15).frame(width:335)
                             .background(model.interfaceOnly ? Color(nsColor:.windowBackgroundColor) : Color.clear)
                             .overlayCheck(model,"tools-base")
                        }
                }.buttonStyle(.plain).font(.system(size:12,weight:.medium)).padding(.horizontal,2)
            }.padding(10)
                .background(Color(nsColor:.textBackgroundColor).opacity(0.82), in:RoundedRectangle(cornerRadius:17))
                .overlay(RoundedRectangle(cornerRadius:17).strokeBorder(focused ? Color.lagoon : .secondary.opacity(0.27)).allowsHitTesting(false))
            HStack {
                Text(model.interfaceOnly && CommandLine.arguments.contains("--answer-check") ? "Демонстрація · тестовий агент" : model.isLocal ? "Whisper · Ollama" : (model.listening ? "Запит і репліки → " : "Голос → OpenRouter  ·  Чат → ") + (model.chatAgent.title)).lineLimit(1)
                Spacer()
                Text(model.shortcutAvailable ? "⌃⌥Пробіл" : "Меню")
            }.font(.system(size:11)).foregroundStyle(.secondary).padding(.horizontal,4)
        }.padding(.horizontal,14).padding(.bottom,12).padding(.top,5)
    }
}

// Use the standard property wrapper even when the CLT SDK lacks the Xcode State macro plugin.
typealias PanelState<Value> = SwiftUI.State<Value>
