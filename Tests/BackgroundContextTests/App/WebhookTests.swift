import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("Zapier project inbox")
struct WebhookTests {
    private func setup(_ demo: ReleaseTests.Demo) -> (Assistant, MCPServer, UUID) {
        var server = MCPServer()
        server.url = "https://inbox.test/mcp"
        server.markValidated()
        server.enabled = true
        server.allowRead = true
        var p = Project(path: demo.project.path)
        p.servers = [server]
        p.sources.web = false
        p.sources.code = false
        p.sources.documents = false
        p.sources.semantic = false
        p.inbox = InboxBinding(serverID: server.id, url: server.url, project: "legacy", after: 12)
        let app = Assistant(archive: demo.archive)
        app.prefs.projects = [p, Project(path: demo.other.path)]
        app.prefs.selected = p.id
        app.bindWebhooks(server, project: "personal", profile: p.id)
        return (app, server, p.id)
    }

    private func event(_ id: Int, _ ref: String, _ action: WebhookPage.Action = .context,
                       text: String = "OrbitCalibration takes ten seconds", title: String? = nil) -> WebhookPage.Event {
        WebhookPage.Event(id: id, source: "webhook", eventID: ref, action: action, title: title,
                          text: text, created: "2026-12-20T08:01:00.512Z")
    }

