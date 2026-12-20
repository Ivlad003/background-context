import AppKit
import SwiftUI

extension Assistant {
    func setPhrases(_ items: [PublicPhrase], for id: UUID) {
        guard !protectReview(), !locked, !busy, !active, let p = project, id == p.id else { return }
        clearSession()
        editProject { $0.sources.publicPhrases = items }
        resumePolling()
    }
    func selectConfluence(_ choice: ConfluenceChoice) {
        guard !protectReview() else {return}
        guard !locked, let p = project else { return }
        guard choice != .snapshot || SFCCSnapshot.accepts(p.url) else {
            notice = "Копія доступна тільки для підтвердженого кореня SFCC."; return
        }
        guard choice != .live || !isLocal else { return }
        clearSession()
        editProject {
            $0.sources.snapshot = choice == .snapshot
            $0.sources.confluence = choice == .live
        }
        resumePolling()
    }

    func publicLookup(_ query: String, projectID: UUID, confirmed: Bool, glossaryConfirmed: Bool) {
        guard !locked, !busy, !isLocal, let p = project, p.sources.web, confirmed, p.id == projectID else { return }
        let terms = effectiveGuidance.terms
        do { try PublicSearch.validateManual(query,root:p.url) }
        catch { notice = error.localizedDescription; return }
        guard glossaryConfirmed || !PublicSearch.overlapsGlossary(query,terms:terms) else {
            notice = "Фраза збігається зі словником. Перегляньте її перед надсиланням."; return
        }
        let mode = prefs.mode
        let token = session
        page = .chat
        busy = true
        notice = ""
        configuration = nil
        add(Exchange(text:"Публічний пошук · " + query,mine:true))
        ask = Task {
            defer { if !Task.isCancelled { self.busy = false } }
            do {
                let found = try await PublicSearch.manual(query,mode:mode,settings:p.sources,terms:terms,
                    confirmed:confirmed,root:p.url,glossaryConfirmed:glossaryConfirmed)
                guard !Task.isCancelled, self.session == token else { return }
                self.add(Exchange(text:found.first?.detail ?? "За цією фразою джерел не знайдено.",hits:Array(found.prefix(6))))
            } catch {
                if !Task.isCancelled, self.session == token { self.notice = error.localizedDescription }
            }
        }
    }
}

enum ConfluenceChoice: String, CaseIterable {
    case off = "Вимкнено", live = "Онлайн · за ID", snapshot = "Копія SFCC · за змістом"
}

