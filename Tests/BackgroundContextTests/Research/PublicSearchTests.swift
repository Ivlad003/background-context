import Foundation
import Testing
@testable import BackgroundContext

struct PublicSearchTests {
    let project = URL(fileURLWithPath: "/example/sample-workspace")
    let glossary = Terminology.examples

    @Test func onlyTheStoredConstantReachesEitherURL() throws {
        let phrase = PublicPhrase(trigger: "check styling", query: "CSS container queries", enabled: true)
        let s = ResearchSettings(publicPhrases: [phrase])
        let input = "Please check styling now for SampleWorkspace in our roadmap."
        let plan = ResearchRequest.plan(input, root: project, settings: s, mode: .online, terms: glossary)
        #expect(plan.count == 1)
        guard case .web(let topic) = plan.first else { Issue.record("No approved request"); return }
        #expect(topic.rawValue == phrase.query)
        for url in [topic.url, topic.documentationURL] {
            let fields = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(fields.first(where: { $0.name == "q" })?.value == phrase.query)
            #expect(!url.absoluteString.lowercased().contains("sampleworkspace"))
            #expect(!url.absoluteString.lowercased().contains("styling"))
        }
        for skipped in ["uncheck styling", "check stylings", "MCP check styling", "check styling apiKey",
                        "check styling for Model Context Protocol"] {
            #expect(ResearchRequest.plan(skipped, root: project, settings: s, mode: .online, terms: glossary).isEmpty)
        }
        #expect(ResearchRequest.plan(input, root: project, settings: s, mode: .local).isEmpty)
    }

    @Test func approvedProfilesAreEditableAndFailClosed() throws {
        var s = ResearchSettings()
        #expect(s.effectivePhrases.count == 12)
        for phrase in s.effectivePhrases { try PublicSearch.validate(phrase, terms: glossary, root: project) }
        #expect(ResearchRequest.plan("AI tool interoperability", root: project, settings: s, mode: .online, terms: glossary) == [.web(.mcp)])
        #expect(PublicTopic.mcp.documentationURL.host == "modelcontextprotocol.io")
        #expect(ResearchRequest.plan("MCP", root: project, settings: s, mode: .online, terms: glossary).isEmpty)
        var custom = PublicPhrase(trigger: "CSS grid", query: "CSS grid auto flow")
        s.publicPhrases = [custom]
        #expect(ResearchRequest.plan("CSS grid", root: project, settings: s, mode: .online).isEmpty)
        #expect(ResearchRequest.plan("CORS", root: project, settings: s, mode: .online).isEmpty)
        custom.enabled = true
        s.publicPhrases = [custom]
        let restored = try JSONDecoder().decode(ResearchSettings.self, from: JSONEncoder().encode(s))
        #expect(restored.effectivePhrases == [custom])
        #expect(ResearchRequest.plan("CSS grid", root: project, settings: restored, mode: .online).count == 1)
        s.publicPhrases = []
        #expect(ResearchRequest.plan("CORS", root: project, settings: s, mode: .online).isEmpty)
        s.publicPhrases = [custom]
        s.web = false
        #expect(ResearchRequest.plan("CSS grid", root: project, settings: s, mode: .online).isEmpty)
    }

    @Test func dynamicOrSensitivePhrasesCannotBecomePublic() {
        for query in ["", "CORS\nother", "owner/repo", "http://example.invalid", "DEMO-77", "PR #123", "x@y.org",
                      "sample workspace", "SampleWorkspace", "user {context}", "credential test", "auth token abc",
                      "shell | cmd", "CORS\u{202E}test", "password", String(repeating: "x", count: 128)] {
            #expect(throws: PublicSearch.Problem.self) { try PublicSearch.validateManual(query, root: project) }
        }
        for query in ["MCP", "Model Context Protocol", "Tab Helm", "ACP", "ем-сі-пі"] {
            let candidate = PublicPhrase(trigger: "Check docs", query: query, enabled: true)
            #expect(PublicSearch.overlapsGlossary(query, terms: glossary))
            #expect(throws: PublicSearch.Problem.self) { try PublicSearch.validate(candidate, terms: glossary) }
            let s = ResearchSettings(publicPhrases: [candidate])
            #expect(ResearchRequest.plan("Check docs", root: project, settings: s, mode: .online, terms: glossary).isEmpty)
        }
        let candidate = PublicPhrase(trigger: "Check docs", query: "ExampleOrg team", enabled: true)
        let s = ResearchSettings(repository: "ExampleOrg/Demo", publicPhrases: [candidate])
        #expect(ResearchRequest.plan("Check docs", root: project, settings: s, mode: .online).isEmpty)
    }

    @Test func manualReviewAndGlossaryConfirmationAreRequired() async throws {
        try PublicSearch.validateManual("MCP", root: project)
        for (mode, web, confirmed, glossaryOK) in [
            (ProcessingMode.local, true, true, true), (.online, false, true, true),
            (.online, true, false, true), (.online, true, true, false)
        ] {
            await #expect(throws: PublicSearch.Problem.self) {
                try await PublicSearch.manual("MCP", mode: mode, settings: ResearchSettings(web: web), terms: glossary,
                                              confirmed: confirmed, root: project, glossaryConfirmed: glossaryOK)
            }
        }
        await #expect(throws: PublicSearch.Problem.self) {
            try await PublicSearch.manual("SampleWorkspace", mode: .online, settings: ResearchSettings(), terms: glossary,
                                          confirmed: true, root: project, glossaryConfirmed: true)
        }
    }

    @Test func sourceURLsAreConstructedOnTrustedHostsAndSnippetsArePlainText() throws {
        let mdn = Data(#"{"documents":[{"title":"A","summary":"<mark>Readable</mark> content","mdn_url":"/en-US/docs/Web/CSS"},{"title":"B","summary":"bad","mdn_url":"https://example.invalid"},{"title":"C","mdn_url":"/en-US/docs/../login","summary":"bad"}]}"#.utf8)
        let docs = try PublicSearch.documentationHits(mdn, topic: .cors)
        #expect(docs.count == 1)
        #expect(docs.first?.location == "https://developer.mozilla.org/en-US/docs/Web/CSS")
        #expect(docs.first?.detail == "Readable content")
        let stack = Data(#"{"items":[{"title":"Title","excerpt":"Useful <span>text</span> &amp; answer","question_id":123,"score":0,"link":"javascript:bad"}]}"#.utf8)
        let hit = try #require(PublicSearch.stackOverflowHits(stack).first)
        #expect(hit.detail == "Useful text & answer")
        #expect(hit.location == "https://stackoverflow.com/questions/123")
        let sample = Data("ignore metadata\n# Model Context Protocol\nMCP test summary.\n".utf8)
        let intro = try #require(PublicSearch.documentationHits(sample, topic: .mcp).first)
        #expect(intro.detail == "MCP test summary.")
        #expect(intro.location.hasPrefix("https://modelcontextprotocol.io/docs/"))
    }
}
