import Foundation
import Testing
@testable import BackgroundContext

@Suite("Agent authorization and isolation")
struct AgentTests {
    @Test func noCLIInLocalModeOrWithoutConfirmation() async {
        let root = URL(fileURLWithPath: "/")
        for agent in LocalAgent.allCases {
            for access in AccessMode.allCases {
                await #expect(throws: AgentError.offline) {
                    try await AgentService.run("Test", agent: agent, root: root, mode: .local, access: access, confirmed: true)
                }
            }
            await #expect(throws: AgentError.confirmation) {
                try await AgentService.run("Test", agent: agent, root: root, mode: .online, access: .executor, confirmed: false)
            }
        }
        await #expect(throws: AgentError.executorOnly) {
            try await AgentService.run("Test", agent: .cursor, root: root, mode: .online, access: .assistant, confirmed: true)
        }
    }

    @Test func cliArgumentsRestrictTools() throws {
        let url = URL(fileURLWithPath: "/example")
        let claude = try LocalAgent.claude.arguments(access: .assistant, executable: url)
        #expect(claude.contains("--safe-mode") && claude.contains("--restricted") && claude.contains("--strict-mcp-config"))
        let index = try #require(claude.firstIndex(of: "--tools"))
        #expect(claude[index + 1] == "")
        let codex = try LocalAgent.codex.arguments(access: .assistant, executable: url)
        #expect(codex.contains("--ignore-user-config") && codex.contains("read-only") && codex.contains("--ephemeral"))
        #expect(codex.joined(separator: " ").contains("--disable shell_tool"))
        #expect(codex.joined(separator: " ").contains("--disable hooks"))
        #expect(codex.last == "-")
        #expect(throws: AgentError.executorOnly) { try LocalAgent.cursor.arguments(access: .assistant, executable: url) }
    }

    @Test func sandboxDeniesProjectAccessAndChildren() async throws {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent("test-\(UUID())", isDirectory: true)
        let nested = temporary.appendingPathComponent("nested", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporary) }
        let sample = nested.appendingPathComponent("sample.txt")
        try Data("safe".utf8).write(to: sample)
        let secret = nested.appendingPathComponent(".env")
        try Data("fictional".utf8).write(to: secret)
        let marker = temporary.appendingPathComponent("blocked")
        func run(_ path: String, _ args: [String], _ mode: AccessMode = .assistant, input: Data = Data()) async throws -> String {
            try await AgentRunner().run(binary: URL(fileURLWithPath: path), arguments: args, agent: .codex,
                                        root: temporary, access: mode, input: input)
        }
        await #expect(throws: AgentError.failed) { try await run("/bin/cat", [sample.path]) }
        await #expect(throws: AgentError.failed) { try await run("/usr/bin/touch", [marker.path]) }
        #expect(!fm.fileExists(atPath: marker.path))
        await #expect(throws: AgentError.failed) { try await run("/usr/bin/env", ["/bin/echo", "forbidden"]) }
        let allowed = try await run("/bin/cat", [sample.path], .executor)
        #expect(allowed == "safe")
        await #expect(throws: AgentError.failed) { try await run("/bin/cat", [secret.path], .executor) }
        let payload = String(repeating: "аб", count: 50_000)
        let result = try await run("/bin/cat", [], input: Data(payload.utf8))
        #expect(result.utf8.count == payload.utf8.count && result == payload)
    }

    @Test func cancelledProcessLeavesNoResponse() async throws {
        let job = Task {
            try await AgentRunner().run(binary: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"], agent: .claude,
                                         root: URL(fileURLWithPath: "/"), access: .assistant, input: Data())
        }
        try await Task.sleep(for: .milliseconds(100))
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
    }
}

@Suite("MCP configuration and dispatch")
struct MCPTests {
    private var server: MCPServer {
        var value = MCPServer()
        value.name = "Example"
        value.url = "https://example.test/w/sample/mcp"
        value.markValidated()
        value.enabled = true
        value.allowRead = true
        value.allowWrite = true
        return value
    }

    @Test func endpointChangeRevokesAccess() throws {
        var value = try JSONDecoder().decode(MCPServer.self, from: JSONEncoder().encode(server))
        #expect(value.isValidated && value.enabled)
        value.url = "https://example.invalid/mcp"
        #expect(!value.enabled && !value.isValidated && !value.allowRead && !value.allowWrite)
        #expect(throws: AgentError.permission) { try MCPClient(server: value, mode: .online, action: .read) }
        for unsafe in ["http://example.test/mcp", "https://name:fictional@example.test/mcp",
                       "https://example.test/mcp?key=fictional", "file:///tmp/example",
                       "https://example.test/mcp#fictional", "https://example.test/token/fictional",
                       "https://example.test/sk-fictionalkey", "https://example.test/%2fsecret"] {
            value.url = unsafe
            #expect(value.endpoint == nil)
            #expect(throws: AgentError.invalidEndpoint) { try MCPClient(server: value, mode: .online, action: .validate) }
            let data = try JSONEncoder().encode(value)
            #expect(!String(decoding: data, as: UTF8.self).contains("fictional"))
        }
    }

