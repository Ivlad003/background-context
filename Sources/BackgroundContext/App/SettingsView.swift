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
                .accessibilityLabel(label).help(stored ? "Ключ уже збережено. Введіть новий, щоб замінити його." : "Уведіть ключ для збереження у В’язці ключів macOS.")
            Button("Зберегти") { set(text) }.disabled(text.trimmed.isEmpty)
                .accessibilityLabel("Зберегти · \(label)").help(text.trimmed.isEmpty ? "Спочатку введіть ключ." : "Зберегти значення у В’язці ключів macOS.")
            if stored { Glyph("trash", "Видалити з В’язки ключів · \(label)") { set("") } }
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
                    } else if page == .agents {
                        QuickAgents(model:model)
                        if let p=model.project {
                            agents
                            HarnessSettings(app:model,p:p).id(p.id)
                        } else {ProjectChooser(model:model)}
                    } else {
                        Text("Для цих налаштувань потрібна папка проєкту.")
                        ProjectChooser(model:model)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.bottom,14).padding(.horizontal,2)
            }.scrollIndicators(.visible).id(page)
            }
            UpdateControls(service:model.updates,model:model)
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
                    .accessibilityLabel("Налаштування · \(entry.rawValue)").panelTip(page == entry ? "Цей розділ уже відкрито." : "Відкрити налаштування «\(entry.rawValue)».").overlayCheck(model,"settings-"+entry.rawValue)
            }
        }
    }
    func info(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
    @ViewBuilder var audio: some View {
        Picker("Обробка", selection: Binding(get:{ model.prefs.mode },set:model.setMode)) {
            Text("Онлайн").tag(ProcessingMode.online)
            Text("Лише на Mac").tag(ProcessingMode.local)
        }.pickerStyle(.segmented).disabled(model.locked)
            .help(model.locked ? "Дочекайтеся завершення поточної дії." : "Вибрати обробку онлайн або повністю на Mac. Зміна режиму очистить поточну розмову.")
        if model.isLocal {
            info("Whisper і Ollama на Mac. Веб, MCP, хмарні моделі та CLI-агенти вимкнені.")
        } else {
            info("Голос надходить до OpenRouter. Текст обробляє обраний CLI-агент, який може використовувати хмару.")
        }
        Picker("Мова підказок",selection:Binding(get:{model.prefs.hintLanguage ?? .uk},set:{model.prefs.hintLanguage = $0})) {
            ForEach(HintLanguage.allCases,id: \.self) { lang in Text(lang.title).tag(lang) }
        }
            .help("Вибрати мову перекладу підказок з джерел.")
        Toggle("Перекладати підказки автоматично",isOn:Binding(get:{model.prefs.translateHints ?? false},set:{model.prefs.translateHints = $0}))
            .help("Автоматично перекладати підказки за допомогою встановлених мовних пакетів macOS.")
        info("Підказка — уривок із нотаток і документів у відповідь на запитання в розмові. «Частіше» реагує й на твердження. Для автоматичного перекладу потрібні мовні пакети macOS.")
        Group {
            Picker("Мова відповідей", selection:$model.prefs.language) {
                Text("Українська").tag(AnswerLanguage.ukrainian)
                Text("Simple English · STE").tag(AnswerLanguage.english)
            }
                .help("Вибрати українську або просту англійську для відповідей.")
            Stepper("Речень у відповіді · до \(model.prefs.answerSentences)",value:Binding(
                get:{model.prefs.answerSentences},set:{model.prefs.sentenceLimit=$0}),in:1...5)
                    .help("Попросити модель відповідати щонайбільше вибраною кількістю речень.")
            Picker("Підказки",selection:$model.prefs.hints) {
                ForEach(HintLevel.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
                .help("«Важливе» — на запитання й названі задачі. «Частіше» — також на твердження. «На запит» — без автоматичних підказок.")
            SourceChooser(model:model,settings:true)
            if model.microphoneOff { info("Мікрофон вимкнено. Для голосового діалогу ввімкніть його в джерелах.") }
            else if model.prefs.includeSystem { info("Кожен потік розпізнається окремо. Для браузера враховується звук усіх його вкладок. Перед зустріччю отримайте згоду учасників.") }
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
            .accessibilityLabel("Шлях до програми Whisper").help("Укажіть шлях до виконуваного файла whisper-cli на цьому Mac.")
        TextField("Шлях до ggml-*.bin",text:$model.prefs.audio.whisperModel)
            .accessibilityLabel("Файл моделі Whisper").help("Укажіть шлях до локальної багатомовної моделі Whisper у форматі GGML.")
        let actual=LocalModels.effective(model.prefs.audio.whisperModel,language:model.prefs.language)
        if actual != model.prefs.audio.whisperModel {info("Автоматично · "+URL(fileURLWithPath:actual).lastPathComponent)}
        HStack {
            if let small=LocalModels.small {Button("Small · точніше"){model.prefs.audio.whisperModel=small.path}.accessibilityLabel("Модель Whisper Small").help("Вибрати вбудовану модель Small для точнішого розпізнавання.") }
            if let tiny=LocalModels.tiny {Button("Tiny · швидше"){model.prefs.audio.whisperModel=tiny.path}.accessibilityLabel("Модель Whisper Tiny").help("Вибрати компактну модель Tiny для швидшого розпізнавання.") }
        }
        HStack {
            Button("Вибрати файл…") {
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = false
                panel.showsHiddenFiles = true
                if panel.runModal() == .OK, let path = panel.url?.path { model.prefs.audio.whisperModel = path }
            }
                .accessibilityLabel("Вибрати модель Whisper із файлу").help("Вибрати локальний файл багатомовної моделі GGML.")
            Button("Знайти моделі") {
                models = LocalModels.matches(model.prefs.audio)
                whisperInfo = models.isEmpty ? "Сумісних файлів немає. Перевірте whisper-cli та шлях до моделі." : "Знайдено моделей · \(models.count)"
            }
                .accessibilityLabel("Знайти локальні моделі Whisper").help("Перевірити типові папки на Mac без завантаження з мережі.")
        }
        ForEach(models,id:\.self) { url in
            Button(url.lastPathComponent + " · " + url.deletingLastPathComponent().lastPathComponent) {
                model.prefs.audio.whisperModel = url.path
            }.accessibilityLabel("Вибрати модель \(url.lastPathComponent)").help("Вибрати модель · " + url.path).buttonStyle(.link)
        }
        if !whisperInfo.isEmpty { info(whisperInfo) }
        Text("Ollama · відповіді").font(.headline)
        LocalModelSelector(model:model)
        Button(checking ? "Перевіряю…" : "Перевірити Whisper і Ollama") { verifyLocal() }.disabled(checking)
            .help(checking ? "Триває перевірка локальних моделей." : "Перевірити файл Whisper, доступність Ollama й наявність вибраної моделі.")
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
                    .help("Більше не пропонувати цю папку під час роботи в пов’язаній програмі.")
            } else if let app = model.lastActiveApp {
                Button("Пропонувати для \(app)") { model.editProject { $0.appID = app } }
                    .help("Пропонувати цей проєкт при переході в програму. Ви підтверджуєте кожне перемикання.")
            }
            info("Поява пов’язаної програми лише пропонує перемикання. Зміна джерел очищає поточний чат.")
            Divider()
            Toggle("Вихідний код",isOn:model.projectBinding(\.sources.code,fallback:true)).overlayCheck(model,"source-code")
                .help("Шукати у вихідних файлах проєкту. Зміна джерела очистить поточний чат.")
            Toggle("Документація",isOn:model.projectBinding(\.sources.documents,fallback:true)).overlayCheck(model,"source-docs")
                .help("Шукати в документації проєкту. Зміна джерела очистить поточний чат.")
            Toggle("Семантичний пошук за наявності моделі",isOn:Binding(
                get:{p.sources.semantic},set:{value in model.editProject{$0.sources.semantic=value}}))
                    .help("Доповнити точні збіги пошуком за змістом, якщо доступна локальна модель.")
            Toggle("Пов’язані слова зі словника в пошуку на Mac",isOn:Binding(
                get:{p.sources.relatedGlossary ?? true},set:{value in model.editProject{$0.sources.relatedGlossary=value}}))
                    .help("Розширювати пошук на Mac пов’язаними поняттями з увімкнених термінів.")
            Stepper("Варіантів пошуку з агентом · до \(p.sources.rewriteCount)",value:Binding(
                get:{p.sources.rewriteCount},set:{value in model.editProject{$0.sources.rewriteLimit=value}}),in:1...4)
                    .help("Обмежити кількість варіантів запиту, які агент може запропонувати для локального пошуку.")
            ConfluenceSource(model:model,project:p)
            if model.isLocal { info("Онлайн-джерела недоступні в режимі «Лише на Mac».") }
            Group {
                Toggle("Веб · дозволені публічні фрази",isOn:model.projectBinding(\.sources.web,fallback:false))
                    .help(model.isLocal ? "Вебпошук доступний онлайн." : "Дозволити пошук лише за погодженими публічними фразами.")
                if p.sources.web { PublicSearchSettings(model:model,project:p).id(p.id) }
                Toggle("GitHub · читати PR",isOn:model.projectBinding(\.sources.github,fallback:false))
                    .help(model.isLocal ? "GitHub доступний онлайн." : "Дозволити читання запитів на зміни у вказаному репозиторії.")
                if p.sources.github { TextField("owner/repo",text:model.projectBinding(\.sources.repository,fallback:"")).accessibilityLabel("Репозиторій GitHub").help("Уведіть власника й назву через косу риску, наприклад org/repo.") }
                Toggle("Jira",isOn:model.projectBinding(\.sources.jira,fallback:false))
                    .help(model.isLocal ? "Jira доступна онлайн." : "Читати задачі через дозволений локальний скрипт проєкту.")
                info("Atlassian доступний через перевірені локальні скрипти проєкту.")
                Toggle("Додавати уривки джерел до онлайн-відповідей",isOn:model.projectBinding(\.shareSnippets,fallback:false))
                    .help(model.isLocal ? "У локальному режимі уривки залишаються на Mac." : "Дозволити передачу уривків проєкту агенту або OpenRouter. Для вкладень потрібна окрема згода.")
                info("Може передати вміст проєкту обраному CLI-агенту або OpenRouter для голосового запиту. Вимкнено за замовчуванням.")
            }.disabled(model.isLocal)
        }.disabled(model.sourceWait != nil)
    }
    @ViewBuilder var agents: some View {
        Toggle("Обирати виконавця вручну",isOn:model.projectBinding(\.manualWorker,fallback:false)).disabled(model.locked)
            .help(model.locked ? "Дочекайтеся завершення поточної дії." : "Вимкнути автоматичні рекомендації виконавця для цього проєкту.")
        info("Без цієї опції застосунок пропонує виконавця. Запуск завжди потребує підтвердження.")
        ACPSettingsView(model:model)
    }
}
