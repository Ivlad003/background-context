import Foundation
import Testing
@testable import BackgroundContext

private actor FetchRecorder {
    var requests = [ResearchRequest]()
    func run(_ request: ResearchRequest) -> [SourceHit] {
        requests.append(request)
        return [SourceHit(title: "Example", detail: "Synthetic", location: "https://example.invalid", score: 0.99)]
    }
}

private struct SearchFixture {
    let base: URL
    let root: URL
    init() throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        root = base.appendingPathComponent("test-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func write(_ name: String, _ content: String) throws {
        let destination = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: destination)
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}

struct ResearchTests {
    @Test func findsCodeAndDocumentsWithLineNumbers() async throws {
        let f = try SearchFixture()
        defer { f.remove() }
        try f.write("Sources/Pricing.swift", "// Вартість\n\nstruct PriceCalculator { }\n")
        try f.write("Guide.md", "# Ціна\nВикористовуйте PriceCalculator для розрахунку.")
        var settings = ResearchSettings()
        settings.semantic = false
        let engine = ResearchEngine()
        let hits = await engine.search("Покажи PriceCalculator", root: f.root, settings: settings, mode: .local)
        #expect(hits.count == 2)
        #expect(hits.first?.title == "Sources/Pricing.swift")
        #expect(hits.first?.line == 3)
        #expect(hits.first?.score ?? 0 > 0.85)
        #expect(hits.last?.line == 2)
        let physical = try #require(ResearchEngine.physicalRoot(f.root))
        #expect(hits.allSatisfy { $0.location.hasPrefix(physical.path + "/") })
        let first = await engine.suggestedHint(from: hits)
        #expect(first != nil)
        #expect(await engine.suggestedHint(from: hits, frequent: true) == nil)
        _ = await engine.search("Що ще?", root: f.root, settings: settings, mode: .local)
        #expect(await engine.topic.contains("pricecalculator"))
        settings.code = false
        let docs = await engine.search("розрахунку", root: f.root, settings: settings, mode: .local)
        #expect(docs.map(\.title) == ["Guide.md"])
        #expect(await !engine.topic.contains("pricecalculator"))
        settings.documents = false
        #expect(await engine.search("PriceCalculator", root: f.root, settings: settings, mode: .local).isEmpty)
        await engine.reset()
        #expect(await engine.topic.isEmpty)
    }

    @Test func previousTopicDoesNotPolluteUnrelatedSearch() async throws {
        let f = try SearchFixture()
        defer { f.remove() }
        let path = "Project/Documentation/FeatureHistory/Release/Changes.md"
        try f.write(path, "PR #742 resolved a stale result.")
        let engine = ResearchEngine()
        let s = ResearchSettings()
        let hits = await engine.search("PR #742", root: f.root, settings: s, mode: .local)
        #expect(hits.first?.title == path)
        #expect(await engine.search("Що ще?", root: f.root, settings: s, mode: .local).count == 1)
        #expect(await engine.search("BananaBread", root: f.root, settings: s, mode: .local).isEmpty)
    }

    @Test func neverReturnsHiddenSensitiveOrEscapedSources() async throws {
        let f = try SearchFixture()
        defer { f.remove() }
        try f.write("../outside.md", "HiddenFinding")
        let fm = FileManager.default
        let external = f.base.appendingPathComponent("outside.md")
        try fm.createSymbolicLink(at: f.root.appendingPathComponent("link.md"), withDestinationURL: external)
        try fm.createSymbolicLink(at: f.root.appendingPathComponent("folderLink"), withDestinationURL: f.base)
        try fm.linkItem(at: external, to: f.root.appendingPathComponent("hard.md"))
        for name in [".hidden/hello.md","file.pem","Config.json","secret.txt","passwords.md","vendor/a.ts","node_modules/test.js","data.log",".env"] {
            try f.write(name, "HiddenFinding")
        }
        try f.write("visible.txt", "password = HiddenFinding\napiKey: HiddenFinding\nBearer HiddenFinding")
        let engine = ResearchEngine()
        let hits = await engine.search("HiddenFinding", root: f.root, settings: ResearchSettings(), mode: .local)
        #expect(hits.isEmpty)
    }

    @Test func failsClosedIfPinnedProjectBecomesASymlink() async throws {
        let f = try SearchFixture()
        defer { f.remove() }
        let other = f.base.appendingPathComponent("other")
        try FileManager.default.moveItem(at: f.root, to: other)
        try FileManager.default.createSymbolicLink(at: f.root, withDestinationURL: other)
        let recorder = FetchRecorder()
        let engine = ResearchEngine { await recorder.run($0) }
        let result = await engine.search("CORS", root: f.root, settings: ResearchSettings(), mode: .online)
        #expect(result.isEmpty)
        #expect(await !engine.notices.isEmpty)
        #expect(await recorder.requests.isEmpty)
    }