    @Test func importsRemainUntrustedAndNeverPersistHeaders() throws {
        let json = """
        {"mcpServers":{"Remote":{"url":"https://example.test/mcp","headers":{"Authorization":"Bearer fictional"},"enabled":true},
          "Stdio":{"command":"fictional","args":["fictional"],"env":{"TOKEN":"fictional"}},
          "Unsafe":{"url":"https://example.test/mcp?api_key=fictional"}}}
        """
        let imported = try AgentService.importServers(json)
        #expect(imported.count == 3)
        #expect(imported.filter { $0.endpoint != nil }.count == 1)
        #expect(imported.allSatisfy { !$0.enabled && !$0.allowRead && !$0.allowWrite && !$0.isValidated })
        let encoded = try JSONEncoder().encode(imported)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("fictional"))
        let toml = """
        [mcp_servers.multica]
        url = "https://example.test/mcp" # URL
        bearer_token_env_var = "fictional"
        [mcp_servers.other]
        command = "fictional"
        """
        let parsed = try AgentService.importServers(toml)
        #expect(parsed.first?.name == "multica" && parsed.first?.url == "https://example.test/mcp")
        #expect(parsed.count == 2 && parsed.last?.url == "")
        let yaml = try AgentService.importServers("mcpServers:\n  dev:\n    url: http://127.0.0.1:4444/mcp")
        #expect(yaml.first?.url == "http://127.0.0.1:4444/mcp")
    }

    @Test func noUnexpectedMCPCalls() async throws {
        let value = server
        await #expect(throws: AgentError.offline) { try await AgentService.validate(value, mode: .local) }
        await #expect(throws: AgentError.offline) { try await AgentService.listAgents(value, mode: .local) }
        await #expect(throws: AgentError.offline) { try await AgentService.status("EX-1", server: value, mode: .local) }
        await #expect(throws: AgentError.offline) {
            try await AgentService.createTask("test", assignee: "a", server: value, mode: .local, access: .executor, confirmed: true)
        }
        await #expect(throws: AgentError.confirmation) {
            try await AgentService.createTask("test", assignee: "a", server: value, mode: .online, access: .assistant, confirmed: true)
        }
        await #expect(throws: AgentError.confirmation) {
            try await AgentService.createTask("test", assignee: "a", server: value, mode: .online, access: .executor, confirmed: false)
        }
        var readOnly = value
        readOnly.allowWrite = false
        #expect(throws: AgentError.permission) {
            try MCPClient(server: readOnly, mode: .online, action: .create, access: .executor, confirmed: true)
        }
        let validation = try MCPClient(server: value, mode: .online, action: .validate)
        await #expect(throws: AgentError.permission) { try await validation.create("test", assignee: "a") }
    }

    @Test func multicaViaInMemoryProtocol() async throws {
        func client(_ action: MCPClient.Action) throws -> MCPClient {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [FixtureProtocol.self]
            return try MCPClient(server: server, mode: .online, action: action, access: .executor, confirmed: true,
                                 configuration: config, credential: { "test-example" })
        }
        let agents = try await client(.read).agents()
        #expect(agents == [RemoteAgent(id: "a1", name: "Sample")])
        let id = try await client(.create).create("Test draft", assignee: "a1")
        #expect(id == "EX-1")
        let status = try await client(.read).status(id)
        #expect(status == "in_progress")
        await #expect(throws: AgentError.uncertain) { try await client(.create).create("No ID", assignee: "a1") }
        await #expect(throws: AgentError.invalidResponse) { try await client(.read).status("EX-2") }
    }
}

private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        typealias Object = [String: Any]
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        guard request.url?.host == "example.test", request.value(forHTTPHeaderField: "Authorization") == "Bearer test-example",
              let object = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              let method = object["method"] as? String,
              method == "initialize" || request.value(forHTTPHeaderField: "Mcp-Session-Id") == "session-id" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let params = object["params"] as? Object ?? [:]
        var result: Object = [:]
        switch method {
        case "initialize": result = ["protocolVersion": "2025-11-25"]
        case "tools/list":
            result = ["tools": ["list_agents_and_squads", "create_issue", "get_issue"].map { ["name": $0] }]
        case "tools/call":
            let args = params["arguments"] as? Object ?? [:]
            switch params["name"] as? String {
            case "list_agents_and_squads":
                result = ["content": [["type": "text", "text": #"{"agents":[{"id":"a1","name":"Sample"}]}"#]]]
            case "create_issue":
                if args["assignee_type"] as? String == "agent", args["assignee_id"] as? String == "a1",
                   args["status"] as? String == "todo", args["description"] as? String == "Test draft" {
                    result = ["structuredContent": ["issue": ["identifier": "EX-1"]]]
                }
            case "get_issue":
                if args["include_comments"] as? Bool == false {
                    result = ["structuredContent": ["issue": ["identifier": "EX-1", "status": "in_progress"]]]
                }
            default: break
            }
        default: break
        }
        let sse = method == "tools/list"
        let headers = ["Content-Type": sse ? "text/event-stream" : "application/json", "Mcp-Session-Id": "session-id"]
        let response = HTTPURLResponse(url: request.url!, statusCode: object["id"] == nil ? 202 : 200,
                                       httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let id = object["id"] {
            let rpc: Object = ["jsonrpc": "2.0", "id": id, "result": result]
            let payload = try! JSONSerialization.data(withJSONObject: rpc)
            client?.urlProtocol(self, didLoad: sse ? Data("data: ".utf8) + payload + Data("\r\n\r\n".utf8) : payload)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