struct ConfluenceSource: View {
    @ObservedObject var model: Assistant
    let project: Project
    var body: some View {
        let eligible = SFCCSnapshot.accepts(project.url)
        let current: ConfluenceChoice = project.sources.confluence ? .live : project.sources.useSnapshot ? .snapshot : .off
        Picker("Confluence",selection:Binding(get:{ current },set:model.selectConfluence)) {
            ForEach(ConfluenceChoice.allCases,id:\.self) { item in
                Text(item.rawValue).tag(item).disabled((item == .snapshot && !eligible) || (item == .live && model.isLocal))
            }
        }
        if eligible || current == .snapshot {
            Text("Оберіть копію, щоб дозволити читання локального індексу Confluence. Результати містять дату синхронізації. Копії старші за \(SFCCSnapshot.maxAgeHours) год не використовуються. Копія не перевіряє поточних прав на сервері.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if current == .snapshot {
                Label("Фрагменти копії видно лише в панелі. Вони не додаються до запитів моделей.",systemImage:"lock")
                    .font(.caption).fixedSize(horizontal:false,vertical:true)
            }
        } else {
            Text("Копія за змістом доступна лише для закріпленої папки SFCC.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct Approval: Identifiable {
    let id = UUID()
    let query: String
    let overlaps: Bool
    let project: UUID
}

struct ManualPublicQuery: View {
    @ObservedObject var model: Assistant
    let project: Project
    @PanelState private var query = ""
    @PanelState private var approval: Approval?
    @PanelState private var glossaryOK = false
    @PanelState private var issue = ""
    private var overlaps: Bool { PublicSearch.overlapsGlossary(query.trimmed,terms:model.effectiveGuidance.terms) }

    var body: some View {
        VStack(alignment:.leading, spacing:10) {
            Label("Публічний пошук",systemImage:"globe").font(.headline)
            Text("Введіть окрему загальну фразу. Зовнішні джерела отримають тільки цей текст. Не додавайте назв проєктів, коду чи даних розмови.")
                .fixedSize(horizontal:false,vertical:true).font(.callout).foregroundStyle(.secondary)
            TextField("Наприклад, CSS container queries",text:$query,axis:.vertical)
                .lineLimit(1...3).onChange(of:query) { _,_ in glossaryOK = false; issue = "" }
            if overlaps {
                Toggle("Є збіг зі словником. Підтверджую, що ця фраза публічна.",isOn:$glossaryOK)
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange).font(.caption).fixedSize(horizontal:false,vertical:true) }
            Button("Переглянути перед надсиланням…") {
                do {
                    try PublicSearch.validateManual(query.trimmed,root:project.url)
                    approval = Approval(query:query.trimmed,overlaps:overlaps,project:project.id)
                } catch { issue = error.localizedDescription }
            }.disabled(query.trimmed.isEmpty || model.isLocal || model.busy || model.locked || !project.sources.web || (overlaps && !glossaryOK))
        }
        .alert("Надіслати цю публічну фразу?",isPresented:Binding(get:{ approval != nil },set:{ if !$0 { approval = nil } }),presenting:approval) { approved in
            Button("Надіслати один раз") {
                model.publicLookup(approved.query,projectID:approved.project,confirmed:true,glossaryConfirmed:approved.overlaps && glossaryOK)
                query = ""
            }
            Button("Скасувати",role:.cancel) {}
        } message: { value in
            Text("Stack Overflow та документація MDN або MCP\n\n«" + value.query + "»\n\nЦе не додасть фразу до автоматичного пошуку.")
        }
    }
}

struct PublicSearchSettings: View {
    @ObservedObject var model: Assistant
    let project: Project
    @PanelState private var editing: PublicPhrase?
    @PanelState private var confirm: PublicPhrase?
    @PanelState private var warning = ""
    @PanelState private var open = false
    var body: some View {
        DisclosureGroup("Дозволені публічні фрази",isExpanded:$open) {
            VStack(alignment:.leading,spacing:9) {
                Text("Ліва фраза шукається на Mac. Назовні надходить лише заздалегідь схвалений текст після стрілки. Нові умови можуть бути частиною довшої репліки.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if let item = Binding($editing) {
                    TextField("Локальна умова",text:item.trigger)
                    TextField("Незмінний публічний запит",text:item.query)
                    Toggle("Дозволити автоматичний пошук",isOn:item.enabled)
                    HStack {
                        Button("Скасувати") { editing = nil; warning = "" }
                        Button("Переглянути…") { review(item.wrappedValue) }
                    }
                } else {
                    Button("Додати фразу") { editing = PublicPhrase() }
                    ForEach(project.sources.effectivePhrases) { phrase in
                        HStack {
                            Toggle("Увімкнути",isOn:Binding(get:{phrase.enabled},set:{ enabled in
                                var copy = phrase
                                copy.enabled = enabled
                                if enabled { review(copy) } else { store(copy) }
                            })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                            VStack(alignment:.leading,spacing:3) {
                                Text(phrase.trigger).font(.callout).lineLimit(2)
                                Text("→ " + phrase.query).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Glyph("pencil","Змінити") { editing = phrase }
                            Glyph("trash","Видалити") {
                                model.setPhrases(project.sources.effectivePhrases.filter { $0.id != phrase.id },for:project.id)
                            }
                        }
                    }
                }
                if !warning.isEmpty { Text(warning).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true) }
            }.padding(.vertical,8)
        }.disabled(model.busy || model.active || model.locked)
        .alert("Зберегти публічну фразу?",isPresented:Binding(get:{ confirm != nil },set:{ if !$0 { confirm = nil } }),presenting:confirm) { phrase in
            Button(phrase.enabled ? "Дозволити" : "Зберегти вимкненою") { store(phrase) }
            Button("Скасувати",role:.cancel) {}
        } message:{ phrase in
            Text("Умова на Mac\n\(phrase.trigger)\n\nПублічний запит\n\(phrase.query)\n\n" + (phrase.enabled ? "Коли умова збігається, цей запит можна надсилати автоматично." : "Автоматичне надсилання вимкнене."))
        }
    }
    private func review(_ candidate: PublicPhrase) {
        var phrase = candidate
        phrase.trigger = candidate.trigger.trimmed
        phrase.query = candidate.query.trimmed
        do {
            try PublicSearch.validate(phrase,terms:model.effectiveGuidance.terms,root:project.url)
            guard !project.sources.effectivePhrases.contains(where: { $0.id != phrase.id && $0.trigger.lowercased() == phrase.trigger.lowercased() }) else {
                throw UIError("Така локальна умова вже є у списку.")
            }
            warning = ""
            confirm = phrase
        } catch { warning = error.localizedDescription }
    }
    private func store(_ phrase: PublicPhrase) {
        var list = project.sources.effectivePhrases
        if let index = list.firstIndex(where:{ $0.id == phrase.id }) { list[index] = phrase }
        else { list.append(phrase) }
        model.setPhrases(list,for:project.id)
        warning = ""; editing = nil
    }
}
