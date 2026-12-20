import Foundation
import Testing
@testable import BackgroundContext

@Suite("Bilingual and exact evidence")
struct RetrievalQuality {
    private func local(semantic:Bool=true) -> ResearchSettings {
        ResearchSettings(semantic:semantic,web:false)
    }

    @Test func keyBoundariesAndPR() {
        #expect(ResearchText.exactKeys("ABC-24 + abc-24, PR 16, Confluence page #875623") == ["abc-24","pr #16","confluence 875623"])
        #expect(ResearchText.exactKeys("How is RocketPricePortal987 approved?") == ["rocketpriceportal987"])
        #expect(ResearchText.exactKeys("checkout code 24, v2, 23min, iOS 18").isEmpty)
        #expect(!ResearchText.includesKey("abc-24", in:"XABC-24 ABC-242 ABC-24X"))
        #expect(ResearchText.includesKey("abc-24", in:"[ABC-24]"))
        #expect(!ResearchText.includesKey("pr #16", in:"PR #160"))
        #expect(ResearchText.includesKey("pr #16", in:"/sample/project/pull/16"))
        #expect(!ResearchText.includesKey("pr #16", in:"the price is 16"))
    }

    @Test func exactEvidenceAndCooldown() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("Decisions.md", "## OPS-84 Releases\n## OPS-85 Checkout\n## OPS-864 Checkout\n## PR #104 Latest")
        let engine = ResearchEngine()
        for (query, visible, row) in [("OPS-84",true,1),("інше OPS-85",true,2),("OPS-85",false,2),
                                       ("OPS-84",false,1),("PR #104",true,4)] {
            let hits = await engine.search(query, root:f.project, settings:local(), mode:.local)
            #expect(hits.first?.line == row)
            let hint = await engine.suggestedHint(from:hits)
            #expect((hint != nil) == visible)
        }
        for query in ["OPS-86 Checkout", "Who approved Zebra987 Checkout?", "PR #10 Checkout"] {
            let hits = await engine.search(query, root:f.project, settings:local(), mode:.local)
            #expect(hits.isEmpty)
            #expect(await engine.notices.contains(where:{$0.contains("ключа")}))
        }
        await engine.reset()
        let hits = await engine.search("OPS-84", root:f.project, settings:local(), mode:.local)
        #expect(await engine.suggestedHint(from:hits) != nil)
    }

    @Test func codeAndPolicyIntent() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("src/Actions.ts","// file heading\nexport async function cancelCustomerOrder(input) {")
        _ = try f.write("src/actions.test.ts","const cancelCustomerOrder = () => 1")
        _ = try f.write("Policy.md","Order cancellation window: 36 hours after checkout.")
        _ = try f.write("Info.md","A customer can update a label.")
        let engine = ResearchEngine()
        let code = await engine.search("Де функція скасування замовлення?",root:f.project,settings:local(), mode:.local)
        #expect(code.first?.title == "src/Actions.ts")
        #expect(code.first?.line == 2)
        let policy = await engine.search("Скільки часу є у покупця, щоб скасувати покупку?",root:f.project,settings:local(),mode:.local)
        #expect(policy.contains(where:{$0.title=="Policy.md" && $0.detail.contains("36 hours")}))
        let english = await engine.search("How long can a customer undo a purchase?",root:f.project,settings:local(),mode:.local)
        #expect(english.contains(where:{$0.title=="Policy.md" && $0.detail.contains("36 hours")}))
        let disabled = await engine.search("скасувати замовлення",root:f.project,settings:local(semantic:false),mode:.local)
        #expect(disabled.isEmpty)
    }

    @Test func abbreviationsAndReranking() async throws {
        #expect(CodeWords.separate("URLParserSettings") == "URL Parser Settings")
        #expect(CodeWords.separate("getHTTPHeaders") == "get HTTP Headers")
        #expect(CodeWords.separate("read_invoice-amount") == "read invoice amount")
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("App/Worker.swift","public func translateNotifications() {}")
        _ = try f.write("Docs/guide.md","# translateNotifications\nExample of translations")
        _ = try f.write("src/helper.test.ts","// translateNotifications")
        let engine=ResearchEngine()
        let hits=await engine.search("translateNotifications",root:f.project,settings:local(),mode:.local)
        #expect(hits.first?.title == "App/Worker.swift")
        #expect(hits.contains(where:{$0.title=="Docs/guide.md"}))
        let files=await engine.search("notification translation handler",root:f.project,settings:local(),mode:.local)
        #expect(files.first?.title == "App/Worker.swift")
    }

    @Test func noWrongSourceForMissingKey() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("Notes.md","COST-1429 wrong")
        let engine=ResearchEngine(snapshot:{_,_,_ in
            [SourceHit(title:"Demo",detail:"COST-1429 wrong",location:"https://example.invalid",score:1)]
        })
        var settings=local()
        settings.snapshot=true
        let hits=await engine.search("COST-142",root:f.project,settings:settings,mode:.local)
        #expect(hits.isEmpty)
    }

    @Test func aMentionIsNotAnOwner() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("Rule.md","GreenYard deploys on Fridays.\nOwner of OtherWarehouse is Marta.\nBlueYard owner is Sam.")
        let finder = ResearchEngine()
        let miss = await finder.search("Хто відповідає за реліз GreenYard?",root:f.project,settings:local(),mode:.local)
        #expect(miss.isEmpty)
        let actual = await finder.search("Who owns BlueYard?",root:f.project,settings:local(),mode:.local)
        #expect(actual.first?.line == 3)
    }

    @Test func excerptDoesNotTruncateTicket() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        _ = try f.write("Report.md",String(repeating:"Long item. ",count:50) + "COST-24 pending.")
        let hits = await ResearchEngine().search("COST-24",root:f.project,settings:local(),mode:.local)
        #expect(hits.first?.detail.contains("COST-24 pending") == true)
        #expect((hits.first?.detail.count ?? 211) <= 210)
    }

    @Test func replacingUtteranceSharesOneBuildAndResetDropsOldCorpus() async throws {
        let f = try ReleaseTests.Demo()
        defer { f.remove() }
        let first = "func RedwoodLookup() {}\n", second = "func MarbleLookup() {}\n"
        for n in 0..<160 { _ = try f.write("src/Unit\(n).swift", first + second) }
        let engine = ResearchEngine()
        let settings = local(semantic:false)
        func query(_ term:String) -> Task<[SourceHit],Never> {
            Task { await engine.search(term,root:f.project,settings:settings,mode:.local) }
        }
        let old = query("RedwoodLookup")
        for _ in 0..<200 {
            if await engine.preparingIndex { break }
            await Task.yield()
        }
        old.cancel()
        let current = query("MarbleLookup")
        let fresh = await current.value
        #expect(fresh.first?.detail.contains("MarbleLookup") == true)
        #expect(await engine.indexBuildCount == 1)
        _ = await old.value
        await engine.reset()
        let next = query("RedwoodLookup")
        for _ in 0..<200 {
            if await engine.preparingIndex { break }
            await Task.yield()
        }
        await engine.reset()
        next.cancel()
        #expect(await next.value.isEmpty)
        #expect(await !engine.preparingIndex)
        #expect(await engine.indexBuildCount == 0)
        #expect(await engine.topic.isEmpty)
        let empty = await engine.search("MarbleLookup",root:f.other,settings:settings,mode:.local)
        #expect(empty.isEmpty)
    }
}
