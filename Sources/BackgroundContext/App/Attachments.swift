import SwiftUI
import UniformTypeIdentifiers

enum ContextPrompt: String, Identifiable {
    case url = "Додати посилання", paste = "Вставити текст"
    var id: String { rawValue }
}

extension Assistant {
    var allContext: [ContextItem] {
        (project?.pinnedContext ?? []) + (project?.webhookMaterials.map(ContextItem.webhook) ?? []) + conversationItems
    }
    var hasSearchSources: Bool { project != nil || !allContext.isEmpty || !transcript.isEmpty || !windowHistory.isEmpty }
    func addContext(_ item: ContextItem) {
        guard !locked, !busy else { return }
        guard allContext.count < 20 else { notice = "Можна додати до 20 джерел."; return }
        guard !allContext.contains(where: { $0.id == item.id || (!item.location.isEmpty && $0.location == item.location) }) else {
            notice = "Таке джерело вже додано."; return
        }
        conversationItems.append(item)
        notice = ""
        page = .chat
    }
    func resetMaterials() {
        hint?.cancel()
        let old = attachments
        attachments = AttachmentReader()
        Task { await old.reset() }
        directHistory = ""; threadText = ""
        sharedItems.removeAll()
    }
    func removeItem(_ item: ContextItem) {
        guard !locked, !busy else { return }
        if let index = project?.webhookInboxes?.firstIndex(where: { $0.materials.contains { $0.id == item.id } }) {
            let before = prefs
            editProject { $0.webhookInboxes?[index].materials.removeAll { $0.id == item.id } }
            guard storageOK else {
                prefs = before
                notice = "Не вдалося зберегти видалення вкладення Zapier."
                return
            }
        }
        if project?.pinnedContext?.contains(where:{ $0.id == item.id }) == true {
            editProject { $0.pinnedContext?.removeAll { $0.id == item.id } }
        }
        conversationItems.removeAll { $0.id == item.id }
        resetMaterials()
        messages.removeAll { exchange in exchange.hits.contains { $0.contextID == item.id } }
    }
    func pinContext(_ item: ContextItem) {
        guard project != nil, !locked, !busy, item.kind != .text else { return }
        if conversationItems.contains(where:{ $0.id == item.id }) {
            editProject { p in p.pinnedContext = (p.pinnedContext ?? []) + [item] }
            conversationItems.removeAll { $0.id == item.id }
        } else if project?.pinnedContext?.contains(where:{ $0.id == item.id }) == true {
            editProject { $0.pinnedContext?.removeAll { $0.id == item.id } }
            conversationItems.append(item)
        }
    }
    func chooseContext(folder: Bool) { presentPicker(folder ? .attachment : .document) }
    func loadFiles(_ files: [URL]) {
        guard !locked, !busy, !loadingFiles else { return }
        let id = session
        let remaining = 20 - allContext.count
        guard remaining > 0 else { notice = "Можна додати до 20 джерел."; return }
        loadingFiles = true
        loadingTask = Task {
            defer { if session == id { loadingFiles = false } }
            var issues = [String]()
            for url in files.prefix(remaining) where url.isFileURL {
                guard session == id, !Task.isCancelled else { return }
                do {
                    let attachment = try await Task.detached(priority:.userInitiated) { try ContextItem.file(url) }.value
                    guard session == id, !Task.isCancelled else { return }
                    addContext(attachment)
                } catch { issues.append(error.localizedDescription) }
            }
            if session == id, let issue = issues.first { notice = issue }
        }
    }
    func allowItem(_ item: ContextItem) {
        guard !isLocal, !busy, !locked, item.kind != .link, allContext.contains(where:{ $0.id == item.id }) else { return }
        sharedItems.insert(item.id)
    }
    func providerSources(_ hits:[SourceHit], mode: ProcessingMode, share:Bool) -> [SourceHit] {
        let allowed = hits.map { hit in
            if hit.memoryID != nil { return mode == .local }
            if hit.live == .window { return mode == .local || shareWindowText }
            if hit.live == .transcript { return true }
            return !hit.displayOnly && (hit.contextID.map { id in
                allContext.contains { $0.id == id && $0.kind != .link } && (mode == .local || sharedItems.contains(id))
            } ?? (mode == .local || share))
        }
        guard allowed.contains(true) else { return [] }
        return zip(hits,allowed).map { hit,permitted in
            permitted ? hit : SourceHit(title:"Local reference withheld",detail:"",location:"",score:0)
        }
    }
    func mayReveal(_ hit:SourceHit) -> Bool {
        guard hit.location.hasPrefix("/"), let id = hit.contextID,
              let item = allContext.first(where: { $0.id == id && ($0.kind == .file || $0.kind == .folder) }) else { return false }
        let path = URL(fileURLWithPath:hit.location).standardizedFileURL.resolvingSymlinksInPath().path
        let approved = URL(fileURLWithPath:item.location).standardizedFileURL.resolvingSymlinksInPath().path
        return path == approved || (item.kind == .folder && path.hasPrefix(approved + "/"))
    }
}

