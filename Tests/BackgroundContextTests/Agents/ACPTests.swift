import Foundation
import Testing
@testable import BackgroundContext

@Suite("ACP v1 isolated session")
struct ACPTests {
    typealias Object = [String: Any]

    private func json(_ value: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }

    private func decode(_ data: Data?) throws -> Object {
        let frame = try #require(data)
        #expect(frame.last == 10)
        #expect(frame.filter { $0 == 10 }.count == 1)
        return try #require(JSONSerialization.jsonObject(with: frame) as? Object)
    }

    private func result(_ id: Int, _ object: Object) throws -> Data {
        try json(["jsonrpc": "2.0", "id": id, "result": object])
    }

    private func start(close: Bool = false, writable: Bool = false) throws -> ACPTurn {
        var peer = ACPTurn(cwd: "/tmp/acp-fixture", prompt: "Test\nsecond line", allowEdits: writable)
        let initFrame = try decode(peer.initialize())
        #expect(initFrame["method"] as? String == "initialize")
        let config = try #require(initFrame["params"] as? Object)
        let caps = try #require(config["clientCapabilities"] as? Object)
        #expect(caps["terminal"] as? Bool == false)
        #expect((caps["fs"] as? Object)?["writeTextFile"] as? Bool == false)
        let sessionCaps: Object = close ? ["close": Object()] : [:]
        let initResult: Object = ["protocolVersion": 1, "agentCapabilities": ["sessionCapabilities": sessionCaps]]
        let newFrame = try decode(peer.accept(result(1, initResult)))
        #expect(newFrame["method"] as? String == "session/new")
        let options = try #require(newFrame["params"] as? Object)
        #expect(options["cwd"] as? String == "/tmp/acp-fixture")
        #expect((options["mcpServers"] as? [Object])?.isEmpty == true)
        let prompt = try decode(peer.accept(result(2, ["sessionId": "s1"])))
        #expect(prompt["method"] as? String == "session/prompt")
        let params = try #require(prompt["params"] as? Object)
        let parts = try #require(params["prompt"] as? [Object])
        #expect(params["sessionId"] as? String == "s1")
        #expect(parts.first?["text"] as? String == "Test\nsecond line")
        return peer
    }

    private func update(_ text: String, kind: String = "agent_message_chunk", session: String = "s1") throws -> Data {
        let part: Object = ["sessionUpdate": kind, "content": ["type": "text", "text": text]]
        let params: Object = ["sessionId": session, "update": part]
        return try json(["jsonrpc": "2.0", "method": "session/update", "params": params])
    }

    @Test func fakeSessionOnlyUsesItsOwnVisibleContent() throws {
        var peer = try start(close: true)
        _ = try peer.accept(update("untrusted", session: "different"))
        _ = try peer.accept(update("private", kind: "agent_thought_chunk"))
        _ = try peer.accept(update("Привіт, "))
        _ = try peer.accept(update("світе!"))
        #expect(peer.answer == "Привіт, світе!")
        #expect(!peer.progress.contains("Привіт"))
        let close = try decode(peer.accept(result(3, ["stopReason": "end_turn"])))
        #expect(close["method"] as? String == "session/close")
        #expect(peer.cancelFrame == nil)
        _ = try peer.accept(result(4, [:]))
        #expect(peer.phase == .finished)
        var noClose = try start()
        _ = try noClose.accept(update("Hello"))
        let final = try noClose.accept(result(3, ["stopReason": "end_turn"]))
        #expect(final == nil && noClose.phase == .finished)
    }

    @Test func handshakeWithoutSessionAndNoPrompt() throws {
        var peer = ACPTurn(cwd: "/private/tmp", prompt: nil, allowEdits: false)
        let next = try peer.accept(result(1, ["protocolVersion": 1]))
        #expect(next == nil && peer.phase == .finished)
        #expect(peer.answer.contains("ACP v1") && peer.cancelFrame == nil)
    }

