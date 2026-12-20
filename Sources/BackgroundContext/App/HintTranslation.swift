import SwiftUI
import NaturalLanguage
import Translation

enum HintLanguage: String, CaseIterable, Codable {
    case uk, en, pl, de, es, fr, it, pt, ru
    var language: Locale.Language { Locale.Language(identifier: rawValue) }
    var title: String {
        (Locale(identifier:"uk").localizedString(forLanguageCode:rawValue) ?? rawValue).capitalized
    }
}

struct HintTranslation: Identifiable {
    let id = UUID()
    let item: UUID
    let source: Locale.Language
    let target: HintLanguage
    let automatic: Bool
    let raw: String
    var needsView = true

    /// Leave code spans, identifiers, ticket keys and URLs verbatim.
    static func translated(_ input:String, using translate:(String) async throws -> String) async throws -> String {
        let regex = try NSRegularExpression(pattern:#"\x60[^\x60]+\x60|https?://\S+|\b(?:[A-Z][A-Z\d]+-\d+|[a-zA-Z0-9_]*[a-z][A-Z]\w*|\w+_\w+|\w+\.(?:js|ts|tsx|md|swift|py|html|json)|\w+\(\))\b"#)
        let matches = regex.matches(in:input,range:NSRange(input.startIndex...,in:input)).compactMap { Range($0.range,in:input) }
        if matches.isEmpty { return try await translate(input) }
        var result = "", start = input.startIndex
        for end in matches.map(\.lowerBound) + [input.endIndex] {
            let part = String(input[start..<end])
            if part.contains(where:\.isLetter), let range = part.range(of:part.trimmed) {
                let localized = try await translate(part.trimmed)
                result += part.replacingCharacters(in:range,with:localized)
            } else { result += part }
            if let match = matches.first(where:{ $0.lowerBound == end }) {
                result += input[match]
                start = match.upperBound
            }
        }
        return result
    }
}

extension Assistant {
    func resetTranslation() {
        translationCheck?.cancel()
        translation = nil
    }
    func translateHint(_ item:Exchange, automatic:Bool = false) {
        guard item.hint, messages.contains(where:{ $0.id == item.id }) else { return }
        if automatic && translation?.automatic == false { return }
        let denied = ContextPolicy.blocked(Array(item.localPaths),project:project?.url)
        if !denied.isEmpty { purge(denied); return }
        resetTranslation()
        let target = prefs.hintLanguage ?? .uk
        let raw = item.original ?? item.text
        if let i = messages.firstIndex(where:{ $0.id == item.id }), item.original != nil {
            messages[i].text = raw
            messages[i].original = nil
            if !automatic { return }
        }
        guard let code = NLLanguageRecognizer.dominantLanguage(for:raw)?.rawValue, code != "und" else {
            if !automatic { notice = "Не вдалося визначити мову уривка." }
            return
        }
        let source = Locale.Language(identifier:code)
        guard source.languageCode != target.language.languageCode else {
            if !automatic { notice = "Підказка вже вибраною мовою." }
            return
        }
        let job = HintTranslation(item:item.id,source:source,target:target,automatic:automatic,raw:raw)
        translationCheck = Task { [weak self] in
            // The default strategy can differ between a CLI and a bundled app.
            // Check both installed engines before suggesting a language download.
            var status = await LanguageAvailability().status(from:source,to:target.language)
            var installed: TranslationSession?
            if #available(macOS 26.4,*) {
                for strategy in [TranslationSession.Strategy.highFidelity, .lowLatency] {
                    let availability = LanguageAvailability(preferredStrategy:strategy)
                    let state = await availability.status(from:source,to:target.language)
                    if state == .installed {
                        installed = TranslationSession(installedSource:source,target:target.language,preferredStrategy:strategy)
                        break
                    }
                    if state == .supported { status = state }
                }
            } else if #available(macOS 26.0,*), status == .installed {
                installed = TranslationSession(installedSource:source,target:target.language)
            }
            guard let self, !Task.isCancelled, self.messages.contains(where:{$0.id == item.id}) else { return }
            if let installed {
                var direct = job
                direct.needsView = false
                self.translation = direct
                await self.runTranslation(job,session:installed)
            } else if status == .installed || (status == .supported && !automatic && !self.isLocal) {
                self.translation = job
            } else if !automatic {
                self.notice = "Перевірте доступність вибраної пари мов та мовних пакетів перекладу в macOS."
            }
        }
    }
    func runTranslation(_ job:HintTranslation, session:TranslationSession) async {
        defer { if translation?.id == job.id { translation = nil } }
        do {
            let result = try await HintTranslation.translated(job.raw) { part in
                try Task.checkCancellation()
                return try await session.translate(part).targetText
            }
            guard !Task.isCancelled, job.id == translation?.id, !result.trimmed.isEmpty,
                  let index = messages.firstIndex(where:{ $0.id == job.item }) else { return }
            let denied = ContextPolicy.blocked(Array(messages[index].localPaths),project:project?.url)
            guard denied.isEmpty else { purge(denied); return }
            messages[index].original = job.raw
            messages[index].text = result.withoutSecrets
        } catch {
            if interfaceOnly { print("Synthetic translation failed: \(error)") }
            if !job.automatic && !Task.isCancelled && translation?.id == job.id {
                notice = "Не вдалося перекласти підказку. Перевірте наявність мовних пакетів macOS."
            }
        }
    }
}

struct TranslationHost: View {
    @ObservedObject var model:Assistant
    var body:some View {
        if let job = model.translation, job.needsView {
            Color.clear.frame(width:1,height:1).translationTask(source:job.source,target:job.target.language) { session in
                await model.runTranslation(job,session:session)
            }.id(job.id)
        }
    }
}

struct TranslateHintButton: View {
    @ObservedObject var model:Assistant
    let item:Exchange
    var body:some View {
        let pending = model.translation?.item == item.id
        Button(pending ? "Перекладаю…" : item.original != nil ? "Оригінал" : "Перекласти") {
            model.translateHint(item)
        }.buttonStyle(.link).font(.caption).disabled(pending)
         .help("Мова підказок · " + (model.prefs.hintLanguage ?? .uk).title)
    }
}
