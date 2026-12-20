import SwiftUI
import AppKit

enum LocalModels {
    static var small:URL? { Bundle.main.url(forResource:"ggml-small-q5_1",withExtension:"bin") }
    static var shipped:URL? {small ?? tiny}
    static func effective(_ path:String,language:AnswerLanguage,bundled:URL?=small,currentTiny:URL?=tiny)->String {
        let fromPreviousBundle=path.range(of:#"/Background Context(?: 0\.(?:[0-9]|10|11)\.\d+)?\.app/Contents/Resources/ggml-tiny\.bin$"#,options:.regularExpression) != nil
        if (path.isEmpty || fromPreviousBundle) && path != currentTiny?.path {
            if language == .ukrainian,let bundled {return bundled.path}
            return currentTiny?.path ?? bundled?.path ?? path
        }
        return path
    }
    static var tiny: URL? { Bundle.main.url(forResource: "ggml-tiny", withExtension: "bin") }
    static func matches(_ settings: AudioSettings) -> [URL] {
        var files = [URL]()
        let user = FileManager.default.homeDirectoryForCurrentUser
        files += [small,tiny].compactMap{$0}
        for sub in [".cache/whisper", ".cache/whisper.cpp", "Models", "Downloads",
                    "Library/Application Support/voice-transcriber/models", "Library/Application Support/Whisper/models",
                    "Library/Application Support/Background Context/Models"] {
            let dir = user.appending(path: sub)
            let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options:.skipsHiddenFiles)) ?? []
            files += urls.filter { $0.lastPathComponent.hasPrefix("ggml-") && $0.pathExtension == "bin" }
        }
        return files.filter {
            var candidate = settings
            candidate.whisperModel = $0.path
            return (try? LocalWhisper.arguments(settings: candidate, language:.ukrainian)) != nil
        }
    }
}

struct KeyEditor: View {
    let label: String
    var exists: () -> Bool
    var save: (String) throws -> Void
    @PanelState private var text = ""
    @PanelState private var stored = false
    @PanelState private var problem = ""
    var body: some View {
        HStack {
            SecureField(stored ? "Збережено в Keychain" : label, text: $text)
            Button("Зберегти") { set(text) }.disabled(text.trimmed.isEmpty)
            if stored { Glyph("trash", "Видалити ключ") { set("") } }
        }.onAppear { if !CommandLine.arguments.contains("--interface-check") { stored = exists() } }
        if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
    }
    func set(_ value: String) {
        do { try save(value); text = ""; stored = exists(); problem = "" }
        catch { text = ""; problem = error.localizedDescription }
    }
}

