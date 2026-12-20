import Foundation
import Translation

/// Optional query expansion, never a source of evidence. Do not ask for packages,
/// reuse translations across profiles, send snippets or change an outbound request.
enum LocalTranslation {
    static func eligible(_ text: String, plan: LocalQuestion) -> Bool {
        guard plan.keys.isEmpty, plan.identifiers.isEmpty, (6...360).contains(text.count),
              !ResearchText.sensitive(text), !text.contains("/"), !text.contains("@"),
              !text.contains("://"), !text.contains("[приховано]") else { return false }
        return text.range(of: #"[А-Яа-яіїєґІЇЄҐ]{2,}"#,options:.regularExpression) != nil
    }

    static func english(_ text:String) async -> String? {
        guard #available(macOS 26.0,*), !Task.isCancelled else { return nil }
        let source = Locale.Language(identifier:"uk")
        let target = Locale.Language(identifier:"en")
        let session: TranslationSession
        if #available(macOS 26.4,*) {
            var installed: TranslationSession?
            for strategy in [TranslationSession.Strategy.lowLatency, .highFidelity] {
                let availability = LanguageAvailability(preferredStrategy:strategy)
                if await availability.status(from:source,to:target) == .installed {
                    installed = TranslationSession(installedSource:source, target:target, preferredStrategy:strategy)
                    break
                }
            }
            guard let installed else { return nil }
            session = installed
        } else {
            guard await LanguageAvailability().status(from:source,to:target) == .installed else { return nil }
            session = TranslationSession(installedSource:source,target:target)
        }
        guard !Task.isCancelled, let result = try? await session.translate(text).targetText,
              !result.isEmpty, !Task.isCancelled, result.count <= 700, !ResearchText.sensitive(result),
              ResearchText.exactKeys(result).isEmpty else { return nil }
        return result
    }
}
