import Foundation
import Testing
@testable import BackgroundContext

private actor GlossaryRequests {
    var calls = 0
    func record() -> [SourceHit] { calls += 1; return [] }
}

struct TerminologyTests {
    let glossary = [
        TermEntry(enabled: true, name: "OrderFlow", ukrainian: "потік замовлень,\nпотік", english: "order flow, flow",
                  explanation: "Обробка замовлень", related: "CheckoutPipeline,\nRepriceCart"),
        TermEntry(enabled: true, name: "OrderFlowLite", ukrainian: "потік замовлень лайт", english: "order flow lite",
                  explanation: "Скорочений сценарій"),
        TermEntry(enabled: true, name: "SecondName", english: "OrderFlow, flow", explanation: "Other description"),
        TermEntry(enabled: false, name: "Disabled", english: "missing", explanation: "Unselected")
    ]

    @Test func matchesLongestAliasWithoutSubstringsOrCascading() {
        let input = "Потік замовлень ЛАЙТ, FLOW, Order   flow lite, потік. Overflow flow2 foo_flow потікання missing."
        let output = "OrderFlowLite, OrderFlow, OrderFlowLite, OrderFlow. Overflow flow2 foo_flow потікання missing."
        #expect(Terminology.normalize(input, terms: glossary) == output)
        #expect(Terminology.normalize("orderflow", terms: glossary) == "OrderFlow")
        let special = TermEntry(enabled: true, name: "C++", english: "cee plus plus, C++, a.b+")
        #expect(Terminology.normalize("cee plus plus or a.b+ or C++", terms: [special]) == "C++ or C++ or C++")
        #expect(Terminology.normalize("Tab Helm, ем сі пі", terms: Terminology.examples) == "TabHelm, MCP")
    }

    @Test func profileOrderControlsConflictsAndExplanations() {
        let override = TermEntry(enabled: true, name: "ProjectFlow", english: "flow", explanation: "Local meaning")
        let terms = [override] + glossary
        #expect(Terminology.normalize("FLOW. Order flow lite!", terms: terms) == "ProjectFlow. OrderFlowLite!")
        #expect(Terminology.explanations("Flow, flow, missing, «потік»", terms: terms) == "ProjectFlow — Local meaning")
        #expect(Terminology.explanations("missing and unrelated", terms: terms).isEmpty)
        let replaced = TermEntry(enabled: true, name: "OrderFlow", english: "new alias", explanation: "Changed")
        #expect(Terminology.explanations("OrderFlow", terms: [replaced] + glossary) == "OrderFlow — Changed")
        #expect(Terminology.normalize("потік замовлень", terms: [replaced] + glossary) == "потік замовлень")
    }

    @Test func preservesQuotesCitationsCodeAndAddresses() {
        let source = #"""
        FLOW “Flow
        FLOW” «потік» 'FLOW' "flow" [flow](https://example.invalid/flow) [flow] 【flow】
        > flow
        Джерело: FLOW
        `flow`, https://example.invalid/flow, flow@example.invalid, file:///flow, flow.swift
        ```swift
        flow
        FLOW
        ```
        <code>flow
        FLOW</code>
        let flow = "flow"
            flow
        Об'єкт flow
        """#
        let expected = "OrderFlow" + String(source.dropFirst(4).dropLast(4)) + "OrderFlow"
        #expect(Terminology.normalize(source, terms: glossary) == expected)
        #expect(Terminology.explanations("`flow` «потік» https://example.invalid/flow", terms: glossary).isEmpty)
        #expect(Terminology.normalize("```\nflow\n", terms: glossary) == "```\nflow\n")
    }

    @Test func safeImportExportAlwaysNeedsActivation() throws {
        let encoded = try Terminology.encode(glossary)
        let decoded = try Terminology.decode(encoded)
        #expect(decoded.count == glossary.count)
        #expect(decoded.map(\.name) == glossary.map(\.name))
        #expect(decoded.map(\.related) == glossary.map(\.related))
        #expect(decoded.allSatisfy { !$0.enabled })
        #expect(decoded.map(\.id) != glossary.map(\.id))
        let hostile = Data(#"[{"name":"Example","enabled":true,"id":"00000000-0000-0000-0000-000000000000","shell":"ignored"}]"#.utf8)
        let item = try #require(Terminology.decode(hostile).first)
        #expect(!item.enabled)
        #expect(item.id.uuidString != "00000000-0000-0000-0000-000000000000")
        for json in ["{}", #"[{"name":" " }]"#, #"[{"name":"A\u0000B"}]"#, #"[{"english":"bad"}]"#] {
            #expect(throws: Terminology.FormatError.self) { try Terminology.decode(Data(json.utf8)) }
        }
        #expect(throws: Terminology.FormatError.self) { try Terminology.decode(Data(repeating: 32, count: 262_145)) }
        #expect(throws: Terminology.FormatError.self) { try Terminology.encode(Array(repeating: glossary[0], count: 251)) }
        #expect(throws: Terminology.FormatError.self) { try Terminology.encode([TermEntry(name: String(repeating: "a", count: 121))]) }
    }

    @Test func privateTermsExpandOnlyInLocalCorpusAndTopic() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("struct RepriceCart {}".utf8).write(to: root.appendingPathComponent("Implementation.swift"))
        var s = ResearchSettings()
        s.semantic = false
        s.github = true
        s.repository = "example/demo"
        s.jira = true
        s.confluence = true
        let recorder = GlossaryRequests()
        let engine = ResearchEngine { _ in await recorder.record() }
        let terms = glossary + [TermEntry(enabled: true, name: "Widget", english: "CORS", related: "DEMO-11")]
        let hits = await engine.search("потік замовлень", root: root, settings: s, mode: .online, terms: terms)
        #expect(hits.first?.title == "Implementation.swift")
        #expect(await engine.topic.contains("orderflow"))
        #expect(await engine.topic.contains("repricecart"))
        for raw in ["CORS", "PR #12 flow", "PR #12 «flow»", "DEMO-12 OrderFlow", "`FLOW` Confluence 12345"] {
            _ = await engine.search(raw, root: root, settings: s, mode: .online, terms: terms)
        }
        #expect(await recorder.calls == 0)
        _ = await engine.search("CORS", root: root, settings: s, mode: .online, terms: [])
        #expect(await recorder.calls == 1)
        #expect(await !engine.topic.contains("repricecart"))
    }
}