struct SettingsView: View {
    @ObservedObject var model: Assistant
    let page: SettingsPage
    @PanelState private var whisperInfo = ""
    @PanelState private var ollamaInfo = ""
    @PanelState private var checking = false
    @PanelState private var models = [URL]()
    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing:6) {
                sectionBar([.audio,.project,.agents,.mcp])
                sectionBar([.window,.skills,.rules,.glossary])
            }
            if let role = model.catalogPanel, page == .audio, !model.isLocal {
                ModelBrowser(model:model,role:role).id(role.rawValue)
            } else {
            ScrollView {
                VStack(alignment:.leading,spacing: 12) {
                    if let section = GuidanceSection(rawValue:page.rawValue) {
                        GuidanceView(model:model,section:section).id(section.rawValue + (model.prefs.selected?.uuidString ?? ""))
                    } else if page == .audio { audio }
                    else if page == .window { WindowControls(model:model) }
                    else if page == .project {
                        ProjectChooser(model:model)
                        if let p = model.project {
                            Label(p.name,systemImage:"pin.fill").font(.headline)
                            project(p).id(p.id)
                        }
                    } else if page == .mcp {
                        LocalMCPControls(app:model,server:model.localMCP)
                        SourceControls(model:model).id(model.session)
                        if let p = model.project {
                            Label("Сервери проєкту · " + p.name,systemImage:"pin.fill").font(.headline)
                            CatalogView(model:model,project:p).id(p.id)
                        } else {
                            info("Для серверів задач Multica виберіть папку проєкту.")
                        }
                    } else if let p = model.project {
                        Label(p.name,systemImage:"pin.fill").font(.headline)
                        switch page {
                        case .agents:
                            HarnessSettings(app:model,p:p).id(p.id)
                            agents
                        default: EmptyView()
                        }
                    } else {
                        Text("Для цих налаштувань потрібна папка проєкту.")
                        ProjectChooser(model:model)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.bottom,14).padding(.horizontal,2)
            }.scrollIndicators(.visible).id(page)
            }
        }.padding(.horizontal,16)
    }
    func sectionBar(_ pages: [SettingsPage]) -> some View {
        HStack(spacing:4) {
            ForEach(pages,id:\.self) { entry in
                Button { model.configuration = entry } label: {
                    Text(entry.rawValue).font(.system(size:12,weight: page == entry ? .semibold : .regular))
                        .frame(maxWidth:.infinity).padding(.vertical,5)
                        .foregroundStyle(page == entry ? Color.lagoon : .primary)
                        .background(page == entry ? Color.lagoon.opacity(0.13) : Color.tintPanel,in:RoundedRectangle(cornerRadius:8))
                }.buttonStyle(.plain)
            }
        }
    }
    func info(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
    @ViewBuilder var audio: some View {
        Picker("Обробка", selection: Binding(get:{ model.prefs.mode },set:model.setMode)) {
            Text("Онлайн").tag(ProcessingMode.online)
            Text("Лише на Mac").tag(ProcessingMode.local)
        }.pickerStyle(.segmented).disabled(model.locked)
        if model.isLocal {
            info("Whisper і Ollama на Mac. Веб, MCP, хмарні моделі та CLI-агенти вимкнені.")
        } else {
            info("Голос надходить до OpenRouter. Текст обробляє обраний CLI-агент, який може використовувати хмару.")
        }
        Picker("Мова підказок",selection:Binding(get:{model.prefs.hintLanguage ?? .uk},set:{model.prefs.hintLanguage = $0})) {
            ForEach(HintLanguage.allCases,id: \.self) { lang in Text(lang.title).tag(lang) }
        }
        Toggle("Перекладати підказки автоматично",isOn:Binding(get:{model.prefs.translateHints ?? false},set:{model.prefs.translateHints = $0}))
        info("Підказка — уривок із джерела за темою розмови. Перекладайте її окремо або автоматично. Для автоматичного перекладу потрібні мовні пакети macOS.")
        Group {
            Picker("Мова відповідей", selection:$model.prefs.language) {
                Text("Українська").tag(AnswerLanguage.ukrainian)
                Text("Simple English · STE").tag(AnswerLanguage.english)
            }
            Stepper("Речень у відповіді · до \(model.prefs.answerSentences)",value:Binding(
                get:{model.prefs.answerSentences},set:{model.prefs.sentenceLimit=$0}),in:1...5)
            Picker("Підказки",selection:$model.prefs.hints) {
                ForEach(HintLevel.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            SourceChooser(model:model,settings:true)
            if model.prefs.includeSystem { info("Кожен потік розпізнається окремо. Для браузера враховується звук усіх його вкладок. Перед зустріччю отримайте згоду учасників.") }
            Divider()
            DialogueSettings(app:model)
            Divider()
            if model.isLocal { localSetup }
            else {
                RouterSelection(model:model)
                KeyEditor(label:"Ключ OpenRouter",exists:{ model.voice.hasAPIKey },save:model.voice.setAPIKey)
                info("Озвучення вмикається на запит. Перевірте підтримку потрібної мови й тариф провайдера.")
            }
        }.disabled(model.active || model.busy || model.locked)
    }
    @ViewBuilder var localSetup: some View {
        Text("Whisper · розпізнавання").font(.headline)
        TextField("Шлях до whisper-cli",text:$model.prefs.audio.whisperPath)
        TextField("Шлях до ggml-*.bin",text:$model.prefs.audio.whisperModel)
        let actual=LocalModels.effective(model.prefs.audio.whisperModel,language:model.prefs.language)
        if actual != model.prefs.audio.whisperModel {info("Автоматично · "+URL(fileURLWithPath:actual).lastPathComponent)}
        HStack {
            if let small=LocalModels.small {Button("Small · точніше"){model.prefs.audio.whisperModel=small.path}}
            if let tiny=LocalModels.tiny {Button("Tiny · швидше"){model.prefs.audio.whisperModel=tiny.path}}
        }
        HStack {
            Button("Вибрати файл…") {
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = false
                panel.showsHiddenFiles = true
                if panel.runModal() == .OK, let path = panel.url?.path { model.prefs.audio.whisperModel = path }
            }
            Button("Знайти моделі") {
                models = LocalModels.matches(model.prefs.audio)
                whisperInfo = models.isEmpty ? "Сумісних файлів немає. Перевірте whisper-cli та шлях до моделі." : "Знайдено моделей · \(models.count)"
            }
        }
        ForEach(models,id:\.self) { url in
            Button(url.lastPathComponent + " · " + url.deletingLastPathComponent().lastPathComponent) {
                model.prefs.audio.whisperModel = url.path
            }.help(url.path).buttonStyle(.link)
        }
        if !whisperInfo.isEmpty { info(whisperInfo) }
        Text("Ollama · відповіді").font(.headline)
        LocalModelSelector(model:model)
        Button(checking ? "Перевіряю…" : "Перевірити Whisper і Ollama") { verifyLocal() }.disabled(checking)
        if !ollamaInfo.isEmpty { info(ollamaInfo) }
        info("Установіть Ollama для Mac. Завантажте модель один раз у мережі, потім запустіть сервер без хмари. Якщо Ollama вже запущена, спершу закрийте її.")
        Text("ollama pull qwen3:4b\nOLLAMA_NO_CLOUD=1 ollama serve")
            .font(.system(.caption,design:.monospaced)).textSelection(.enabled)
        info("Для іншої локальної моделі вкажіть її ім’я вище. Локальний пошук працює і без Ollama.")
            .onChange(of:model.prefs.audio) { _,_ in whisperInfo = ""; ollamaInfo = "" }
    }
    func verifyLocal() {
        let settings = model.prefs.audio
        do {
            try model.voice.checkWhisper(settings: settings)
            whisperInfo = "Whisper · знайдено CLI й багатомовну модель."
        } catch { whisperInfo = error.localizedDescription }
        checking = true
        ollamaInfo = ""
        Task {
            defer { checking = false }
            do {
                try await model.voice.checkOllama(settings: settings)
                if settings == model.prefs.audio { ollamaInfo = "Ollama · \(settings.ollamaModel) доступна локально." }
            } catch {
                if settings == model.prefs.audio { ollamaInfo = error.localizedDescription }
            }
        }
    }
    @ViewBuilder func project(_ p: Project) -> some View {
        Group {
            info(p.path).textSelection(.enabled)
            if let app = p.appID {
                Button("Відв’язати \(app)") { model.editProject { $0.appID = nil } }
            } else if let app = model.lastActiveApp {
                Button("Пропонувати для \(app)") { model.editProject { $0.appID = app } }
            }
            info("Поява пов’язаної програми лише пропонує перемикання. Зміна джерел очищає поточний чат.")
            Divider()
            Toggle("Вихідний код",isOn:model.projectBinding(\.sources.code,fallback:true)).overlayCheck(model,"source-code")
            Toggle("Документація",isOn:model.projectBinding(\.sources.documents,fallback:true)).overlayCheck(model,"source-docs")
            Toggle("Семантичний пошук за наявності моделі",isOn:Binding(
                get:{p.sources.semantic},set:{value in model.editProject{$0.sources.semantic=value}}))
            Toggle("Пов’язані слова зі словника в пошуку на Mac",isOn:Binding(
                get:{p.sources.relatedGlossary ?? true},set:{value in model.editProject{$0.sources.relatedGlossary=value}}))
            Stepper("Варіантів пошуку з агентом · до \(p.sources.rewriteCount)",value:Binding(
                get:{p.sources.rewriteCount},set:{value in model.editProject{$0.sources.rewriteLimit=value}}),in:1...4)
            ConfluenceSource(model:model,project:p)
            if model.isLocal { info("Онлайн-джерела недоступні в режимі «Лише на Mac».") }
            Group {
                Toggle("Веб · дозволені публічні фрази",isOn:model.projectBinding(\.sources.web,fallback:false))
                if p.sources.web { PublicSearchSettings(model:model,project:p).id(p.id) }
                Toggle("GitHub · читати PR",isOn:model.projectBinding(\.sources.github,fallback:false))
                if p.sources.github { TextField("owner/repo",text:model.projectBinding(\.sources.repository,fallback:"")) }
                Toggle("Jira",isOn:model.projectBinding(\.sources.jira,fallback:false))
                info("Atlassian доступний через перевірені локальні скрипти проєкту.")
                Toggle("Додавати уривки джерел до онлайн-відповідей",isOn:model.projectBinding(\.shareSnippets,fallback:false))
                info("Може передати вміст проєкту обраному CLI-агенту або OpenRouter для голосового запиту. Вимкнено за замовчуванням.")
            }.disabled(model.isLocal)
        }.disabled(model.sourceWait != nil)
    }
    @ViewBuilder var agents: some View {
        Picker("Текстовий чат",selection:model.projectBinding(\.agent,fallback:.codex)) {
            ForEach(LocalAgent.allCases.filter(\.supportsAssistant)) { agent in Text(agent.title).tag(agent) }
        }.disabled(model.locked || model.isLocal)
        ForEach(LocalAgent.allCases) { agent in
            HStack {
                Image(systemName:agent.isInstalled ? "checkmark.circle.fill" : "questionmark.circle").foregroundStyle(agent.isInstalled ? Color.lagoon : .secondary)
                Text(agent.title)
                Spacer()
                Text(agent.isInstalled ? (agent.supportsAssistant ? "Чат і задачі" : "Лише задачі") : "Не знайдено").foregroundStyle(.secondary)
            }
        }
        info("CLI працює на цьому Mac, але обробка може бути хмарною. У чаті інструменти запису й оболонка вимкнені.")
        Divider()
        Toggle("Обирати виконавця вручну",isOn:model.projectBinding(\.manualWorker,fallback:false)).disabled(model.locked)
        info("Без цієї опції застосунок пропонує виконавця. Запуск завжди потребує підтвердження.")
        ACPSettingsView(model:model)
        Text("Cursor · ключ для ізольованого запуску").font(.headline)
        KeyEditor(label:"CURSOR_API_KEY",exists:{AgentService.hasCursorKey},save:AgentService.setCursorKey).disabled(model.isLocal || model.locked)
    }
}