struct AddContextButton: View {
    @ObservedObject var model: Assistant
    @PanelState private var prompt: ContextPrompt?
    var body: some View {
        Menu {
            Button { model.configuration = .mcp } label: { Label("Figma та PLAUD…",systemImage:"square.stack.3d.up") }
                .help("Відкрити джерела MCP для макетів Figma та записів PLAUD.")
            Button { model.chooseContext(folder:false) } label: { Label("Додати документ / специфікацію…",systemImage:"doc.badge.plus") }
                .help("Додати до цієї розмови текстовий документ, Markdown або PDF з текстовим шаром.")
            Button { model.chooseContext(folder:true) } label: { Label("Папку до розмови…",systemImage:"folder") }
                .help("Шукати в документах папки під час цієї розмови. Вибраний проєкт залишиться без змін.")
            Button { prompt = .url } label: { Label("Посилання…",systemImage:"link") }
                .help("Зберегти HTTPS-адресу як посилання без завантаження сторінки.")
            Button { prompt = .paste } label: { Label("Вставити текст…",systemImage:"text.quote") }
                .help("Додати текст для локального пошуку в поточній розмові.")
            Divider()
            Button { model.pickFolder() } label: { Label("Закріпити папку проєкту…",systemImage:"pin") }
                .help("Вибрати постійну папку з окремими джерелами, задачами й нотатками.")
        } label: {
            Image(systemName:"plus.circle.fill").imageScale(.large)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width:32,height:32)
        .overlay {
            Image(systemName:"plus").font(.system(size:16,weight:.semibold)).foregroundStyle(Color.lagoon)
                .frame(width:31,height:31).background(Color.paper,in:Circle()).background(Color.lagoon.opacity(0.16),in:Circle())
                .overlay(Circle().strokeBorder(Color.lagoon.opacity(0.4))).allowsHitTesting(false)
        }
        .disabled(model.loadingFiles || model.busy || model.locked)
        .accessibilityLabel("Додати контекст").help(model.loadingFiles ? "Дочекайтеся додавання файлів." : model.busy || model.locked ? "Дочекайтеся завершення поточної дії." : "Додати документ, папку, посилання чи текст або вибрати проєкт.")
        .popover(item:$prompt) { type in ContextEntry(model:model,kind:type) }
    }
}

private struct ContextEntry: View {
    @ObservedObject var model: Assistant
    let kind: ContextPrompt
    @Environment(\.dismiss) var dismiss
    @PanelState private var text = ""
    @PanelState private var warning = ""
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(kind.rawValue).font(.headline)
            if kind == .paste {
                TextEditor(text:$text).frame(height:120).border(.secondary.opacity(0.3))
                    .accessibilityLabel("Текст вкладення").help("Вставте текст без секретів. Він залишиться в пам’яті цієї розмови.")
            } else { TextField("https://…",text:$text).accessibilityLabel("Адреса посилання").help("Введіть HTTPS-адресу без пароля, параметрів і фрагмента.") }
            Text(kind == .paste ? "Текст залишається в пам’яті поточної розмови." : "Посилання додається як довідка. Сторінка не завантажується.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !warning.isEmpty { Text(warning).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button("Скасувати") { dismiss() }
                    .help("Закрити без додавання вкладення.")
                Spacer()
                Button("Додати") {
                    do {
                        let item = try kind == .paste ? ContextItem.text(text) : ContextItem.link(text.trimmed)
                        model.addContext(item)
                        dismiss()
                    } catch { warning = error.localizedDescription }
                }.disabled(text.trimmed.isEmpty)
                    .accessibilityLabel("Додати вкладення").help(text.trimmed.isEmpty ? "Спочатку заповніть поле." : "Перевірити й додати матеріал до розмови.")
            }
        }.padding(15).frame(width:315)
    }
}

