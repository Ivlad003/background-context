import Foundation

enum ACPFailure: LocalizedError, Equatable {
    case protocolError, loginRequired, denied, interrupted, busy, untrusted, incomplete
    var errorDescription: String? {
        switch self {
        case .protocolError: "ACP повернув несумісну або пошкоджену відповідь."
        case .loginRequired: "Cursor ACP потребує входу. Перевірте ключ Cursor API."
        case .denied: "Агент запросив заборонену дію. Перевірте результат і можливі зміни у проєкті."
        case .interrupted: "Сеанс ACP перервано. Перевірте можливі зміни перед новим запуском."
        case .busy: "Інший сеанс ACP ще виконується."
        case .untrusted: "Не вдалося перевірити інсталяцію Cursor ACP."
        case .incomplete: "Агент не завершив відповідь. Перевірте можливі зміни."
        }
    }
}

/// ACP v1, one isolated session per confirmed task. There is no shell, file
/// service, MCP bridge, session resume, or tool registry exposed by this client.
struct ACPTurn {
    typealias Object = [String: Any]
    enum Phase { case initialize, create, prompt, close, finished }
    private(set) var phase: Phase = .initialize
    private(set) var answer = ""
    private(set) var progress = ""
    private var sessionID: String?
    private var closeSupported = false
    private var denied = false
    private let cwd: String
    private let prompt: String?
    private let allowEdits: Bool

    init(cwd: String, prompt: String?, allowEdits: Bool) {
        self.cwd = cwd
        self.prompt = prompt
        self.allowEdits = allowEdits && prompt != nil
    }

