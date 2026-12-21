import SwiftUI

struct LayoutMenu: View {
    @ObservedObject var model: Assistant
    var body: some View {
        Menu {
            ForEach(PanelLayout.allCases, id:\.self) { layout in
                Button { model.chooseLayout(layout) } label: {
                    Label(layout.rawValue,systemImage:layout == model.layout ? "checkmark" : layout.symbol)
                }
                .accessibilityLabel(layout.rawValue)
                .accessibilityValue(layout == model.layout ? "Вибрано" : "")
                .help(layout.helpText)
            }
        } label: {
            Image(systemName:"rectangle.on.rectangle").font(.system(size:13, weight:.medium))
                .frame(width:27,height:27)
                .background(Color.tintPanel,in:Circle())
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Вигляд").accessibilityValue(model.layout.rawValue)
        .help("Змінити вигляд панелі або згорнути її. Зараз — " + model.layout.rawValue + ".")
    }
}

private enum OverlayHelp {
    static let close = "Закрити уривок і повернутися до реплік та підказок."
    static let previous = "Показати уривок із попереднього джерела цієї відповіді."
    static let next = "Показати уривок із наступного джерела цієї відповіді."
    static let preview = "Переглянути уривок джерела тут, не відкриваючи оригінал."
    static func original(_ source:SourceHit) -> String {
        if source.workTab != nil {return "Перейти до джерела в робочій вкладці."}
        if source.memoryID != nil {return "Відкрити відповідний запис у пам’яті проєкту."}
        return source.location.hasPrefix("/") ? "Показати файл джерела у Finder." : "Відкрити посилання на джерело в браузері."
    }
}

private extension Assistant {
    var waitingForLines: String {
        if starting { return openingStage }
        if direct { return "Говоріть у мікрофон" }
        if listening { return "Чекаю на першу репліку…" }
        if !notice.isEmpty { return notice }
        return "Відкрийте чат і натисніть «Слухати»."
    }
    var waitingForContext: String {
        if busy { return "Готую відповідь…" }
        if prefs.hints == .manual { return "Підказки лише на запит" }
        return "Тут з’явиться підказка або відповідь."
    }
}

struct CaptionOverlay: View {
    @ObservedObject var model: Assistant
    let status: String
    private let mint = Color(red:0.45,green:1,blue:0.87)
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var text:[CaptionText.Line] {
        var lines = model.captions.map {
            CaptionText.Line(prefix:$0.speaker+"  ",text:$0.text,peer:$0.source == .application)
        }
        if lines.isEmpty { lines.append(.init(prefix:"",text:model.waitingForLines)) }
        if let item = model.overlayContext {
            lines.append(.init(prefix:item.hint ? "✦  Підказка  " : "✦  Відповідь  ",text:item.text))
        } else { lines.append(.init(prefix:"",text:model.waitingForContext)) }
        return lines
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:6) {
                Image(systemName:"line.3.horizontal")
                Image(systemName:model.active ? "waveform" : "mic.slash.fill")
                Text(status).lineLimit(1)
                Spacer(minLength:0)
                Text(model.captionPassThrough ? "Кліки проходять · меню ↑" : (model.active ? "Стоп у меню" : "Чат у меню"))
                    .fixedSize().foregroundStyle(.white.opacity(0.85))
                Image(systemName:"waveform.circle")
            }
            .font(.system(size:13,weight:.semibold))
            .foregroundStyle(mint)
            .frame(height:22).overlay(DragArea())
            .accessibilityElement(children:.combine)
            .help(model.captionPassThrough ? "Повернути взаємодію можна через меню Background Context у смузі меню macOS." :
                status + ". Перетягніть за заголовок. Чат і зупинка слухання доступні в меню macOS.")
            CaptionText(lines:text,online:!model.isLocal)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
            if let item = model.overlayContext, let source = model.previewSource ?? item.hits.first {
                HStack {
                    CaptionAction(title:source.overlayTitle,icon:model.previewSource == nil ? "doc.text" : "chevron.up",
                                  tip:model.previewSource == nil ? OverlayHelp.preview : OverlayHelp.close) {
                        if model.previewSource == nil { model.inspectSource(item.id) } else { model.closePreview() }
                    }.frame(height:21).overlayCheck(model,source.overlayTitle)
                        .onHover { inside in
                            if model.overlay.preview == nil { model.overlay.hoveredSource = inside ? item.id : nil }
                        }
                    Spacer(minLength:4)
                    if model.previewSource != nil, let action = model.originalAction(source) {
                        Button(action) { model.openOriginal(source) }.buttonStyle(.plain).fixedSize()
                            .help(OverlayHelp.original(source))
                    }
                }.foregroundStyle(mint).font(.system(size:13,weight:.semibold))
                if let selected = model.overlay.preview {
                    Divider().overlay(Color.white.opacity(0.25))
                    CaptionText(lines:[.init(prefix:"",text:source.detail.isEmpty ? source.title : source.detail,code:true)],
                                online:!model.isLocal)
                        .frame(height:88)
                    HStack {
                        if item.hits.count > 1 {
                            Button { model.inspectSource(item.id,index:selected.index-1) } label: { Image(systemName:"chevron.left") }
                                .disabled(selected.index == 0).accessibilityLabel("Попереднє джерело").help(OverlayHelp.previous)
                            Text("\(selected.index+1) із \(item.hits.count)")
                            Button { model.inspectSource(item.id,index:selected.index+1) } label: { Image(systemName:"chevron.right") }
                                .disabled(selected.index+1 == item.hits.count).accessibilityLabel("Наступне джерело").help(OverlayHelp.next)
                        }
                        Spacer()
                        CaptionAction(title:"Закрити уривок",tip:OverlayHelp.close) { model.closePreview() }.fixedSize().overlayCheck(model,"Закрити уривок")
                    }.buttonStyle(.plain).foregroundStyle(mint).font(.system(size:13,weight:.semibold))
                }
            }
        }
        .padding(.horizontal,15).padding(.vertical,11)
        .frame(width:model.panelSize.width,height:model.panelSize.height)
        .background(.black.opacity(reduceTransparency ? 1 : 0.78),in:RoundedRectangle(cornerRadius:16,style:.continuous))
        .allowsHitTesting(!model.captionPassThrough)
    }
}