    @Test func cancellationIncompleteAndLoginAreDistinct() throws {
        var peer = try start()
        let frame = try decode(peer.cancelFrame)
        #expect(frame["method"] as? String == "session/cancel")
        #expect(frame["id"] == nil)
        #expect((frame["params"] as? Object)?["sessionId"] as? String == "s1")
        #expect(throws: CancellationError.self) { try peer.accept(result(3, ["stopReason": "cancelled"])) }
        #expect(throws: ACPFailure.incomplete) { try peer.accept(result(3, ["stopReason": "max_tokens"])) }
        #expect(throws: ACPFailure.incomplete) { try peer.accept(result(3, ["stopReason": "end_turn"])) }
        let denied = try json(["jsonrpc": "2.0", "id": 3, "error": ["code": -32000, "message": "redact-me"] as Object])
        #expect(throws: ACPFailure.loginRequired) { try peer.accept(denied) }
        #expect(!ACPFailure.loginRequired.localizedDescription.contains("redact-me"))
    }

    @Test func noShellBridgeOrBroadGrants() throws {
        func request(_ kind: String, path: String, session: String = "s1") throws -> Data {
            let params: Object = ["sessionId": session, "toolCall": ["kind": kind, "locations": [["path": path]]] as Object,
                "options": [["kind": "allow_always", "optionId": "forever"], ["kind": "reject_once", "optionId": "reject"],
                            ["kind": "allow_once", "optionId": "limited"]]]
            return try json(["jsonrpc": "2.0", "method": "session/request_permission", "id": "p1", "params": params])
        }
        func selection(_ data: Data?) throws -> String? {
            let response = try decode(data)
            let decision = try #require(response["result"] as? Object)
            return (decision["outcome"] as? Object)?["optionId"] as? String
        }
        var peer = try start(writable: true)
        let file = "/tmp/acp-fixture/draft.md"
        let scoped = try selection(peer.accept(request("edit", path: file)))
        #expect(scoped == "limited")
        for packet in try [request("execute", path: file), request("edit", path: file, session: "other"),
                           request("edit", path: "/tmp/acp-fixture/.env"), request("edit", path: "/tmp/acp-fixture/../other"),
                           request("edit", path: "/outside"), request("delete", path: file)] {
            let choice = try selection(peer.accept(packet))
            #expect(choice == "reject")
        }
        let command = try json(["jsonrpc": "2.0", "method": "terminal/create", "id": 9, "params": ["command": "never"]])
        let reply = try decode(peer.accept(command))
        #expect((reply["error"] as? Object)?["code"] as? Int == -32601)
        var denied = try start()
        let choice = try selection(denied.accept(request("edit", path: file)))
        #expect(choice == "reject")
    }

    @Test func malformedAndWrongProtocolFailClosed() throws {
        var peer = ACPTurn(cwd: "/tmp", prompt: "test", allowEdits: false)
        #expect(throws: ACPFailure.protocolError) { try peer.accept(result(1, ["protocolVersion": 2])) }
        #expect(throws: ACPFailure.protocolError) { try peer.accept(result(1, ["protocolVersion": true])) }
        #expect(throws: ACPFailure.protocolError) { try peer.accept(result(2, ["protocolVersion": 1])) }
        #expect(throws: ACPFailure.protocolError) { try peer.accept(Data("invalid".utf8)) }
        #expect(throws: AgentError.tooLarge) { try peer.accept(Data(repeating: 32, count: 1_048_577)) }
    }

    @Test func noLaunchWhenOfflineUnconfirmedOrAssistant() async throws {
        let client = ACPService(), root = URL(fileURLWithPath: "/")
        await #expect(throws: AgentError.offline) { try await client.handshake(adapter: .cursor, mode: .local) }
        for access in AccessMode.allCases {
            await #expect(throws: AgentError.offline) {
                try await client.run("test", adapter: .cursor, root: root, mode: .local, access: access,
                                     confirmed: true, onUpdate: { _ in })
            }
        }
        await #expect(throws: AgentError.executorOnly) {
            try await client.run("test", adapter: .cursor, root: root, mode: .online, access: .assistant,
                                 confirmed: true, onUpdate: { _ in })
        }
        await #expect(throws: AgentError.confirmation) {
            try await client.run("test", adapter: .cursor, root: root, mode: .online, access: .executor,
                                 confirmed: false, onUpdate: { _ in })
        }
        await client.cancel()
        await client.close()
    }
}