    private static func frame(_ body: Object) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: body)
        guard data.count <= 2_097_152 else { throw AgentError.tooLarge }
        data.append(10)
        return data
    }

    private func request(_ id: Int, _ method: String, _ params: Object) throws -> Data {
        try Self.frame(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    func initialize() throws -> Data {
        try request(1, "initialize", [
            "protocolVersion": 1,
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false] as Object,
            "clientInfo": ["name": "background-context", "version": "0.3.0"]
        ])
    }

    var cancelFrame: Data? {
        guard phase == .prompt, let sessionID else { return nil }
        return try? Self.frame(["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sessionID]])
    }

    mutating func accept(_ line: Data) throws -> Data? {
        guard line.count <= 1_048_576 else { throw AgentError.tooLarge }
        guard phase != .finished, let frame = (try? JSONSerialization.jsonObject(with: line)) as? Object,
              frame["jsonrpc"] as? String == "2.0" else { throw ACPFailure.protocolError }
        if let method = frame["method"] as? String {
            let params = frame["params"] as? Object ?? [:]
            if let id = frame["id"] {
                guard id is Int || id is String else { throw ACPFailure.protocolError }
                return try respond(method: method, id: id, params: params)
            }
            if method == "session/update", phase == .prompt, params["sessionId"] as? String == sessionID,
               let update = params["update"] as? Object { try append(update) }
            return nil
        }
        let expected: Int
        switch phase {
        case .initialize: expected = 1
        case .create: expected = 2
        case .prompt: expected = 3
        case .close: expected = 4
        case .finished: throw ACPFailure.protocolError
        }
        guard let id = frame["id"] as? NSNumber, CFGetTypeID(id) != CFBooleanGetTypeID(),
              id == NSNumber(value: expected) else { throw ACPFailure.protocolError }
        if let error = frame["error"] as? Object {
            let code = error["code"] as? Int
            if code == -32000 { throw ACPFailure.loginRequired }
            if phase == .close && code == -32002 { phase = .finished; return nil }
            throw ACPFailure.interrupted
        }
        guard let result = frame["result"] as? Object else { throw ACPFailure.protocolError }
        switch phase {
        case .initialize:
            guard let version = result["protocolVersion"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
                  version == 1 else { throw ACPFailure.protocolError }
            let capabilities = result["agentCapabilities"] as? Object
            let session = capabilities?["sessionCapabilities"] as? Object
            closeSupported = session?["close"] is Object
            guard prompt != nil else {
                phase = .finished
                answer = "ACP v1 · З’єднання перевірено без мережі. Авторизацію й модель не перевірено."
                return nil
            }
            phase = .create
            progress = "ACP · Відкриваю новий сеанс"
            return try request(2, "session/new", ["cwd": cwd, "mcpServers": [Object]()])
        case .create:
            guard let id = result["sessionId"] as? String, !id.isEmpty, id.utf8.count <= 512,
                  id.rangeOfCharacter(from: .controlCharacters) == nil, let prompt else { throw ACPFailure.protocolError }
            sessionID = id
            phase = .prompt
            progress = "ACP · Агент отримує задачу"
            return try request(3, "session/prompt", ["sessionId": id, "prompt": [["type": "text", "text": prompt]]])
        case .prompt:
            if result["stopReason"] as? String == "cancelled" { throw CancellationError() }
            guard result["stopReason"] as? String == "end_turn", let sessionID else { throw ACPFailure.incomplete }
            guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw denied ? ACPFailure.denied : ACPFailure.incomplete
            }
            if denied { answer = "Частину дій заблоковано. Перевірте результат.\n\n" + answer }
            if closeSupported {
                phase = .close
                progress = "ACP · Закриваю сеанс"
                return try request(4, "session/close", ["sessionId": sessionID])
            }
            phase = .finished
        case .close: phase = .finished
        case .finished: throw ACPFailure.protocolError
        }
        return nil
    }

    private mutating func append(_ update: Object) throws {
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            guard let content = update["content"] as? Object, content["type"] as? String == "text",
                  let text = content["text"] as? String else { return }
            guard answer.utf8.count + text.utf8.count <= 1_048_576 else { throw AgentError.tooLarge }
            answer += text
            progress = "ACP · Отримую відповідь"
        case "tool_call", "tool_call_update":
            progress = "ACP · Агент опрацьовує задачу"
        default: break // Ignore thoughts, embedded content, terminal data and untrusted labels.
        }
    }

    private mutating func respond(method: String, id: Any, params: Object) throws -> Data {
        guard method == "session/request_permission" else {
            denied = true
            return try Self.frame(["jsonrpc": "2.0", "id": id,
                                   "error": ["code": -32601, "message": "Unsupported method"] as Object])
        }
        let options = params["options"] as? [Object] ?? []
        let matching = phase == .prompt && sessionID != nil && params["sessionId"] as? String == sessionID
        let permitted = matching && allowEdits && isScopedEdit(params["toolCall"] as? Object)
        let kind = permitted ? "allow_once" : "reject_once"
        let option = options.first { $0["kind"] as? String == kind }?["optionId"] as? String
        var outcome = ["outcome": "cancelled"]
        if let option, !option.isEmpty, option.utf8.count <= 128,
           options.filter({ $0["optionId"] as? String == option }).count == 1 {
            outcome = ["outcome": "selected", "optionId": option]
        }
        if !permitted || outcome["outcome"] != "selected" {
            denied = true
            progress = "ACP · Додатковий доступ відхилено"
        }
        return try Self.frame(["jsonrpc": "2.0", "id": id, "result": ["outcome": outcome]])
    }

    // This narrows requests within the executor's already authorized project.
    // The OS profile remains the boundary even if the peer mislabels an operation.
    private func isScopedEdit(_ tool: Object?) -> Bool {
        guard let tool, tool["kind"] as? String == "edit",
              let locations = tool["locations"] as? [Object], !locations.isEmpty, locations.count <= 32 else { return false }
        return locations.allSatisfy { item in
            guard let path = item["path"] as? String, path.hasPrefix(cwd + "/"), !path.contains("\0") else { return false }
            let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            guard file.path == path, file.path.hasPrefix(cwd + "/"),
                  !path.dropFirst(cwd.count + 1).split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return false }
            return !["p12", "pfx", "pem", "key", "mobileprovision"].contains(file.pathExtension.lowercased())
                && !["credentials.json", "id_rsa", "id_ed25519", "secrets.json"].contains(file.lastPathComponent.lowercased())
        }
    }
}