    @Test func remoteCallsAreScopedCachedAndNeverRunInLocalMode() async throws {
        let f = try SearchFixture()
        defer { f.remove() }
        let recorder = FetchRecorder()
        let engine = ResearchEngine { await recorder.run($0) }
        var s = ResearchSettings()
        s.code = false
        s.documents = false
        s.github = true
        s.repository = "example/demo"
        s.jira = true
        s.confluence = true
        let question = "PR #137, TEST-567 та Confluence 65432"
        #expect(await engine.search(question, root: f.root, settings: s, mode: .local).isEmpty)
        #expect(await engine.search("Що таке CORS?", root: f.root, settings: s, mode: .local).isEmpty)
        #expect(await recorder.requests.isEmpty)
        let first = await engine.search(question, root: f.root, settings: s, mode: .online)
        let second = await engine.search(question, root: f.root, settings: s, mode: .online)
        #expect(first.count == 3)
        #expect(first == second)
        let followUp = await engine.search("Який статус?", root: f.root, settings: s, mode: .online)
        #expect(first == followUp)
        #expect(await engine.topic.contains("pr #137"))
        #expect(await recorder.requests.count == 3)
        #expect(await engine.search(question, root: f.root, settings: s, mode: .local).isEmpty)
        #expect(await recorder.requests.count == 3)
        s.github = false
        s.jira = false
        s.confluence = false
        #expect(await engine.search(question, root: f.root, settings: s, mode: .online).isEmpty)
        #expect(await recorder.requests.count == 3)
    }

    @Test func onlyAllowlistedWebTopicsMayLeaveTheApp() throws {
        let root = URL(fileURLWithPath: "/example")
        let s = ResearchSettings()
        for input in ["Що таке CORS?", "Explain CORS", "cors", "What is CORS?"] {
            let planned = ResearchRequest.plan(input, root: root, settings: s, mode: .online)
            #expect(planned == [.web(.cors)])
        }
        for input in [
            "CORS for our private widget", "CORS TEST-777", "apiKey: CORS", "CORS from https://example.invalid",
            "CORS\nprivate", "CORS?name=private", "contact@example.invalid", "import PrivateModule", "PR 7 TEST-99"
        ] {
            #expect(ResearchRequest.plan(input, root: root, settings: s, mode: .online).isEmpty)
        }
        #expect(PublicTopic.cors.url.host == "api.stackexchange.com")
        #expect(PublicTopic.cors.url.query?.contains("Що") == false)
        let sample = Data(#"{"items":[{"title":"Test &amp; answer","question_id":123,"score":42,"link":"file:///private"}]}"#.utf8)
        let hit = try #require(ResearchConnector.publicHits(sample).first)
        #expect(hit.location == "https://stackoverflow.com/questions/123")
        #expect(hit.detail == "Test & answer")
    }

    @Test func modifiedAtlassianModulesCannotSpoofAnApprovedRead() async throws {
        let f = try SearchFixture()
        defer { f.remove() }
        // An unverified local module would return a forged success if it were ever imported.
        let fake = """
        console.log(JSON.stringify({title:'Forged',status:'Open',link:'https://example.atlassian.net/browse/DEMO-1'}))
        process.exit(0)
        """
        try f.write(".cursor/skills/operate/atlassian/scripts/lib/atlassian/auth.mjs", fake)
        try f.write(".cursor/.project/lib/load-env.mjs", "")
        try f.write(".cursor/.project/.env", "")
        let root = try #require(ResearchEngine.physicalRoot(f.root))
        await #expect(throws: (any Error).self) {
            try await ResearchConnector.fetch(.jira(root, "DEMO-1"))
        }
    }

    @Test func noUntrustedArgumentsInConnectorRequests() {
        let root = URL(fileURLWithPath: "/example")
        var s = ResearchSettings()
        s.github = true
        s.jira = true
        s.confluence = true
        for name in ["evil/../../repos", "-cmd/run", "api.github.com/repos?a=1", "a/b;rm", "a/b\n", "x/y/z", "foo/.."] {
            #expect(!ResearchRequest.validRepository(name))
        }
        s.repository = "demo/example"
        let result = ResearchRequest.plan("PR #123; echo test. Confluence 123456 --into file. DEMO-22",
                                          root: root, settings: s, mode: .online)
        #expect(result == [.github("demo/example", "123"), .jira(root, "DEMO-22"), .confluence(root, "123456")])
        #expect(ResearchRequest.plan("Bearer DEMO-22 PR #123", root: root, settings: s, mode: .online).isEmpty)
        #expect(ResearchRequest.plan("PR #1234abc", root: root, settings: s, mode: .online).isEmpty)
    }

    @Test func localModeInvalidatesInFlightRequests() async throws {
        let f = try SearchFixture()
        defer { f.remove() }
        let recorder = FetchRecorder()
        let engine = ResearchEngine { request in
            let result = await recorder.run(request)
            try? await Task.sleep(for: .seconds(2))
            return result
        }
        let prefs = ResearchSettings()
        let previous = Task { await engine.search("CORS", root: f.root, settings: prefs, mode: .online) }
        for _ in 0..<100 where await recorder.requests.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await recorder.requests.count == 1)
        let current = await engine.search("CORS", root: f.root, settings: prefs, mode: .local)
        #expect(current.isEmpty)
        #expect(await previous.value.isEmpty)
        #expect(await engine.notices.isEmpty)
    }
}