struct AttachmentsBar: View {
    @ObservedObject var model: Assistant
    @PanelState private var authorize: ContextItem?
    @PanelState private var opening: ContextItem?
    var body: some View {
        if model.loadingFiles { ProgressView().controlSize(.small).accessibilityLabel("Додавання документів").help("Триває читання вибраних документів.") }
        if !model.allContext.isEmpty {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:6) {
                    ForEach(model.allContext) { item in chip(item) }
                }.padding(.vertical,2)
            }
            .alert("Дозволити передачу уривків?",isPresented:Binding(get:{authorize != nil},set:{ if !$0 { authorize = nil } }),presenting:authorize) { item in
                Button("Дозволити в цій розмові") { model.allowItem(item) }
                    .help("Дозволити надсилання коротких уривків для відповідей у поточній розмові.")
                Button("Скасувати",role:.cancel) {}
                    .help("Залишити вкладення приватним.")
            } message:{ item in
                Text("Короткі уривки з «\(item.title)» можуть бути передані обраному CLI-агенту або OpenRouter у відповідь на ваш запит. Фоновий пошук вкладень залишається локальним.")
            }
            .alert("Відкрити в браузері?",isPresented:Binding(get:{opening != nil},set:{ if !$0 { opening = nil } }),presenting:opening) { item in
                Button("Відкрити") {
                    if !model.isLocal, let url = URL(string:item.location), url.scheme == "https" { NSWorkspace.shared.open(url) }
                }
                    .help("Відкрити HTTPS-адресу у стандартному браузері.")
                Button("Скасувати",role:.cancel) {}
                    .help("Залишити посилання без переходу.")
            } message:{ item in Text(item.location) }
        }
    }
    func chip(_ item:ContextItem) -> some View {
        let fromInbox = model.project?.webhookMaterials.contains(where: { $0.id == item.id }) == true
        let pinned = fromInbox || model.project?.pinnedContext?.contains(where: { $0.id == item.id }) == true
        let shared = model.sharedItems.contains(item.id)
        return HStack(spacing:5) {
            Menu {
                Text(item.title)
                if item.kind == .link {
                    Button("Відкрити в браузері…") { opening = item }.disabled(model.isLocal)
                        .help(model.isLocal ? "Відкриття посилань доступне онлайн." : "Перевірити адресу перед відкриттям у браузері.")
                }
                if model.project != nil, item.kind != .text {
                    Button(pinned ? "Залишити лише в розмові" : "Закріпити в проєкті") { model.pinContext(item) }
                        .help(pinned ? "Прибрати прив’язку до проєкту й залишити матеріал у цьому чаті." : "Зберегти джерело для наступних розмов цього проєкту.")
                }
                if !model.isLocal && item.kind != .link {
                    Button(shared ? "Заборонити передачу" : "Дозволити уривки онлайн…") {
                        if shared { model.resetMaterials() } else { authorize = item }
                    }
                        .help(shared ? "Скасувати дозвіл на онлайн-передачу уривків усіх вкладень." : "Переглянути умови передачі уривків із цього вкладення.")
                }
                Button(fromInbox ? "Прибрати з проєкту" : "Прибрати") { model.removeItem(item) }
                    .help(fromInbox ? "Прибрати текст із проєкту. Повторна доставка не поверне його." : "Прибрати вкладення. Вихідний файл залишиться без змін.")
            } label: {
                Image(systemName:pinned ? "pin.fill" : item.kind == .link ? "link" : item.kind == .folder ? "folder" : "doc.text")
                Text(item.title).lineLimit(1).truncationMode(.middle).frame(maxWidth:120)
                if shared { Image(systemName:"network") }
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Дії з вкладенням · \(item.title)").help(model.busy || model.locked ? "Дочекайтеся завершення поточної дії." : item.title + (shared ? " · уривки дозволені онлайн" : " · лише на Mac") + ". Відкрити дії з вкладенням.")
            Button { model.removeItem(item) } label:{ Image(systemName:"xmark").font(.caption2) }
                .buttonStyle(.plain).accessibilityLabel("Прибрати " + item.title).overlayCheck(model,"remove-attachment-"+item.id.uuidString)
                    .help(model.busy || model.locked ? "Дочекайтеся завершення поточної дії." : pinned ? "Прибрати вкладення з проєкту." : "Прибрати вкладення з поточної розмови.")
        }.font(.caption).padding(.horizontal,9).padding(.vertical,5).background(Color.lagoon.opacity(0.09),in:Capsule())
            .disabled(model.busy || model.locked)
    }
}
