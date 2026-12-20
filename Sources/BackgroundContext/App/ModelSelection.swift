import SwiftUI

extension Archive {
    var catalogFile:URL { directory.appending(path:"voice-catalog.json") }
}

extension Assistant {
    func cancelCatalogUpdate() {
        catalogID = UUID()
        catalogRequest?.cancel()
        catalogRequest = nil
        catalogLoading = false
        catalogProblem = ""
    }
    func refreshCatalog(send:@escaping VoiceCatalog.Transport = { try await VoiceNetwork.send($0) }) {
        guard !isLocal, !active, !busy, !loadingVoice, !locked, !catalogLoading else { return }
        cancelCatalogUpdate()
        let token = catalogID
        catalogLoading = true
        catalogRequest = Task { [weak self] in
            defer { if self?.catalogID == token { self?.catalogLoading = false } }
            do {
                try Task.checkCancellation()
                guard let mode = self?.prefs.mode else { return }
                let result = try await VoiceCatalog.download(mode:mode,send:send)
                guard let self, !Task.isCancelled, token == self.catalogID, !self.isLocal else { return }
                guard !self.active, !self.busy, !self.loadingVoice else {
                    self.catalogProblem = "Завершіть поточний запит і повторіть оновлення."
                    return
                }
                do { try result.save(self.archive.catalogFile) }
                catch {
                    self.catalogProblem = "Не вдалося зберегти каталог на Mac. Залишився попередній список."
                    return
                }
                self.catalog = result
                self.catalogOrigin = "Оновлено"
            } catch {
                guard let self, !Task.isCancelled, self.catalogID == token, !self.isLocal else { return }
                self.catalogProblem = "Не вдалося оновити список. Перевірте мережу й повторіть. Залишився попередній каталог."
            }
        }
    }

    func chooseModel(_ role:CatalogRole, id:String, voice:String? = nil) {
        guard !isLocal, !active, !busy, !loadingVoice, !locked, !catalogLoading else { return }
        do {
            prefs.audio = try catalog.selecting(role,id:id,voice:voice,in:prefs.audio)
            catalogPanel = nil
        } catch {
            catalogProblem = error.localizedDescription
            catalogPanel = nil
        }
    }
}

