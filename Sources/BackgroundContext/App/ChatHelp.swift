import SwiftUI

enum ChatHelp {
    static let stop="Стоп завершує слухання й очищає тимчасові репліки. Для збереження висновків спочатку виберіть «Завершити й підсумувати»."
    static let finish="Зупинити слухання й відкрити огляд розпізнаних реплік. Виберіть, які висновки зберегти у проєкті."
    static let tools="Інструменти чату · Нова сесія, навички та вебпошук"
    static let submit="Enter · Знайти контекст у доступних джерелах і підготувати відповідь"
    static let search="Лише пошук у джерелах без відповіді агента. Для відповіді натисніть стрілку або Enter."
    static let reset="Очистити чат і зупинити слухання в поточному проєкті. Спочатку з’явиться підтвердження."
    static let consequences="Буде зупинено слухання й захоплення вікна, очищено чат, введений текст, тимчасові репліки та вкладення розмови. Відновити їх не можна. Збережені нотатки, задачі, закріплені матеріали й вибір проєкту залишаться."
    static func page(_ page:Page)->String {
        switch page {
        case .chat:return "Запитання, відповіді та джерела поточної сесії"
        case .work:return "Задачі проєкту, чернетки та стан виконання"
        case .notes:return "Збережені рішення й підсумки проєкту. Повного архіву чатів немає."
        case .day:return "Зустрічі й підготовка до них за матеріалами проєкту"
        }
    }
}
extension Assistant {
    var resetBlocked: String? {
        if locked || busy || loadingFiles || pickingFiles {return "Завершіть поточну дію або зупиніть запит."}
        if editor != nil {return "Спершу збережіть або закрийте картку задачі."}
        if meetingReview != nil {return "Спочатку збережіть або закрийте огляд зустрічі."}
        return nil
    }
    func newConversation(confirming id:UUID) {
        guard session == id else {return}
        if let reason=resetBlocked {notice=reason;return}
        clearSession()
        page = .chat
        resumePolling()
    }
}

/// A native tooltip is also available when a disabled SwiftUI control stops
/// receiving hover events. The backing view must never intercept a panel click.
private struct PanelTip: NSViewRepresentable {
    let text:String
    final class Surface:NSView {
        override func hitTest(_ point:NSPoint)->NSView? {nil}
        override var acceptsFirstResponder:Bool {false}
    }
    func makeNSView(context:Context)->Surface {
        let view=Surface()
        view.setAccessibilityElement(false)
        view.toolTip=text
        return view
    }
    func updateNSView(_ view:Surface,context:Context) {
        if view.toolTip != text {view.toolTip=text}
    }
}
extension View {
    func panelTip(_ text:String)->some View {
        accessibilityHint(Text(text)).background(PanelTip(text:text).allowsHitTesting(false))
    }
}
