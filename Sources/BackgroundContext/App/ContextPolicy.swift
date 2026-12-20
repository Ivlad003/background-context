import Foundation

/// Recheck previously returned passages before reusing assistant text or approval cards.
/// Inputs are local file references, never arbitrary query text.
enum ContextPolicy {
    static func blocked(_ locations: [String], project: URL?) -> Set<String> {
        let paths = Set(locations.filter { $0.hasPrefix("/") })
        guard !paths.isEmpty else { return [] }
        let groups = Dictionary(grouping:paths) { name -> URL in
            if let project, name.hasPrefix(project.path + "/") { return project }
            return URL(fileURLWithPath:name).deletingLastPathComponent()
        }
        var permitted = Set<String>()
        for (root,values) in groups {
            let urls = values.map { URL(fileURLWithPath:$0) }
            permitted.formUnion(ContextFilter.allowed(urls,root:root))
        }
        return paths.subtracting(permitted)
    }
    static func recheck(_ locations: [String],project: URL?) async -> Set<String> {
        await Task.detached(priority:.userInitiated) { blocked(locations,project:project) }.value
    }
}

extension Assistant {
    var pastPaths: [String] {
        messages.flatMap { $0.localPaths } + Array(historySources)
    }
    func purge(_ forbidden: Set<String>) {
        guard !forbidden.isEmpty else { return }
        directHistory = ""; threadText = ""; badge = ""
        historySources.removeAll();historyEvidence.removeAll()
        messages.removeAll { !$0.localPaths.isDisjoint(with:forbidden) }
        if let editor, !forbidden.isDisjoint(with:editor.sourcePaths ?? []) { self.editor = nil }
    }
    func canReuse(_ item: Exchange) -> Bool {
        guard messages.contains(where:{ $0.id == item.id }), !item.displayOnly else { return false }
        let invalid = ContextPolicy.blocked(Array(item.localPaths),project:project?.url)
        guard invalid.isEmpty else {
            purge(invalid)
            notice = "Правила доступу змінилися. Повторіть запит."
            return false
        }
        guard MemoryFile.stillCurrent(item.hits,project:project) else {
            notice="Вміст джерела змінився. Повторіть запит."
            return false
        }
        return true
    }
    func validCardSources(_ card: WorkCard) -> Bool {
        let invalid = ContextPolicy.blocked(card.sourcePaths ?? [],project:project?.url)
        guard invalid.isEmpty else {
            notice = "Джерело картки тепер виключене або недоступне. Створіть нову задачу."
            return false
        }
        return true
    }
}