struct RouterSelection: View {
    @ObservedObject var model: Assistant
    private var speech: CatalogModel? { model.catalog.find(.tts,model.prefs.audio.ttsModel) }
    private var controlsDisabled: Bool { model.catalogLoading || model.loadingVoice }

    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Text("OpenRouter").font(.headline)
                if !model.catalog.analysis.isEmpty {
                    Text(model.catalogOrigin + " · " + model.catalog.fetchedAt.formatted(.dateTime.locale(Locale(identifier:"uk_UA")).day().month(.abbreviated)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.catalogLoading {
                    ProgressView().controlSize(.small)
                    Button("Скасувати") { model.cancelCatalogUpdate() }.buttonStyle(.link)
                } else {
                    Button { model.refreshCatalog() } label: { Label("Оновити",systemImage:"arrow.clockwise") }
                        .buttonStyle(.link).help("Оновити публічний каталог без ключа й запитів до моделей")
                        .disabled(model.loadingVoice)
                }
            }
            if !model.catalogProblem.isEmpty {
                Text(model.catalogProblem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            VStack(spacing:0) {
                ForEach(CatalogRole.allCases,id:\.self) { role in
                    if role != .stt { Divider() }
                    row(role)
                }
            }.background(Color.tintPanel,in:RoundedRectangle(cornerRadius:10))
            if CatalogRole.allCases.contains(where:{ (try? model.catalog.require($0,model.prefs.audio)) == nil }) {
                Text("Вибір збережено. Недоступні позиції позначено. Оновіть каталог або змініть їх вручну.")
                    .foregroundStyle(.orange).font(.caption).fixedSize(horizontal:false,vertical:true)
            }
            if let date = model.catalog.find(.analysis,model.prefs.audio.analysisModel)?.expires {
                Text("Модель аналізу доступна до \(date) за каталогом.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    func row(_ role:CatalogRole) -> some View {
        let settings = model.prefs.audio
        let selected = try? model.catalog.require(role, settings)
        let count = role == .voice ? (speech?.voices.count ?? 0) : model.catalog.rows(role).count
        let id = role.current(settings)
        let title = role == .voice ? id : (role == .tts ? speech?.name : selected?.name) ?? id
        let unavailable = role == .tts ? speech == nil : selected == nil
        return Button { model.catalogPanel = role } label: {
            HStack(spacing:6) {
                Text(role.rawValue).font(.callout).frame(width:95,alignment:.leading)
                if unavailable { Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange) }
                Text(title).font(.callout).lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading)
                Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Image(systemName:"chevron.right").font(.caption2).foregroundStyle(Color.lagoon)
            }.padding(.horizontal,9).frame(height:32).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("\(role.rawValue) · \(title) · \(count)").help(id)
            .disabled(controlsDisabled || count == 0)
    }
}

struct ModelBrowser: View {
    @ObservedObject var model:Assistant
    let role:CatalogRole
    @PanelState private var filter = ""
    @PanelState private var pending: CatalogModel?
    private var speech: CatalogModel? {
        if role == .voice { return model.catalog.find(.tts,model.prefs.audio.ttsModel) }
        return pending
    }
    private var selected:String { role.current(model.prefs.audio) }
    private var query:String { filter.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var matches:[CatalogModel] {
        let list = model.catalog.rows(role).filter { $0.matches(query) }
        guard let current = list.first(where: { $0.id == selected }) else { return list }
        return [current] + list.filter { $0.id != selected }
    }
    private var voices:[String] {
        (speech?.voices ?? []).filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Button {
                    if pending != nil { filter = ""; pending = nil }
                    else { model.catalogPanel = nil }
                } label: { Label("Назад",systemImage:"chevron.left") }.buttonStyle(.link)
                Spacer()
                Text(speech != nil ? "Вибрати голос" : role.rawValue).font(.headline)
                Spacer()
                Button("Скасувати") { model.catalogPanel = nil }.buttonStyle(.link)
            }
            if let speech {
                Text(speech.name + " · " + speech.format.uppercased()).font(.callout.weight(.medium)).lineLimit(2)
                if pending != nil {
                    Text("Натисніть голос, щоб зберегти модель і голос разом.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            } else if role == .analysis {
                Text("Для голосових відповідей. Текстовий чат залишається на вибраному агенті.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            HStack(spacing:7) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField(speech == nil ? "Назва, ID або провайдер" : "Знайти голос",text:$filter)
                    .textFieldStyle(.plain)
                if !filter.isEmpty {
                    Button { filter = "" } label:{ Image(systemName:"xmark.circle.fill") }
                        .accessibilityLabel("Очистити пошук").buttonStyle(.plain)
                }
                Text(String(speech == nil ? matches.count : voices.count)).foregroundStyle(.secondary).font(.caption.monospacedDigit())
            }.padding(9).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:9))
            ScrollView {
                LazyVStack(alignment:.leading,spacing:3) {
                    if let speech {
                        if voices.isEmpty { empty }
                        ForEach(voices,id:\.self) { voice in
                            let current = model.prefs.audio.ttsModel == speech.id && model.prefs.audio.ttsVoice == voice
                            option(voice,detail:nil,selected:current) {
                                model.chooseModel(.tts,id:speech.id,voice:voice)
                            }
                        }
                    } else {
                        if matches.isEmpty { empty }
                        ForEach(matches) { item in
                            let suffix = role == .tts ? "  ·  " + item.format.uppercased() + "  ·  \(item.voices.count) гол." :
                                item.expires.map { "  ·  до " + $0 } ?? ""
                            option(item.name,detail:item.id + suffix,selected:item.id == selected) {
                                if role == .tts { filter = ""; pending = item }
                                else { model.chooseModel(role,id:item.id) }
                            }
                        }
                    }
                }.padding(.trailing,4)
            }.scrollIndicators(.visible).id((speech?.id ?? role.rawValue) + filter)
            Text("Пошук на Mac. Доступ, мови й ціна залежать від провайдера.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(.bottom,10)
    }
    var empty:some View { Text("Збігів немає. Спробуйте іншу назву.").foregroundStyle(.secondary).padding(.vertical) }
    func option(_ title:String,detail:String?,selected:Bool,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    Text(title).font(.callout.weight(.medium)).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                }.fixedSize(horizontal:false,vertical:true)
                Spacer()
                if selected { Image(systemName:"checkmark").foregroundStyle(Color.lagoon) }
                else if role == .tts && pending == nil { Image(systemName:"chevron.right").foregroundStyle(.secondary) }
            }.padding(9).background(selected ? Color.lagoon.opacity(0.1) : Color.clear,in:RoundedRectangle(cornerRadius:9))
             .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(model.locked || model.active || model.busy || model.loadingVoice)
    }
}

struct LocalModelSelector:View {
    @ObservedObject var model:Assistant
    @PanelState private var items = [String]()
    @PanelState private var status = ""
    @PanelState private var job:Task<Void,Never>?
    var body: some View {
        HStack {
            TextField("Назва встановленої моделі",text:$model.prefs.audio.ollamaModel)
            Button(job == nil ? "Знайти в Ollama" : "Скасувати") {
                if let task = job { task.cancel(); job = nil; return }
                items = []; status = ""
                job = Task {
                    defer { if !Task.isCancelled { job = nil } }
                    do {
                        let names = try await model.voice.installedOllamaModels()
                        guard !Task.isCancelled,model.isLocal else { return }
                        items = names
                        if names.isEmpty { status = "Сумісних локальних чат-моделей не знайдено." }
                    } catch {
                        if !Task.isCancelled { status = error.localizedDescription }
                    }
                }
            }
        }.onDisappear { job?.cancel(); job = nil }
        if !items.isEmpty {
            Menu("Встановлені моделі · \(items.count)") {
                ForEach(items,id:\.self) { value in
                    Button { model.prefs.audio.ollamaModel = value } label: {
                        if value == model.prefs.audio.ollamaModel { Label(value,systemImage:"checkmark") }
                        else { Text(value) }
                    }
                }
            }
        }
        if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
    }
}