struct MiniPanel: View {
    @ObservedObject var model: Assistant
    let status: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            header
            VStack(alignment:.leading,spacing:6) {
                if model.captions.isEmpty {
                    Text(model.waitingForLines).foregroundStyle(.secondary).lineLimit(3)
                }
                ForEach(model.captions) { line in
                    HStack(alignment:.firstTextBaseline,spacing:8) {
                        (Text(line.speaker + "  ").fontWeight(.semibold).foregroundColor(
                            line.source == .microphone ? .lagoon : (scheme == .dark ? Color(red:0.74,green:0.72,blue:1) : .indigo)) + Text(line.text))
                            .lineLimit(2).frame(maxWidth:.infinity,alignment:.leading)
                        Text(line.stamp).font(.system(size:10.5).monospacedDigit())
                            .foregroundStyle(.secondary).fixedSize()
                            .accessibilityLabel("Час репліки").accessibilityValue(line.stamp)
                            .help("Час репліки · " + line.label)
                    }
                }
            }
            .font(.system(size:13.5))
            .padding(.horizontal,4)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            context
        }
        .padding(11)
        .frame(width:model.panelSize.width,height:model.panelSize.height)
        .background(Color.paper.opacity(reduceTransparency ? 1 : 0.91))
        .clipShape(RoundedRectangle(cornerRadius:19,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:19,style:.continuous)
            .strokeBorder(Color.primary.opacity(0.14)).allowsHitTesting(false))
        .tint(.lagoon)
    }
    private var header: some View {
        HStack(spacing:9) {
            HStack(spacing:7) {
                Image(systemName:model.active ? "waveform" : "mic.slash")
                    .foregroundStyle(model.active ? .lagoon : Color.secondary)
                    .font(.system(size:15,weight:.semibold))
                Text(status).lineLimit(1).font(.system(size:12,weight:.semibold))
                Spacer(minLength:0)
            }
            .padding(.leading,4)
            .frame(height:27)
            .overlay(DragArea())
            .accessibilityElement(children:.ignore).accessibilityLabel("Стан мініпанелі").accessibilityValue(status)
            .help(status + ". Перетягніть мініпанель за заголовок.")
            if model.windowSession != nil {
                Button { model.stopWindow() } label: { Image(systemName:"rectangle.slash") }
                    .accessibilityLabel("Зупинити захоплення вікна").help(AudioControlHelp.stopWindow)
            }
            if model.active {
                if model.canFinishMeeting {
                    Button { model.finishMeeting() } label: { Image(systemName:"checklist") }
                        .help(AudioControlHelp.finish).accessibilityLabel("Завершити й підсумувати")
                }
                Button { model.stop() } label: {
                    Label("Стоп",systemImage:"stop.fill")
                        .font(.system(size:12,weight:.semibold)).padding(.horizontal,11).frame(height:26)
                        .foregroundStyle(.red).background(Color.red.opacity(0.10),in:Capsule())
                }.buttonStyle(.plain).accessibilityLabel("Зупинити слухання").overlayCheck(model,"Зупинити слухання")
                    .help(AudioControlHelp.stop)
            } else {
                Button("Відкрити чат") { model.openChat?() }.buttonStyle(.plain).foregroundStyle(Color.lagoon)
                    .help("Розгорнути чат і перейти до поля запиту.")
            }
            LayoutMenu(model:model)
        }
    }
    private var context: some View {
        VStack(alignment:.leading,spacing:5) {
            if let item = model.overlayContext {
                HStack(spacing:6) {
                    Label(item.hint ? "Підказка" : "Відповідь",systemImage:"sparkles")
                        .font(.system(size:12.5,weight:.semibold))
                    if model.latestContext?.id != item.id {
                        Text("Є новіша").font(.caption).foregroundStyle(Color.primary.opacity(0.74))
                            .help("Щоб побачити новішу відповідь, закрийте уривок, відкріпіть поточну й відведіть вказівник від джерела.")
                    }
                    Spacer()
                    if item.hint { TranslateHintButton(model:model,item:item) }
                    let pinned = model.overlay.pinned == item.id
                    Button { model.togglePin(item.id) } label: {
                        Image(systemName:pinned ? "pin.fill" : "pin").frame(width:25,height:22).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .help(pinned ? "Дозволити показ нових відповідей після закриття уривка." :
                            "Залишити цей текст у мініпанелі, коли з’являться нові відповіді.")
                        .accessibilityLabel(pinned ? "Відкріпити" : "Закріпити").overlayCheck(model,pinned ? "Відкріпити" : "Закріпити")
                }.foregroundStyle(Color.lagoon)
                Text(item.text).font(.system(size:14,weight:.medium)).lineLimit(2)
                    .frame(maxWidth:.infinity,minHeight:34,alignment:.topLeading)
                HStack(spacing:10) {
                    if let source = model.previewSource ?? item.hits.first {
                        Button {
                            if model.previewSource == nil { model.inspectSource(item.id) }
                            else { model.closePreview() }
                        } label: {
                            Label(source.overlayTitle,systemImage:model.previewSource == nil ? "doc.text" : "chevron.up")
                                .lineLimit(1).truncationMode(.middle)
                                .frame(height:22).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(source.overlayTitle).overlayCheck(model,source.overlayTitle)
                            .help(model.previewSource == nil ? OverlayHelp.preview : OverlayHelp.close)
                            .onHover { inside in
                                if model.overlay.preview == nil {
                                    model.overlay.hoveredSource = inside ? item.id : nil
                                }
                            }
                    }
                    Spacer(minLength:0)
                    Button { model.discuss(item.id) } label: {
                        Label("Уточнити",systemImage:"bubble.left").fixedSize().frame(height:22)
                    }.buttonStyle(.plain).accessibilityLabel("Уточнити").overlayCheck(model,"Уточнити")
                        .help("Перейти до цього повідомлення в чаті. Запит можна написати й надіслати самостійно.")
                }.font(.system(size:12,weight:.medium)).foregroundStyle(Color.lagoon)
                if let source = model.previewSource, let selection = model.overlay.preview {
                    preview(item,selection:selection,source:source)
                }
            } else {
                Label(model.waitingForContext,systemImage:"sparkles")
                    .foregroundStyle(Color.lagoon).font(.callout.weight(.medium))
                    .frame(maxWidth:.infinity,minHeight:40,alignment:.leading)
            }
        }
        .padding(.vertical,8).padding(.horizontal,11)
        .background(Color.lagoon.opacity(0.085),in:RoundedRectangle(cornerRadius:12,style:.continuous))
    }
    private func preview(_ item:Exchange, selection:OverlaySelection.Preview, source:SourceHit) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Divider()
            HStack(spacing:6) {
                Text(source.location.isEmpty ? source.title : source.location)
                    .font(.caption).lineLimit(1).truncationMode(.middle).help(source.location.isEmpty ? source.title : source.location)
                Spacer(minLength:0)
                Button { model.closePreview() } label: {
                    Image(systemName:"xmark").frame(width:22,height:22)
                }.buttonStyle(.plain).accessibilityLabel("Закрити уривок").help(OverlayHelp.close).overlayCheck(model,"Закрити уривок")
            }.foregroundStyle(.secondary)
            ScrollView {
                Text(source.detail.isEmpty ? source.title : source.detail)
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }.id(source.id)
            HStack {
                if item.hits.count > 1 {
                    Button { model.inspectSource(item.id,index:selection.index-1) } label: {
                        Image(systemName:"chevron.left")
                    }.disabled(selection.index == 0).accessibilityLabel("Попереднє джерело").help(OverlayHelp.previous)
                    Text("\(selection.index+1) із \(item.hits.count)").monospacedDigit()
                    Button { model.inspectSource(item.id,index:selection.index+1) } label: {
                        Image(systemName:"chevron.right")
                    }.disabled(selection.index+1 == item.hits.count).accessibilityLabel("Наступне джерело").help(OverlayHelp.next)
                }
                Spacer()
                if let action = model.originalAction(source) {
                    Button(action) { model.openOriginal(source) }.help(OverlayHelp.original(source))
                }
            }.controlSize(.small).font(.caption)
        }.frame(height:134)
    }
}
