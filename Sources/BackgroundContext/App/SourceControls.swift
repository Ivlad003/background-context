import SwiftUI

extension Assistant {
    func importSource(_ action:SourceAction,asTasks:Bool=false,completion:@escaping (SourceAction.Result) -> Void) {
        guard !isLocal, !locked, !busy, !interfaceOnly, !loadingFiles, configuration == .mcp else { return }
        let current = session, mode = prefs.mode
        networkAction = true
        importingSource = true
        notice = ""
        pending = Task {
            defer { importingSource = false; networkAction = false }
            do {
                let result = try await action.run(mode:mode)
                guard session == current, configuration == .mcp, !isLocal, !Task.isCancelled else { return }
                if case let .item(item,warning) = result {
                    networkAction = false
                    importingSource = false
                    if asTasks,case .transcript(let recording)=action {
                        importPlaud(item,recording:recording.id)
                        return
                    }
                    addContext(item)
                    guard conversationItems.contains(where: { $0.id == item.id }) else { return }
                    configuration = nil
                    notice = [warning,item.partial ? "Додано частину тексту через ліміт або захищені рядки." : ""]
                        .filter { !$0.isEmpty }.joined(separator:" ")
                } else { completion(result) }
            } catch {
                guard !Task.isCancelled, session == current else { return }
                notice = error.localizedDescription
            }
        }
    }
}

struct SourceControls:View {
    @ObservedObject var model:Assistant
    @PanelState private var link = ""
    @PanelState private var ocr = false
    @PanelState private var info = ""
    @PanelState private var progress = ""
    @PanelState private var recordings = [PlaudRecording]()
    @PanelState private var selected = ""
    @PanelState private var page = 0

    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Text("Джерела для розмови").font(.headline)
            Text(model.isLocal ? "MCP вимкнено. У розділі «Голос» виберіть «Онлайн»." :
                 "Лише читання. Матеріали залишаються в цій розмові. Дозвіл на уривки онлайн можна дати у меню вкладення.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if model.importingSource {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.callout)
                    Spacer()
                    Button("Скасувати") { model.pending?.cancel() }
                }
            }
            Group {
                figma
                plaud
            }.disabled(model.isLocal || model.locked || model.busy || model.loadingFiles)
            Divider()
        }
    }

    var figma:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Label("Figma",systemImage:"square.on.square").font(.headline)
                Spacer()
                Button("Перевірити") { start(.checkFigma,"Перевіряю Figma…") }
                Button("Увійти") { start(.loginFigma,"Підтвердьте вхід у браузері") }
            }
            if !info.isEmpty { Text(info).font(.callout).foregroundStyle(Color.lagoon) }
            TextField("Посилання на фрейм із node-id",text:$link).textFieldStyle(.roundedBorder)
            Toggle("Розпізнати текст зображення на Mac",isOn:$ocr).font(.callout)
            Button("Додати фрейм") {
                do { start(.frame(try FigmaNode(link),ocr:ocr),"Отримую шари Figma…") }
                catch { model.notice = error.localizedDescription }
            }.disabled(link.trimmed.isEmpty)
        }.padding(12).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:12))
    }

    var plaud:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Label("PLAUD",systemImage:"waveform").font(.headline)
                Spacer()
                Button(page == 0 ? "Останні записи" : "Оновити") { load(1) }
            }
            if page == 0 {
                Text("Виберіть запис, щоб додати його транскрипцію. Аудіо не завантажується.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else {
                if recordings.isEmpty { Text("На цій сторінці немає записів.").font(.callout) }
                else {
                    Picker("Запис PLAUD",selection:$selected) {
                        Text("Виберіть запис…").tag("")
                        ForEach(recordings) { item in Text(item.title).tag(item.id) }
                    }.labelsHidden().frame(maxWidth:.infinity).clipped()
                }
                if model.project != nil {
                    Text("Для чернеток починайте рядки із «Завдання:» або /task. Вони зберігаються у вибраному проєкті без запуску.").font(.caption)
                    Button("Додати позначені завдання в чернетки"){
                        if let item=recordings.first(where:{$0.id==selected}) {
                            model.importSource(.transcript(item),asTasks:true){_ in}
                        }
                    }.disabled(selected.isEmpty)
                }
                HStack {
                    Button("Додати транскрипцію") {
                        if let item = recordings.first(where:{ $0.id == selected }) {
                            start(.transcript(item),"Читаю транскрипцію…")
                        }
                    }.disabled(selected.isEmpty)
                    Spacer()
                    Button { load(page-1) } label:{ Image(systemName:"chevron.left") }
                        .disabled(page <= 1).help("Новіші записи")
                    Text("\(page)").font(.caption)
                    Button { load(page+1) } label:{ Image(systemName:"chevron.right") }
                        .disabled(recordings.count < 20).help("Старіші записи")
                }
            }
        }.padding(12).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:12))
    }

    func load(_ page:Int) { start(.recordings(page),"Отримую список PLAUD…") }
    func start(_ action:SourceAction,_ status:String) {
        progress = status
        if action.figma { info = "" }
        model.importSource(action) { result in
            switch result {
            case .status(let value): info = value
            case .choices(let items,let number):
                recordings = items
                page = number
                selected = ""
            case .item: break
            }
        }
    }
}
