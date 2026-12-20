import Foundation

private final class NoMCPRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Single-operation Streamable HTTP client. No generic tool invocation from prompts or imported configuration.
final class MCPClient {
    typealias Object = [String: Any]
    enum Action: Equatable { case validate, read, create }
    let endpoint: URL
    private let serverID: UUID
    let action: Action
    private let credential: () throws -> String?
    private let session: URLSession
    private var sessionID: String?
    private var version = "2025-11-25"
    private var nextID = 0

    init(server: MCPServer, mode: ProcessingMode, action: Action, access: AccessMode = .assistant, confirmed: Bool = false,
         configuration: URLSessionConfiguration = .ephemeral, credential: (() throws -> String?)? = nil) throws {
        guard mode == .online else { throw AgentError.offline }
        if action == .create {
            guard access == .executor && confirmed else { throw AgentError.confirmation }
            guard server.allowWrite else { throw AgentError.permission }
        }
        if action != .validate {
            guard server.enabled && server.isValidated && server.allowRead else { throw AgentError.permission }
        }
        guard let endpoint = server.endpoint else { throw AgentError.invalidEndpoint }
        self.credential = credential ?? server.token
        self.serverID = server.id
        self.endpoint = endpoint
        self.action = action
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: NoMCPRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    private func send(_ method: String, _ params: Object, notification: Bool = false) async throws -> Object {
        try Task.checkCancellation()
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if method != "initialize" { request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let token = try credential() {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        var object: Object = ["jsonrpc": "2.0", "method": method, "params": params]
        if !notification { nextID += 1; object["id"] = nextID }
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: object)
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw AgentError.connection }
            if http.statusCode == 401 || http.statusCode == 403 { throw AgentError.authorization }
            guard (200..<300).contains(http.statusCode) else { throw AgentError.connection }
            if method == "initialize", let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
                guard !sid.isEmpty, sid.utf8.count < 2048, sid.utf8.allSatisfy({ (33...126).contains($0) })
                    else { throw AgentError.invalidResponse }
                sessionID = sid
            }
            if notification { return [:] }
            let sse = http.mimeType == "text/event-stream"
            var body = Data(), event = Data(), count = 0
            for try await byte in bytes {
                count += 1
                guard count < 1_048_576 else { throw AgentError.tooLarge }
                if sse && byte == 10 {
                    if body.last == 13 { body.removeLast() }
                    if body.isEmpty && !event.isEmpty {
                        if let result = try Self.rpc(event, expected: nextID) { return result }
                        event.removeAll(keepingCapacity: true)
                    } else if body.starts(with: "data:".utf8) {
                        event.append(contentsOf: body.dropFirst(5))
                        event.append(10)
                    }
                    body.removeAll(keepingCapacity: true)
                } else { body.append(byte) }
            }
            guard let result = try Self.rpc(sse ? event : body, expected: nextID) else { throw AgentError.invalidResponse }
            return result
        } catch let error as AgentError { throw error }
          catch is CancellationError { throw CancellationError() }
          catch { throw AgentError.connection }
    }

    static func rpc(_ data: Data, expected: Int) throws -> Object? {
        guard let value = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              value["jsonrpc"] as? String == "2.0" else { throw AgentError.invalidResponse }
        guard value["id"] as? Int == expected else { return nil }
        guard value["error"] == nil, let result = value["result"] as? Object,
              result["isError"] as? Bool != true else { throw AgentError.invalidResponse }
        return result
    }

    private(set) var inputs=[String:[String]]()
    static func singleInput(_ name:String,schema:Object) -> [String] {
        let props=schema["properties"] as? Object ?? [:]
        let required=Set(schema["required"] as? [String] ?? [])
        let automatic:Set<String>=name=="bc_submit" ? ["ref"] : []
        return props.keys.filter { key in
            let type=(props[key] as? Object)?["type"] as? String
            return (name != "bc_submit" || key=="goal") && (type==nil || type=="string") &&
                safeID(key) && !MCPServer.sensitive(key) && required.subtracting(automatic).isSubset(of:[key])
        }.sorted()
    }
    func discover() async throws -> [String] {
        inputs=[:]
        let initResult = try await send("initialize", ["protocolVersion": version, "capabilities": Object(),
            "clientInfo": ["name": "Background Context", "version": "1.0"]])
        guard let agreed = initResult["protocolVersion"] as? String,
              ["2025-03-26", "2025-06-18", "2025-11-25"].contains(agreed) else { throw AgentError.invalidResponse }
        version = agreed
        _ = try await send("notifications/initialized", [:], notification: true)
        var names = Set<String>(), params = Object()
        for _ in 0..<5 {
            let result = try await send("tools/list", params)
            guard let tools = result["tools"] as? [Object] else { throw AgentError.invalidResponse }
            for tool in tools {
                guard let name = tool["name"] as? String, Self.safeID(name) else { continue }
                if let schema=tool["inputSchema"] as? Object {inputs[name]=Self.singleInput(name,schema:schema)}
                names.insert(name)
            }
            guard let cursor = result["nextCursor"] as? String, !cursor.isEmpty else { return names.sorted() }
            params = ["cursor": cursor]
        }
        throw AgentError.tooLarge
    }

    private func call(_ name: String, arguments: Object,acceptText:Bool=false, structuredOnly: Bool = false) async throws -> Object {
        let result = try await send("tools/call", ["name": name, "arguments": arguments])
        if let object = result["structuredContent"] as? Object { return object }
        guard !structuredOnly else { throw AgentError.invalidResponse }
        guard let items = result["content"] as? [Object] else { throw AgentError.invalidResponse }
        if acceptText {
            let message=items.filter{$0["type"] as? String=="text"}.compactMap{$0["text"] as? String}.joined(separator:"\n")
            guard !message.trimmed.isEmpty else {throw AgentError.invalidResponse}
            return ["text":message]
        }
        for item in items where item["type"] as? String == "text" {
            if let text = item["text"] as? String,
               let payload = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? Object { return payload }
        }
        throw AgentError.invalidResponse
    }

    static func safeID(_ id: String) -> Bool {
        id.range(of: #"\A[A-Za-z0-9_][A-Za-z0-9_.:-]{0,127}\z"#, options: .regularExpression) != nil
    }

    func inbox(_ link:InboxBinding) async throws -> InboxPage {
        guard action == .read,endpoint.absoluteString==link.url,try await discover().contains("bc_tasks") else {throw AgentError.permission}
        let response=try await call("bc_tasks",arguments:["after":link.after])
        let result=try JSONDecoder().decode(InboxPage.self,from:JSONSerialization.data(withJSONObject:response))
        try result.validate(link)
        return result
    }
    func webhooks(_ inbox: WebhookInbox) async throws -> WebhookPage {
        guard action == .read, serverID == inbox.serverID, endpoint.absoluteString == inbox.url, inbox.valid,
              try await discover().contains("bc_webhooks") else { throw AgentError.permission }
        let response = try await call("bc_webhooks", arguments: ["project": inbox.project, "after": inbox.webhookAfter],
                                      structuredOnly: true)
        guard let result = try? JSONDecoder().decode(WebhookPage.self, from: JSONSerialization.data(withJSONObject: response))
        else { throw AgentError.invalidResponse }
        try result.validate(inbox)
        return result
    }
    func invoke(_ harness:TaskHarness,cardID:UUID,text:String) async throws -> String {
        guard action == .create,endpoint.absoluteString==harness.url,harness.valid,
              !text.trimmed.isEmpty,text.utf8.count<=128000,try await discover().contains(harness.tool),
              inputs[harness.tool]?.contains(harness.field) != false else {throw AgentError.permission}
        var args:Object=[harness.field:text]
        if harness.tool=="bc_submit" {args["ref"]=cardID.uuidString}
        try Task.checkCancellation()
        let result=try await call(harness.tool,arguments:args,acceptText:true)
        if let value=(result["text"] ?? result["result"] ?? result["output"]) as? String,!value.trimmed.isEmpty {return value}
        guard !result.isEmpty else {throw AgentError.invalidResponse}
        return String(decoding:try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]),as:UTF8.self)
    }

    func agents() async throws -> [RemoteAgent] {
        guard action == .read else { throw AgentError.permission }
        let tools = try await discover()
        guard let name = ["list_agents_and_squads", "list_agents"].first(where: tools.contains) else { throw AgentError.unknownTool }
        let payload = try await call(name, arguments: [:])
        guard let agents = payload["agents"] as? [Object] else { throw AgentError.invalidResponse }
        var seen = Set<String>()
        return agents.compactMap { item in
            guard let id = item["id"] as? String, Self.safeID(id),
                  let name = item["name"] as? String, !name.isEmpty, !MCPServer.sensitive(name),
                  name.rangeOfCharacter(from: .controlCharacters) == nil,
                  seen.insert(id).inserted else { return nil }
            return RemoteAgent(id: id, name: String(name.prefix(100)))
        }
    }

    func create(_ text: String, assignee: String) async throws -> String {
        guard action == .create else { throw AgentError.permission }
        guard Self.safeID(assignee), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AgentError.empty }
        guard text.utf8.count <= 128_000 else { throw AgentError.tooLarge }
        let tools = try await discover()
        guard tools.contains("create_issue"), tools.contains("get_issue") else { throw AgentError.unknownTool }
        let title = String((text.split(whereSeparator: \.isNewline).first ?? "").prefix(160))
        let arguments: Object = ["title": title, "description": text, "assignee_type": "agent",
                                 "assignee_id": assignee, "status": "todo"]
        try Task.checkCancellation()
        do {
            // Creating and assigning are one request. Never retry an ambiguous POST.
            let result = try await call("create_issue", arguments: arguments)
            let issue = result["issue"] as? Object ?? result
            guard let id = issue["identifier"] as? String ?? issue["id"] as? String, Self.safeID(id)
            else { throw AgentError.uncertain }
            return id
        } catch { throw AgentError.uncertain }
    }

    func status(_ id: String) async throws -> String {
        guard action == .read else { throw AgentError.permission }
        guard Self.safeID(id) else { throw AgentError.invalidResponse }
        guard try await discover().contains("get_issue") else { throw AgentError.unknownTool }
        let result = try await call("get_issue", arguments: ["issue": id, "include_comments": false])
        let issue = result["issue"] as? Object ?? result
        guard (issue["id"] as? String == id || issue["identifier"] as? String == id),
              let value = issue["status"] as? String, Self.safeID(value) else { throw AgentError.invalidResponse }
        return value.lowercased()
    }
}

extension AgentService {
    static func validate(_ server: MCPServer, mode: ProcessingMode) async throws -> [String] {
        try await MCPClient(server: server, mode: mode, action: .validate).discover()
    }
    static func listAgents(_ server: MCPServer, mode: ProcessingMode) async throws -> [RemoteAgent] {
        try await MCPClient(server: server, mode: mode, action: .read).agents()
    }
    static func createTask(_ text: String, assignee: String, server: MCPServer, mode: ProcessingMode,
                           access: AccessMode, confirmed: Bool) async throws -> String {
        try await MCPClient(server: server, mode: mode, action: .create, access: access, confirmed: confirmed)
            .create(text, assignee: assignee)
    }
    static func status(_ id: String, server: MCPServer, mode: ProcessingMode) async throws -> String {
        try await MCPClient(server: server, mode: mode, action: .read).status(id)
    }
}
