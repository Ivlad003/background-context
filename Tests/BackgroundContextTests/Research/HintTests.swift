import Foundation
import Testing
@testable import BackgroundContext

@Suite("Live hints from notes and documents")
struct HintTests {
    private let local = ResearchSettings(web:false)

    @Test func textRules() {
        #expect(HintText.isQuestion("За яким часом показуємо доставку?"))
        #expect(HintText.isQuestion("Окей, а коли ми це випускаємо"))
        #expect(HintText.isQuestion("We shipped it. How does the banner load"))
        #expect(!HintText.isQuestion("Кошик не оновлюється після додавання товару."))
        #expect(!HintText.isQuestion("Я знаю, що це працює"))
        #expect(HintText.terms("Давайте подивимось на доставку у чекауті") == ["доставку","чекауті"])
        #expect(HintText.stem("застосовується") == "застосовуєть" && HintText.stem("checkout") == "checkout")
        #expect(HintText.clean("- [x] **Вирішили**: див. [специфікацію](https://example.org/spec)") == "Вирішили: див. специфікацію")
        #expect(HintText.clean("| Поле | Значення |") == "Поле · Значення" && HintText.clean("|---|:--|").isEmpty)
        #expect(HintText.sentences("| RQ1 | Перше речення. Друге речення! |") == ["RQ1","Перше речення.","Друге речення!"])
        #expect(HintText.readsAsProse("Storefront user shall be able to apply a promotional code."))
        #expect(!HintText.readsAsProse("CO.SHP.ADR → checkout-shipping-address, CO.PR.CP → promo-application, CO.BLN"))
    }

    @Test func noteAnswersAQuestion() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("call-notes/Delivery.md", "# Доставка\n\n## Рішення 12 листопада\nЧас доставки показуємо в часовому поясі покупця. Формат погодили з дизайнером.\nДля самовивозу час не показуємо.\n")
        _ = try f.write("docs/Returns.md", "# Повернення\nПовернення приймаємо протягом 14 днів.\n")
        _ = try f.write("src/Delivery.swift", "func deliveryTime() -> String {\n    return formatLocalTime(order.arrival)\n}\n")
        let engine = ResearchEngine()
        let hits = await engine.search("За яким часом показуємо доставку?", root:f.project, settings:local, mode:.local)
        // A statement waits for the frequent level. A question is answered from the note, not the function.
        #expect(await engine.suggestedHint(from:hits, asked:false) == nil)
        let hint = try #require(await engine.suggestedHint(from:hits))
        #expect(hint.title == "call-notes/Delivery.md" && hint.line == 4)
        #expect(hint.detail == "Рішення 12 листопада: Час доставки показуємо в часовому поясі покупця. Формат погодили з дизайнером. Для самовивозу час не показуємо.")
        #expect(await engine.suggestedHint(from:hits) == nil)
        await engine.liftHintPause()
        #expect(await engine.suggestedHint(from:hits, frequent:true) == nil)
    }

    @Test func smallTalkAndListsStaySilent() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("docs/Mapping.md", "# Trace\nCO.SHP.ADR → checkout-shipping-address, CO.PR.CP → promo-application, CO.BLN → checkout-billing\n")
        _ = try f.write("docs/Team.md", "# Команда\nДавайте починати зустріч о десятій. Всі чують одне одного в кімнаті.\n")
        _ = try f.write("src/Timer.ts", "let start = 0;\nexport function next() { return start + 1 }\n")
        let engine = ResearchEngine()
        for phrase in ["Окей, всі мене чують? Давайте починати", "Чому на чекауті не застосовується промокод?",
                       "Хто візьме це в наступний спринт?"] {
            let hits = await engine.search(phrase, root:f.project, settings:local, mode:.local)
            await engine.liftHintPause()
            #expect(await engine.suggestedHint(from:hits, frequent:true) == nil, "\(phrase)")
        }
    }

    @Test func codeOnlyWhenNamedOrLocated() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("src/Actions.ts", "// file heading\nexport async function cancelCustomerOrder(input) {")
        _ = try f.write("Policy.md", "# Orders\nOrder cancellation window: 36 hours after checkout.\n")
        _ = try f.write("Info.md", "A customer can update a label.")
        let engine = ResearchEngine()
        var hits = await engine.search("Замовлення не скасовується", root:f.project, settings:local, mode:.local)
        #expect(await engine.suggestedHint(from:hits, asked:false) == nil)
        let policy = try #require(await engine.suggestedHint(from:hits, frequent:true, asked:false))
        #expect(policy.title == "Policy.md" && policy.detail == "Orders: Order cancellation window: 36 hours after checkout.")
        hits = await engine.search("Що робить cancelCustomerOrder?", root:f.project, settings:local, mode:.local)
        await engine.liftHintPause()
        let named = try #require(await engine.suggestedHint(from:hits))
        #expect(named.title == "src/Actions.ts" && named.line == 2)
    }

    @Test func ticketShowsItsSection() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("Decisions.md", "# Decisions\n\n## OPS-84 Releases\nWe release on Tuesday after the smoke run.\nRollback stays manual.\n\n## OPS-85 Checkout\nGuest checkout stays.\n")
        let engine = ResearchEngine()
        let hits = await engine.search("а що з OPS-84", root:f.project, settings:local, mode:.local)
        let hint = try #require(await engine.suggestedHint(from:hits, asked:false))
        #expect(hint.detail == "OPS-84 Releases: We release on Tuesday after the smoke run. Rollback stays manual.")
    }
}