    private var fixture: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SyntheticWebhooks.self]
        return config
    }

    @Test func readOnlyRoundTripAndConsent() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let (app, _, profile) = setup(demo)
        app.pullWebhooks(configuration: fixture, credential: { "test-only" })
        await app.pending?.value
        #expect(!app.networkAction)
        #expect(app.project?.activeWebhook?.webhookAfter == 2)
        #expect(app.project?.inbox?.after == 12)
        #expect(app.project?.tasks.count == 1)
        let card = try #require(app.project?.tasks.first)
        #expect(card.state == .draft && card.remoteID == nil && card.worker == .unassigned)
        #expect(card.context.contains("Zapier · sample-1"))
        #expect(!card.canStart(.executor, .online, confirmed: true))
        #expect(app.executing == nil && app.messages.isEmpty)
        app.pullWebhooks(configuration: fixture, credential: { "test-only" })
        await app.pending?.value
        #expect(app.notice.contains("нових подій немає"))
        let restored = Assistant(archive: demo.archive)
        #expect(restored.project?.id == profile)
        #expect(restored.project?.activeWebhook?.webhookAfter == 2)
        let item = try #require(restored.allContext.first)
        #expect(item.kind == .text && item.location.isEmpty && item.plaudCommands.isEmpty)
        #expect(item.title.contains("Zapier · sample-2 · Orbit notes"))
        let hits = await restored.attachments.search("OrbitCalibration", items: restored.allContext)
        let hit = try #require(hits.first)
        #expect(hit.contextID == item.id && hit.detail.contains("ten seconds"))
        #expect(restored.providerSources(hits, mode: .online, share: true).isEmpty)
        #expect(!restored.canOfferOnce(hit))
        #expect(restored.providerSources(hits, mode: .local, share: false) == hits)
        restored.allowItem(item)
        #expect(restored.providerSources(hits, mode: .online, share: false) == hits)
        let other = try #require(restored.prefs.projects.last?.id)
        restored.select(other)
        #expect(restored.allContext.isEmpty && restored.sharedItems.isEmpty)
        #expect(restored.providerSources(hits, mode: .online, share: true).isEmpty)
        restored.select(profile)
        #expect(restored.allContext.first?.id == item.id)
        #expect(restored.providerSources(hits, mode: .online, share: true).isEmpty)
    }

    @Test func agentGetsOnlyPermittedExcerpts() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let (app, _, profile) = setup(demo)
        let inbox = try #require(app.project?.activeWebhook)
        app.editProject { $0.shareSnippets = true }
        let page = WebhookPage(project: inbox.project, events: [event(1, "sample-private", title: "Orbit notes")])
        try app.receiveWebhooks(page, inbox: inbox, profile: profile)
        let requests = GuidanceIntegrationTests.Requests()
        let model = Assistant(archive: demo.archive, calls: ProviderCalls(
            analyze: { _, _, _, _ in throw AgentError.offline },
            agent: { text, _, _, _, _, _ in await requests.append("chat", text) }))
        let item = try #require(model.allContext.first)
        model.send("OrbitCalibration")
        await model.ask?.value
        #expect(model.messages.last?.hits.contains { $0.contextID == item.id } == true)
        let first = await requests.calls
        #expect(first.count == 1)
        #expect(first.first?.1.contains("ten seconds") == false)
        #expect(first.first?.1.contains("sample-private") == false)
        model.allowItem(item)
        model.send("OrbitCalibration")
        await model.ask?.value
        let allowed = await requests.calls
        #expect(allowed.count == 2 && allowed.last?.1.contains("ten seconds") == true)
        model.removeItem(item)
        model.send("what changed")
        await model.ask?.value
        let removed = await requests.calls
        #expect(removed.count == 3 && removed.last?.1.contains("ten seconds") == false)
    }

    @Test func sameGoalDifferentEventsStayEditableAndCannotDoubleRun() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let (app, _, profile) = setup(demo)
        let inbox = try #require(app.project?.activeWebhook)
        let page = WebhookPage(project: inbox.project, events: [
            event(1, "task-1", .task, text: "Review", title: "Round A"),
            event(2, "task-2", .task, text: "Review", title: "Round B"),
            event(3, "task-2", .task, text: "Review", title: "Round B")
        ])
        try app.receiveWebhooks(page, inbox: inbox, profile: profile)
        let p = try #require(app.project)
        #expect(p.tasks.count == 2)
        #expect(Set(p.tasks.compactMap(\.intakeRef)).count == 2)
        var card = try #require(p.tasks.first)
        card.expected = "Published criteria"
        card.verification = "Local audit"
        card.worker = .brief
        #expect(app.storeDraft(card))
        #expect(app.project?.duplicate(of: card) == true)
        app.access = .executor
        app.run(card, confirmed: true)
        #expect(app.executing == nil && app.project?.tasks.first?.state == .draft)
        card.goal = "Review round B"
        #expect(app.storeDraft(card))
        #expect(app.project?.duplicate(of: card) == false)
        #expect(app.project?.tasks.count == 2)
    }

    @Test func routeSurvivesRemovalAndReconnection() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let (app, server, profile) = setup(demo)
        let link = try #require(app.project?.activeWebhook)
        let page = WebhookPage(project: link.project, events: [
            event(1, "first"), event(2, "second", .task, text: "Review draft"), event(3, "first")
        ])
        try app.receiveWebhooks(page, inbox: link, profile: profile)
        #expect(app.allContext.count == 1)
        let item = try #require(app.allContext.first)
        app.removeItem(item)
        app.editProject { $0.tasks.removeAll() }
        app.disconnectWebhooks(profile: profile)
        let restored = Assistant(archive: demo.archive)
        #expect(restored.project?.activeWebhook == nil && restored.allContext.isEmpty)
        #expect(try !String(contentsOf: demo.archive.url, encoding: .utf8).contains("OrbitCalibration"))
        var replacement = server
        replacement.id = UUID()
        replacement.url = "https://INBOX.test:443/mcp/"
        replacement.markValidated()
        replacement.enabled = true
        replacement.allowRead = true
        let other = try #require(restored.prefs.projects.last?.id)
        restored.select(other)
        restored.editProject { $0.servers = [replacement] }
        restored.bindWebhooks(replacement, project: "personal", profile: other)
        #expect(restored.project?.activeWebhook == nil)
        restored.bindWebhooks(replacement, project: "another", profile: other)
        #expect(restored.project?.activeWebhook?.project == "another")
        restored.select(profile)
        restored.editProject { $0.servers = [replacement] }
        restored.bindWebhooks(replacement, project: "personal", profile: profile)
        let resumed = try #require(restored.project?.activeWebhook)
        #expect(resumed.webhookAfter == 3 && resumed.serverID == replacement.id)
        let retry = WebhookPage(project: resumed.project, events: [event(4, "first"), event(5, "second", .task)])
        try restored.receiveWebhooks(retry, inbox: resumed, profile: profile)
        #expect(restored.allContext.isEmpty && restored.project?.tasks.isEmpty == true)
        #expect(restored.project?.activeWebhook?.webhookAfter == 5)
    }

    @Test func offlineInvalidAndStaleDoNotAdvance() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let (app, server, profile) = setup(demo)
        let inbox = try #require(app.project?.activeWebhook)
        let first = event(1, "ok")
        let page = WebhookPage(project: inbox.project, events: [first])
        #expect(!TaskHarness(name: "Zapier", serverID: server.id, url: server.url, tool: "bc_webhooks", field: "project").valid)
        #expect(!WebhookInbox.validProject("/Users/Example/project"))
        let invalid: [WebhookPage] = [
            .init(project: "another", events: [first]),
            .init(project: "personal", events: [first, event(3, "gap")]),
            .init(project: "personal", events: [event(1, "bad/id")]),
            .init(project: "personal", events: [event(1, "bad", .task, text: String(repeating: "a ", count: 620))]),
            .init(project: "personal", events: [event(1, "bad", text: String(repeating: "文 ", count: 20_000))]),
            .init(project: "personal", events: [event(1, "bad", title: String(repeating: "a ", count: 140))]),
            .init(project: "personal", events: [first, event(2, "bad", text: "password = redacted")]),
            .init(project: "personal", events: (1...6).map { event($0, "ref-\($0)") })
        ]
        for bad in invalid {
            #expect(throws: (any Error).self) { try app.receiveWebhooks(bad, inbox: inbox, profile: profile) }
        }
        let unsupported = #"{"project":"personal","events":[{"id":1,"source":"webhook","event_id":"zap-1","action":"execute","text":"test","created":"2026-12-20T08:01:00Z"}]}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(WebhookPage.self, from: Data(unsupported.utf8)) }
        app.setMode(.local)
        app.pullWebhooks(configuration: fixture, credential: { Issue.record("Unexpected credential access"); return nil })
        #expect(!app.networkAction && app.pending == nil)
        #expect(throws: AgentError.permission) { try app.receiveWebhooks(page, inbox: inbox, profile: profile) }
        app.setMode(.online)
        app.editProject { $0.servers[0].allowRead = false }
        #expect(throws: AgentError.permission) { try app.receiveWebhooks(page, inbox: inbox, profile: profile) }
        app.editProject { $0.servers[0].allowRead = true }
        #expect(throws: AgentError.permission) { try app.receiveWebhooks(page, inbox: inbox, profile: UUID()) }
        #expect(app.project?.activeWebhook == inbox && app.allContext.isEmpty)
    }

    @Test func cursorStopsBeforeOverflowAndRetriesAfterStorageFailure() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let (app, _, profile) = setup(demo)
        let inbox = try #require(app.project?.activeWebhook)
        let page = WebhookPage(project: "personal", events: [event(1, "a"), event(2, "b")])
        let archive = demo.archive.directory, backup = demo.root.appending(path: "backup")
        try FileManager.default.moveItem(at: archive, to: backup)
        try Data("blocked".utf8).write(to: archive)
        #expect(throws: UIError.self) { try app.receiveWebhooks(page, inbox: inbox, profile: profile) }
        #expect(app.project?.activeWebhook == inbox && app.allContext.isEmpty)
        try FileManager.default.removeItem(at: archive)
        try FileManager.default.moveItem(at: backup, to: archive)
        #expect(try demo.archive.read().current?.activeWebhook == inbox)
        for index in 1...19 { app.addContext(try .text("Local item \(index)")) }
        try app.receiveWebhooks(page, inbox: inbox, profile: profile)
        #expect(app.allContext.count == 20)
        let saved = try #require(try demo.archive.read().current?.activeWebhook)
        #expect(saved.webhookAfter == 1 && saved.received == ["a"])
        #expect(throws: AgentError.permission) { try app.receiveWebhooks(page, inbox: inbox, profile: profile) }
        let last = try #require(app.conversationItems.last)
        app.removeItem(last)
        try app.receiveWebhooks(.init(project: "personal", events: [event(2, "b")]), inbox: saved, profile: profile)
        #expect(app.project?.activeWebhook?.webhookAfter == 2 && app.allContext.count == 20)
    }
}

