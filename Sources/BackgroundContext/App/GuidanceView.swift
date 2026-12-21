import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The live preferences are read-only here until the user confirms a preview.
struct GuidanceView: View {
    @ObservedObject var model: Assistant
    let section: GuidanceSection

    private enum Screen { case list, edit, review, remove, batch }
    private struct Row: Identifiable {
        let id: UUID
        let name: String
        let detail: String
        let enabled: Bool
    }

    @PanelState private var projectScope = false
    @PanelState private var screen = Screen.list
    @PanelState private var skill = SkillEntry()
    @PanelState private var rule = RuleEntry()
    @PanelState private var term = TermEntry()
    @PanelState private var pending = [TermEntry]()
    @PanelState private var skipped = 0
    @PanelState private var source = ""
    @PanelState private var search = ""
    @PanelState private var preview = false

    private var global: GuidanceProfile { model.prefs.guidance }
    private var local: GuidanceProfile { model.project?.guidance ?? GuidanceProfile() }
    private var base: GuidanceProfile { projectScope ? local : global }
    private var scope: String { projectScope ? model.project?.name ?? "Проєкт" : "Усі проєкти" }
    private var name: Binding<String> {
        switch section {
        case .skills: return $skill.name
        case .rules: return $rule.name
        case .glossary: return $term.name
        }
    }
    private var enabled: Binding<Bool> {
        switch section {
        case .skills: return $skill.enabled
        case .rules: return $rule.enabled
        case .glossary: return $term.enabled
        }
    }

    private func rows(_ profile: GuidanceProfile) -> [Row] {
        switch section {
        case .skills:
            return profile.skills.map { Row(id: $0.id, name: $0.name, detail: $0.description, enabled: $0.enabled) }
        case .rules:
            return profile.rules.map { Row(id: $0.id, name: $0.name, detail: $0.text, enabled: $0.enabled) }
        case .glossary:
            return profile.terms.map {
                let detail = [$0.ukrainian, $0.english, $0.explanation].filter { !$0.isEmpty }.joined(separator: " · ")
                return Row(id: $0.id, name: $0.name, detail: detail, enabled: $0.enabled)
            }
        }
    }

