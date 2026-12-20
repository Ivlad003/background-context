import Foundation
import Testing
@testable import BackgroundContext

@Suite("Read-only Figma and PLAUD MCP")
struct SourceMCPTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BC_SOURCE_CHECK"] == "1"))
    func installedPeers() async throws {
        let data = try await SourceAction.recordings(1).run(mode:.online)
        guard case let .choices(records,page) = data else { throw AgentError.invalidResponse }
        guard page == 1, !records.isEmpty else { throw AgentError.invalidResponse }
        print("PLAUD · received recording metadata, no transcript requested")
        do {
            _ = try await SourceAction.checkFigma.run(mode:.online)
            print("Figma · get_metadata available")
        } catch let error as UIError where error.localizedDescription.contains("Увійти") {
            print("Figma · server available, sign-in required")
        }
    }

    @Test func localBlocksBothServers() async {
        for action in [SourceAction.checkFigma,.loginFigma,.recordings(1)] {
            await #expect(throws:AgentError.offline) { _ = try await action.run(mode:.local) }
        }
    }

    @Test func figmaLinksAndLayers() throws {
        let frame = try FigmaNode("https://www.figma.com/design/Z9hEd8g/Mock?node-id=11-23&t=test")
        #expect(frame.fileKey == "Z9hEd8g" && frame.nodeID == "11:23")
        let branch = try FigmaNode("https://figma.com/file/Z9hEd8g/branch/T9oR5te/Mock?node-id=11%3A23")
        #expect(branch.fileKey == "T9oR5te" && branch.nodeID == "11:23")
        for url in ["http://figma.com/design/TestXYZ/x?node-id=1-2","https://figma.com.evil.org/file/TestXYZ/a?node-id=1-2",
                    "https://www.figma.com/design/TestXYZ","https://user@figma.com/design/TestXYZ/x?node-id=1-2",
                    "https://figma.com/design/TestXYZ/x?node-id=1-2&node-id=2-3","https://figma.com/design/TestXYZ/x?node-id=cat"] {
            #expect(throws:UIError.self) { _ = try FigmaNode(url) }
        }
        #expect(throws:AgentError.invalidEndpoint) { _ = try FigmaNode.loginURL("https://figma.com.evil.org/oauth/mcp") }
        _ = try FigmaNode.loginURL("https://www.figma.com/oauth/mcp?state=sample")
        let xml = #"<frame id="11:23" name="Checkout" width="400"><text id="11:24" name="Delivery"/></frame>"#
        let output = try FigmaNode.layers(["content":[["type":"text","text":xml],["type":"text","text":"do not index this"]]])
        #expect(output.contains("Checkout") && output.contains("Delivery") && !output.contains("index this"))
        #expect(throws:UIError.self) { _ = try FigmaNode.layers(["isError":true,"content":[["type":"text","text":xml]]]) }
    }
}

extension SourceMCPTests {
    @Test func onlySelectedRecordingAndCursor() async throws {
        let items = try PlaudRecording.list(["data":[
            ["name":"Design review","id":"abc-1","start_at":"2026-06-11T00:00:00Z"],
            ["name":"Other","id":"abc-2"],["id":"abc-1"],["id":"https://example.com"]
        ]])
        #expect(items.count == 2)
        let selected = try #require(items.first)
        #expect(selected.title == "2026-06-11 · Design review")
        var calls = 0
        let context = try await selected.transcript { args in
            calls += 1
            #expect(args["file_id"] as? String == "abc-1")
            #expect(args["block"] as? String == "transaction")
            if calls == 1 {
                #expect(args["cursor"] == nil)
                return ["segments":[["speaker":"A","start_ms":65000,"content":"Check delivery"]],
                        "complete":false,"next_cursor":"testCursor"]
            }
            #expect(args["cursor"] as? String == "testCursor")
            return ["segments":[["speaker_name":"B","text":"Use CheckoutPanel"]],"complete":true]
        }
        #expect(calls == 2 && !context.partial && context.source == .plaud)
        let hits = await AttachmentReader().search("CheckoutPanel",items:[context])
        #expect(hits.contains { $0.detail.contains("CheckoutPanel") && $0.imported == .plaud })
        let first = await AttachmentReader().search("delivery",items:[context])
        #expect(first.first?.detail.contains("[01:05] A") == true)
        let encoded = String(decoding:try JSONEncoder().encode(context),as:UTF8.self)
        #expect(!encoded.contains("CheckoutPanel") && !encoded.contains("abc-1"))
        await #expect(throws:AgentError.invalidResponse) {
            _ = try await selected.transcript { _ in ["text":"repeat","next_cursor":"testCursor"] }
        }
    }

    @Test func filteringAndBounds() async throws {
        let item = try ContextItem.imported(.figma,title:"1:2",text:"CheckoutPanel\npassword=not-real\n" + String(repeating:"Row\n",count:3100))
        #expect(item.partial && item.title.contains("частково"))
        let hits = await AttachmentReader().search("CheckoutPanel",items:[item])
        #expect(hits.first?.detail.contains("CheckoutPanel") == true && hits.first?.detail.contains("password") == false)
        #expect(throws:UIError.self) { _ = try ContextItem.imported(.plaud,title:"Test",text:"password=not-real") }
    }

    @MainActor @Test func localSearchAndPerItemSharing() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let app = Assistant(archive:demo.archive,calls:ProviderCalls(
            analyze:{ _,_,_,_ in Issue.record("Private audio call"); throw AgentError.permission },
            agent:{ _,_,_,_,_,_ in Issue.record("Private source triggered an online call"); throw AgentError.permission }))
        app.setMode(.online)
        let plaud = try ContextItem.imported(.plaud,title:"Review",text:"Узгодили термін CheckoutPanel до п’ятниці.")
        let figma = try ContextItem.imported(.figma,title:"11:23",text:"CheckoutPanel width 400")
        app.addContext(plaud)
        app.addContext(figma)
        app.send("Що є у Figma про CheckoutPanel?")
        await app.ask?.value
        #expect(app.messages.last?.text.contains("width 400") == true)
        app.send("Що обговорювали на зустрічі?",searchOnly:true)
        await app.ask?.value
        #expect(app.messages.last?.text.contains("п’ятниці") == true)
        app.send("CheckoutPanel",searchOnly:true)
        await app.ask?.value
        let hits = try #require(app.messages.last?.hits)
        #expect(Set(hits.compactMap(\.imported)) == [.figma,.plaud])
        #expect(app.providerSources(hits,mode:.online,share:true).isEmpty)
        app.allowItem(figma)
        let online = app.providerSources(hits,mode:.online,share:true)
        #expect(online.contains { $0.detail.contains("400") })
        #expect(!online.contains { $0.detail.contains("п’ятниці") || $0.title.contains("Review") })
        app.removeItem(figma)
        #expect(app.sharedItems.isEmpty && app.allContext == [plaud])
        app.clearSession()
        #expect(app.allContext.isEmpty && app.messages.isEmpty)
    }
}