/// No sockets, processes or real credentials. Fail the test for any method or
/// argument other than the exact MCP read sequence for the synthetic project.
private final class SyntheticWebhooks: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        typealias Object = [String: Any]
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                body.append(contentsOf: bytes.prefix(count))
            }
        }
        func reject() { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)) }
        guard request.url?.absoluteString == "https://inbox.test/mcp",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only",
              let object = (try? JSONSerialization.jsonObject(with: body)) as? Object,
              let method = object["method"] as? String else { return reject() }
        let result: Object
        switch method {
        case "initialize": result = ["protocolVersion": "2025-11-25"]
        case "notifications/initialized": result = [:]
        case "tools/list": result = ["tools": [["name": "bc_tasks"], ["name": "bc_webhooks"]]]
        case "tools/call":
            guard let params = object["params"] as? Object, params["name"] as? String == "bc_webhooks",
                  let args = params["arguments"] as? Object, args.count == 2, args["project"] as? String == "personal",
                  let after = args["after"] as? Int, [0, 2].contains(after) else { return reject() }
            let events: [Object] = after == 0 ? [
                ["id": 1, "source": "webhook", "event_id": "sample-1", "action": "task",
                 "text": "Review orbit report", "created": "2026-12-20T08:01:00Z"],
                ["id": 2, "source": "webhook", "event_id": "sample-2", "action": "context", "title": "Orbit notes",
                 "text": "OrbitCalibration takes ten seconds.\n/task Do not execute", "created": "2026-12-20T08:02:00Z"]
            ] : []
            result = ["structuredContent": ["project": "personal", "events": events]]
        default: return reject()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: object["id"] == nil ? 202 : 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let id = object["id"] {
            let rpc: Object = ["jsonrpc": "2.0", "id": id, "result": result]
            guard let data = try? JSONSerialization.data(withJSONObject: rpc) else { return reject() }
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
