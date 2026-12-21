import AppKit

enum PanelLayout: String, CaseIterable {
    case full = "Повна панель", mini = "Мініпанель", text = "Лише текст", pet = "Pet Mode", indicator = "Згорнути"
    var isOverlay: Bool { self == .text || self == .mini || self == .pet }
    var helpText: String {
        switch self {
        case .full: return "Розгорнути основну панель із чатом або голосовим діалогом."
        case .mini: return "Показати останні репліки, підказку й джерела в невеликій панелі."
        case .text: return "Показати репліки й підказку поверх вікон. Пропускання кліків можна змінити в меню macOS."
        case .pet: return "Показати персонажа з кнопками голосового діалогу й чату."
        case .indicator: return "Залишити тільки заголовок зі станом слухання."
        }
    }
    var symbol: String {
        switch self {
        case .full: return "macwindow"
        case .mini: return "pip"
        case .text: return "text.alignleft"
        case .pet: return "pawprint.fill"
        case .indicator: return "minus"
        }
    }
}

/// Only references into the live chat. No independent archive of citations or utterances.
struct OverlaySelection: Equatable {
    struct Preview: Equatable {
        let id: UUID
        var index: Int
    }
    var pinned: UUID?
    var preview: Preview?
    var hoveredSource: UUID?
    func holds(_ id: UUID) -> Bool {
        id == preview?.id || id == pinned || id == hoveredSource
    }
}

extension Assistant {
    var panelSize: NSSize {
        switch layout {
        case .full: return PanelView.fullSize
        case .indicator: return PanelView.smallSize
        case .mini: return NSSize(width:410,height:overlay.preview == nil ? 239 : 378)
        case .pet: return NSSize(width:petMessageID == nil ? 204 : 286,
                                 height:petDiameter + 58 + (petMessageID == nil ? 0 : 113))
        case .text: return NSSize(width:510,height:overlay.preview == nil ? 222 : 358)
        }
    }
    var captions: [TimedLine] { Array(lines.suffix(2)) }
    private func visible(_ item:Exchange) -> Bool {
        !item.mine && (!item.hint || (prefs.hints != .manual && listening && liveHints.contains(item.id)))
    }
    var latestContext: Exchange? { messages.last(where:visible) }
    var overlayContext: Exchange? {
        let id = overlay.preview?.id ?? overlay.pinned ?? overlay.hoveredSource
        if let id, let item = messages.first(where: { $0.id == id && visible($0) }) { return item }
        return latestContext
    }
    var previewSource: SourceHit? {
        guard let preview = overlay.preview, let item = overlayContext, preview.id == item.id,
              item.hits.indices.contains(preview.index) else { return nil }
        return item.hits[preview.index]
    }
    func reconcileOverlay() {
        func kept(_ id:UUID?) -> Bool { messages.contains { $0.id == id && visible($0) } }
        if let id=petMessageID,!kept(id) {dismissPetMessage()}
        var next = overlay
        if !kept(next.pinned) { next.pinned = nil }
        if !kept(next.hoveredSource) { next.hoveredSource = nil }
        if !kept(next.preview?.id) { next.preview = nil }
        if next != overlay { overlay = next }
        if let id = chatAnchor, !kept(id) { chatAnchor = nil }
    }
    private func validateContext(_ id:UUID) -> Exchange? {
        guard let item = messages.first(where:{ $0.id == id && visible($0) }) else { return nil }
        let invalid = ContextPolicy.blocked(Array(item.localPaths),project:project?.url)
        guard invalid.isEmpty else {
            purge(invalid)
            notice = "Джерело більше недоступне. Повторіть запит."
            return nil
        }
        return item
    }
    func togglePin(_ id:UUID) {
        guard validateContext(id) != nil else { return }
        overlay.hoveredSource = nil
        overlay.pinned = overlay.pinned == id ? nil : id
    }
    func inspectSource(_ id:UUID, index:Int = 0) {
        guard layout.isOverlay, let item = validateContext(id), item.hits.indices.contains(index) else { return }
        overlay.hoveredSource = nil
        overlay.preview = .init(id:id,index:index)
    }
    func closePreview() {
        if overlay.hoveredSource != nil { overlay.hoveredSource = nil }
        if overlay.preview != nil { overlay.preview = nil }
    }
    func originalAction(_ source: SourceHit) -> String? {
        if source.location.hasPrefix("/") {
            if source.contextID != nil { return mayReveal(source) ? "Показати у Finder" : nil }
            return project?.inside(URL(fileURLWithPath:source.location)) == true ? "Показати у Finder" : nil
        }
        guard source.contextID == nil, !isLocal, let url = URL(string:source.location),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return nil }
        return "Відкрити посилання"
    }
    func openOriginal(_ expected: SourceHit) {
        guard let preview = overlay.preview, validateContext(preview.id) != nil,
              let hit = previewSource, hit == expected, originalAction(hit) != nil else { return }
        openHit(hit)
    }
    func discuss(_ id:UUID) {
        guard validateContext(id) != nil else { return }
        // Navigate only. Nothing is pasted, submitted, read aloud or sent to a provider.
        chatAnchor = id
        openChat?()
    }
}

extension TimedLine {
    var speaker: String { source == .microphone ? "Я" : "Співрозмовники" }
}

extension SourceHit {
    var overlayTitle: String {
        title + (line.map { " · рядок \($0)" } ?? "")
    }
}