    private var otherNames: Set<String> {
        Set(rows(projectScope ? global : local).map { GuidanceProfile.key($0.name) })
    }
    private var proposed: GuidanceProfile {
        var profile = base
        switch section {
        case .skills: change(&profile.skills, entry: skill)
        case .rules: change(&profile.rules, entry: rule)
        case .glossary:
            if screen == .batch { profile.terms.append(contentsOf: pending) }
            else { change(&profile.terms, entry: term) }
        }
        return profile
    }
    private func change<Entry: Identifiable>(_ items: inout [Entry], entry: Entry) {
        if let index = items.firstIndex(where: { $0.id == entry.id }) {
            if screen == .remove { items.remove(at: index) }
            else { items[index] = entry }
        } else if screen != .remove { items.append(entry) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if screen == .list {
                list
            } else {
                HStack {
                    Button("Скасувати") { reset() }.buttonStyle(.link)
                        .help("Залишити наявні записи без змін і повернутися до переліку.")
                    Spacer()
                    Label(scope, systemImage: projectScope ? "pin.fill" : "globe").lineLimit(1)
                }.font(.callout)
                if !source.isEmpty { note("Джерело · " + source) }
                if screen == .edit { editor }
                else { review }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: section) { _, _ in reset() }
        .onChange(of: model.project?.id) { _, _ in projectScope = false; reset() }
    }

    @ViewBuilder private var list: some View {
        Picker("Область дії", selection: $projectScope) {
            Text("Глобально").tag(false)
            Text("Лише проєкт").tag(true).disabled(model.project == nil)
        }
        .pickerStyle(.segmented).labelsHidden().disabled(model.project == nil)
        .onChange(of: projectScope) { _, _ in search = "" }
            .accessibilityLabel("Область дії налаштувань").help(model.project == nil ? "Закріпіть папку для окремих налаштувань проєкту." : "Виберіть загальний рівень або поточний проєкт. Записи проєкту мають пріоритет.")
        if let project = model.project {
            Label(project.name, systemImage: "pin.fill").font(.callout).lineLimit(1)
            note("Проєктний запис із такою самою назвою замінює глобальний, навіть коли вимкнений.")
        } else {
            note("Закріпіть папку, щоб додати записи лише для неї.")
        }
        HStack(spacing: 6) {
            Button { reset(); screen = .edit } label: { Label("Додати", systemImage: "plus") }
                .accessibilityLabel("Додати запис · \(section.rawValue)").help("Створити новий запис на вибраному рівні.")
            Button(section == .glossary ? "Імпорт JSON…" : section == .skills ? "SKILL.md…" : "Імпорт .md…") { importFile() }
                .accessibilityLabel("Імпортувати з файлу · \(section.rawValue)").help(section == .glossary ? "Переглянути терміни з локального файлу JSON перед додаванням." : "Переглянути зміст Markdown перед додаванням. Команди з файлу не виконуються.")
            if section == .glossary {
                Button("Експорт…") { exportTerms() }
                    .disabled(base.terms.isEmpty)
                    .accessibilityLabel("Експортувати словник").help(base.terms.isEmpty ? "Спочатку додайте терміни на цьому рівні." : "Зберегти всі терміни вибраного рівня у файлі JSON.")
            }
        }.disabled(model.locked)
        DisclosureGroup("Що зараз діє", isExpanded: $preview) {
            if preview {
                GuidanceSample(profile: model.effectiveGuidance, preferred: nil)
                    .padding(.vertical, 6)
            }
        }
            .help("Переглянути активні записи з урахуванням пріоритету проєкту без запиту до моделі.")
        let entries = rows(base)
        let keys = otherNames
        let matches = entries.filter {
            search.trimmed.isEmpty || ($0.name + " " + $0.detail).localizedCaseInsensitiveContains(search.trimmed)
        }
        if entries.count > 5 || !search.isEmpty { TextField("Знайти за назвою або змістом", text: $search).accessibilityLabel("Пошук у записах").help("Шукати на вибраному рівні за назвою або змістом запису.") }
        if matches.isEmpty {
            note(entries.isEmpty ? "Тут ще немає записів. Додайте свій або імпортуйте з файлу." : "Збігів немає.")
        }
        LazyVStack(alignment: .leading, spacing: 7) {
            ForEach(matches) { row in
                rowView(row, masked: keys.contains(GuidanceProfile.key(row.name)))
            }
        }
    }

    private func rowView(_ row: Row, masked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Toggle("Увімкнути \(row.name)", isOn: Binding(get: { row.enabled }, set: { value in
                    open(row, screen: .review)
                    enabled.wrappedValue = value
                })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .accessibilityLabel("Застосовувати запис \(row.name)").help("Переглянути, як зміна вплине на запити, перед підтвердженням.")
                Text(verbatim: row.name).font(.headline).lineLimit(2)
                Spacer(minLength: 0)
                if !projectScope && !masked && model.project != nil {
                    Glyph("square.on.square", "Створити копію «\(row.name)» для цього проєкту") { open(row, screen: .edit, copy: true) }
                }
                Glyph("pencil", "Редагувати \(row.name)") { open(row, screen: .edit) }
                Glyph("trash", "Видалити \(row.name)") { open(row, screen: .remove) }
            }
            if !row.detail.isEmpty { Text(verbatim: row.detail).font(.callout).lineLimit(2) }
            HStack(spacing: 5) {
                Text(projectScope ? "Проєкт" : "Глобально")
                if masked {
                    Text(projectScope ? "· замінює глобальний" : "· замінено проєктом").foregroundStyle(.orange)
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(10).background(Color.tintPanel, in: RoundedRectangle(cornerRadius: 11))
        .disabled(model.locked)
    }

    private var issue: String? {
        let key = GuidanceProfile.key(name.wrappedValue)
        if key.isEmpty { return "Введіть назву." }
        let id: UUID
        switch section {
        case .skills:
            id = skill.id
            if skill.steps.trimmed.isEmpty { return "Додайте кроки навички." }
        case .rules:
            id = rule.id
            if rule.text.trimmed.isEmpty { return "Додайте текст правила." }
        case .glossary: id = term.id
        }
        if rows(base).contains(where: { $0.id != id && GuidanceProfile.key($0.name) == key }) {
            return "Така назва вже є на цьому рівні. Змініть її або відредагуйте наявний запис."
        }
        return nil
    }

    @ViewBuilder private var editor: some View {
        field(section == .glossary ? "Канонічна назва" : "Назва", name)
            .help(section == .glossary ? "Укажіть основне написання терміна після розпізнавання." : "Укажіть унікальну назву на вибраному рівні.")
        switch section {
        case .skills:
            field("Коли застосовувати", $skill.description, lines: 3)
                .help("Опишіть, для яких питань варто пропонувати цю навичку.")
            field("Кроки", $skill.steps, lines: 8)
                .help("Перелічіть дії для вибраної навички в порядку виконання.")
            field("Очікуваний результат", $skill.expected, lines: 4)
                .help("Опишіть потрібну відповідь або критерій готовності.")
        case .rules:
            field("Текст правила", $rule.text, lines: 10)
                .help("Уведіть додаткову інструкцію без секретів. Активні правила можуть отримати моделі.")
        case .glossary:
            note("Варіанти написання та пов’язані слова відокремлюйте комою або новим рядком.")
            field("Варіанти українською", $term.ukrainian, lines: 3)
                .help("Перелічіть українські написання й варіанти вимови через кому або з нового рядка.")
            field("Варіанти англійською", $term.english, lines: 3)
                .help("Перелічіть англійські написання й варіанти вимови через кому або з нового рядка.")
            field("Пояснення", $term.explanation, lines: 4)
                .help("Коротко поясніть значення терміна для запитів, у яких він трапляється.")
            field("Пов’язані слова", $term.related, lines: 3)
                .help("Додайте споріднені назви для пошуку на Mac.")
        }
        Toggle("Увімкнути після збереження", isOn: enabled)
            .help("Залиште вимкненим, щоб зберегти запис без застосування.")
        let problem = issue
        if let problem { note(problem) }
        Button("Переглянути зміни") {
            name.wrappedValue = name.wrappedValue.trimmed
            screen = .review
        }
        .buttonStyle(.borderedProminent).disabled(problem != nil)
            .help(problem ?? "Перевірити майбутні зміни перед збереженням.")
    }

    private func field(_ label: String, _ value: Binding<String>, lines: Int = 1) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            TextField(label, text: value, axis: .vertical).lineLimit(1...lines).accessibilityLabel(label)
        }
    }
    private func note(_ text: String) -> some View {
        Text(verbatim: text).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var review: some View {
        let combined = GuidanceProfile.combined(global: projectScope ? global : proposed, project: projectScope ? proposed : local)
        if screen == .batch {
            Text("Імпорт термінів · \(pending.count)").font(.headline)
            note("Увімкніть потрібні терміни. Решта збережеться вимкненою.")
            if skipped > 0 { note("Дублікати пропущено · \(skipped). Наявні записи збережено.") }
            let keys = otherNames
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach($pending) { $entry in
                    VStack(alignment: .leading, spacing: 5) {
                        Toggle(entry.name, isOn: $entry.enabled)
                            .accessibilityLabel("Увімкнути термін \(entry.name)").help("Виберіть, чи застосовувати термін після імпорту.")
                        termDetail(entry)
                        if keys.contains(GuidanceProfile.key(entry.name)) { masking }
                    }.padding(8).background(Color.tintPanel, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        } else {
            Text(screen == .remove ? "Видалити запис?" : "Перевірте зміни").font(.headline)
            Text(verbatim: name.wrappedValue).font(.headline).textSelection(.enabled)
            switch section {
            case .skills:
                detail("Коли застосовувати", skill.description)
                detail("Кроки", skill.steps)
                detail("Результат", skill.expected)
            case .rules: detail("Правило", rule.text)
            case .glossary: termDetail(term)
            }
            if screen != .remove { Toggle("Увімкнути", isOn: enabled).accessibilityLabel("Увімкнути запис \(name.wrappedValue)").help("Перевірити дію запису в прикладі перед збереженням.") }
            if otherNames.contains(GuidanceProfile.key(name.wrappedValue)) { masking }
        }
        Divider()
        Text("Після змін").font(.headline)
        GuidanceSample(profile: combined, preferred: section == .skills ? skill.id : nil,
                       example: section == .glossary ? (screen == .batch ? pending.first : term) : nil)
        if !model.isLocal {
            note("В онлайн-режимі активні інструкції та терміни можуть увійти до запиту моделі. Не додавайте секретів.")
        }
        HStack {
            if screen == .review { Button("Редагувати") { screen = .edit }.help("Повернутися до полів запису.") }
            Spacer()
            if screen == .remove {
                Button("Видалити", role: .destructive) { save() }
                    .accessibilityLabel("Видалити запис \(name.wrappedValue)").help("Прибрати запис лише з вибраного рівня.")
            } else {
                Button("Застосувати") { save() }.buttonStyle(.borderedProminent)
                    .accessibilityLabel("Застосувати зміни · \(section.rawValue)").help("Зберегти перевірені зміни на вибраному рівні.")
            }
        }.disabled(model.locked || (projectScope && model.project == nil))
    }

    @ViewBuilder private var masking: some View {
        if screen == .remove {
            if projectScope { note("Після видалення знову діятимуть глобальні налаштування запису.") }
        } else {
            Text(projectScope ? "Замінює глобальний запис навіть у вимкненому стані." :
                                "У цьому проєкті діє проєктна версія.")
                .foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private func termDetail(_ value: TermEntry) -> some View {
        detail("Українська", value.ukrainian)
        detail("Англійська", value.english)
        detail("Пояснення", value.explanation)
        detail("Пов’язані слова", value.related)
    }
    @ViewBuilder private func detail(_ label: String, _ value: String) -> some View {
        if !value.trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func reset() {
        skill = SkillEntry()
        rule = RuleEntry()
        term = TermEntry()
        pending = []
        skipped = 0
        search = ""
        source = ""
        preview = false
        screen = .list
    }
    private func open(_ row: Row, screen target: Screen, copy: Bool = false) {
        let profile = base
        reset()
        switch section {
        case .skills:
            guard var item = profile.skills.first(where: { $0.id == row.id }) else { return }
            if copy { item.id = UUID() }
            skill = item
        case .rules:
            guard var item = profile.rules.first(where: { $0.id == row.id }) else { return }
            if copy { item.id = UUID() }
            rule = item
        case .glossary:
            guard var item = profile.terms.first(where: { $0.id == row.id }) else { return }
            if copy { item.id = UUID() }
            term = item
        }
        if copy {
            projectScope = true
            source = "Копія глобального запису"
        }
        self.screen = target
    }
    private func save() {
        let profile = proposed
        if model.saveGuidance(profile, project: projectScope) { reset() }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.allowedContentTypes = section == .glossary ? [.json] : [UTType(filenameExtension: "md") ?? .plainText]
        panel.prompt = "Переглянути"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .volumeIsLocalKey]),
              info.isRegularFile == true, info.volumeIsLocal == true, (info.fileSize ?? .max) <= 262_144,
              let data = try? Data(contentsOf: file), data.count <= 262_144 else {
            model.notice = "Виберіть локальний файл до 256 КБ."
            return
        }
        reset()
        do {
            if section == .glossary {
                let entries = try Terminology.decode(data)
                var names = Set(base.terms.map { GuidanceProfile.key($0.name) })
                pending = entries.filter { names.insert(GuidanceProfile.key($0.name)).inserted }
                skipped = entries.count - pending.count
                guard !pending.isEmpty else {
                    model.notice = "Файл порожній або всі назви вже є у словнику."
                    return
                }
                screen = .batch
            } else {
                guard let markdown = String(data: data, encoding: .utf8) else {
                    model.notice = "Виберіть Markdown у кодуванні UTF-8."
                    return
                }
                if section == .skills { skill = try Guidance.parseSkill(markdown) }
                else { rule = try Guidance.parseRule(markdown) }
                screen = .edit
            }
            source = file.lastPathComponent
            model.notice = ""
        } catch { model.notice = error.localizedDescription }
    }
    private func exportTerms() {
        do {
            let data = try Terminology.encode(base.terms)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = projectScope ? "project-glossary.json" : "global-glossary.json"
            panel.allowedContentTypes = [.json]
            panel.message = "Усі терміни вибраного рівня, включно з вимкненими. Після імпорту їх потрібно ввімкнути вручну."
            guard panel.runModal() == .OK, let file = panel.url else { return }
            guard let info = try? file.deletingLastPathComponent().resourceValues(forKeys: [.volumeIsLocalKey]),
                  info.volumeIsLocal == true else {
                model.notice = "Виберіть локальну папку."
                return
            }
            try data.write(to: file, options: .atomic)
            model.notice = "Словник експортовано у \(file.lastPathComponent)"
        } catch { model.notice = error.localizedDescription }
    }
}

private struct GuidanceSample: View {
    let profile: GuidanceProfile
    let preferred: UUID?
    var example: TermEntry? = nil
    @PanelState private var selected: UUID?
    @PanelState private var sample = "Перевір Таб Хелм та ем сі пі."
    @PanelState private var showText = false

    var body: some View {
        let current = profile.skill(selected)
        VStack(alignment: .leading, spacing: 8) {
            Label("Локальний перегляд без запитів до моделі", systemImage: "lock")
                .font(.caption).foregroundStyle(Color.lagoon)
            if !profile.skills.isEmpty {
                Picker("Навичка", selection: $selected) {
                    Text("Без навички").tag(nil as UUID?)
                    ForEach(profile.skills) { item in Text(item.name).tag(Optional(item.id)) }
                }
                    .accessibilityLabel("Навичка для попереднього перегляду").help("Вибрати навичку лише для локального прикладу.")
            }
            if profile.rules.isEmpty && current == nil {
                Text("Додаткових інструкцій немає.").font(.callout).foregroundStyle(.secondary)
            } else {
                DisclosureGroup("Інструкції для моделі", isExpanded: $showText) {
                    if showText {
                        Text(verbatim: Guidance.instructions(rules: profile.rules, skill: current))
                            .font(.callout).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
                    }
                }
                    .help("Показати спільний текст активних правил і вибраної навички без звернення до моделі.")
            }
            if !profile.terms.isEmpty {
                Text("Приклад голосової фрази").font(.callout).foregroundStyle(.secondary)
                TextField("Введіть фразу", text: $sample, axis: .vertical).lineLimit(1...3)
                    .accessibilityLabel("Фраза для перевірки словника").help("Введіть до 1000 символів, щоб перевірити заміни та пояснення термінів на Mac.")
                    .onChange(of: sample) { _, value in
                        if value.count > 1000 { sample = String(value.prefix(1000)) }
                    }
                if !sample.trimmed.isEmpty {
                    let normalized = Terminology.normalize(sample, terms: profile.terms)
                    let definitions = Terminology.explanations(sample, terms: profile.terms)
                    Text(verbatim: normalized).fontWeight(.medium).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !definitions.isEmpty {
                        Text(verbatim: definitions).font(.callout).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(10).background(Color.lagoon.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .onAppear {
            if let example {
                let variants = [example.ukrainian, example.english, example.name].joined(separator: ",")
                let alias = variants.split { $0 == "," || $0.isNewline }.map { String($0).trimmed }
                    .first(where: { !$0.isEmpty })
                if let alias { sample = "Поясни " + alias + "." }
            }
        }
        .onChange(of: preferred, initial: true) { _, value in selected = profile.skill(value)?.id }
        .onChange(of: profile.skills) { _, _ in
            if profile.skill(selected) == nil { selected = profile.skill(preferred)?.id }
        }
    }
}
