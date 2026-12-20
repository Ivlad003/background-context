import Foundation
import ImageIO
import AppKit

struct FigmaNode: Equatable {
    let fileKey:String, nodeID:String

    init(_ link:String) throws {
        let invalid = UIError("У Figma виберіть фрейм і скопіюйте посилання на виділення з node-id.")
        guard link.utf8.count <= 4096,
              let url = URLComponents(string:link.trimmed), url.scheme?.lowercased() == "https",
              ["figma.com","www.figma.com"].contains(url.host?.lowercased()),
              url.user == nil, url.password == nil, url.port == nil,
              !url.percentEncodedPath.lowercased().contains("%2f") else { throw invalid }
        let parts = url.path.split(separator:"/").map(String.init)
        let ids = (url.queryItems ?? []).filter { $0.name == "node-id" }
        guard parts.count >= 2, ["design","file"].contains(parts[0]),
              ids.count == 1, let id = ids[0].value,
              id.range(of:#"\A[0-9]{1,18}[:-][0-9]{1,18}\z"#,options:.regularExpression) != nil else { throw invalid }
        let key = parts.count >= 4 && parts[2] == "branch" ? parts[3] : parts[1]
        guard key.range(of:#"\A[A-Za-z0-9]{6,64}\z"#,options:.regularExpression) != nil else { throw invalid }
        fileKey = key
        nodeID = id.replacingOccurrences(of:"-",with:":")
    }

    static func loginURL(_ value:String) throws -> URL {
        guard let url = URLComponents(string:value), url.scheme == "https", url.host == "www.figma.com",
              url.path == "/oauth/mcp", url.user == nil, url.password == nil, url.port == nil,
              url.fragment == nil, let link = url.url else { throw AgentError.invalidEndpoint }
        return link
    }

    // Retain layer tags only. The server may append separate instructions for code generation.
    static func layers(_ value:SourceJSON) throws -> String {
        guard value["isError"] as? Bool != true, let blocks = value["content"] as? [SourceJSON] else {
            throw UIError("Figma не повернула фрейм. Перевірте посилання та права на файл.")
        }
        let pattern = try NSRegularExpression(pattern:#"<[a-zA-Z][\w.-]*\s+[^<>]*\bid="[0-9I:;.-]+"[^<>]*>"#)
        var rows = [String]()
        for block in blocks where block["type"] as? String == "text" {
            guard let raw = block["text"] as? String else { continue }
            for m in pattern.matches(in:raw,range:NSRange(raw.startIndex...,in:raw)) {
                if let r = Range(m.range,in:raw) { rows.append(String(raw[r])) }
            }
        }
        guard !rows.isEmpty else { throw UIError("У відповіді Figma немає доступних шарів. Виберіть окремий фрейм.") }
        return rows.joined(separator:"\n")
    }

    static func recognize(_ value:SourceJSON) throws -> String {
        guard value["isError"] as? Bool != true, let blocks = value["content"] as? [SourceJSON],
              let block = blocks.first(where:{ $0["type"] as? String == "image" }),
              let encoded = block["data"] as? String, let bytes = Data(base64Encoded:encoded),
              let src = CGImageSourceCreateWithData(bytes as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceThumbnailMaxPixelSize:2560
              ] as CFDictionary) else { throw AgentError.invalidResponse }
        return try WindowFrame.recognize(image,level:.accurate)
    }
}

struct PlaudRecording:Identifiable, Equatable {
    let id:String, title:String
    static func list(_ result:SourceJSON) throws -> [PlaudRecording] {
        guard let rows = result["data"] as? [SourceJSON] else { throw AgentError.invalidResponse }
        var seen = Set<String>()
        return rows.prefix(20).compactMap { row in
            guard let id = row["id"] as? String, id.range(of:#"\A[\w.-]{1,256}\z"#,options:.regularExpression) != nil,
                  seen.insert(id).inserted else { return nil }
            let name = ResearchText.snippet(row["name"] as? String ?? "") ?? "Запис \(seen.count)"
            let date = String((row["start_at"] as? String ?? row["created_at"] as? String ?? "").prefix(10))
            let prefix = date.range(of:#"^\d{4}-\d\d-\d\d$"#,options:.regularExpression) == nil ? "" : date+" · "
            return PlaudRecording(id:id,title:prefix+name.prefix(80))
        }
    }

    static func text(_ page:SourceJSON) throws -> String {
        if let text = page["text"] as? String { return text }
        guard let rows = page["segments"] as? [Any] else { throw AgentError.invalidResponse }
        let lines = rows.compactMap { item -> String? in
            if let text = item as? String { return text }
            guard let row = item as? SourceJSON,
                  let text = (row["content"] ?? row["text"] ?? row["sentence"]) as? String else { return nil }
            var label = ""
            if let ms = (row["start_ms"] ?? row["start_time"] ?? row["start"]) as? Int, ms >= 0 {
                label = String(format:"[%02ld:%02ld] ",ms/60_000,ms/1000%60)
            }
            if let name = (row["speaker_name"] ?? row["speaker"] ?? row["speakerName"]) as? String, !name.isEmpty {
                label += name.prefix(60) + " · "
            }
            return label + text
        }
        guard lines.count == rows.count else { throw AgentError.invalidResponse }
        return lines.joined(separator:"\n")
    }

    func transcript(read:(SourceJSON) async throws -> SourceJSON) async throws -> ContextItem {
        var args:SourceJSON = ["file_id":id,"block":"transaction","limit":500]
        var seen = Set<String>(), body = ""
        for _ in 0..<12 {
            try Task.checkCancellation()
            let page = try await read(args)
            let text = try Self.text(page)
            body += text
            if page["segments"] != nil { body += "\n" }
            guard let cursor = page["next_cursor"] as? String, !cursor.isEmpty else {
                guard page["complete"] as? Bool != false else { throw AgentError.invalidResponse }
                return try ContextItem.imported(.plaud,title:title,text:body)
            }
            guard cursor.utf8.count <= 8192, seen.insert(cursor).inserted else { throw AgentError.invalidResponse }
            if body.utf8.count >= 512_000 { break }
            args["cursor"] = cursor
        }
        return try ContextItem.imported(.plaud,title:title,text:body,partial:true)
    }
}

enum SourceAction {
    case checkFigma, loginFigma, frame(FigmaNode,ocr:Bool), recordings(Int), transcript(PlaudRecording)
    var figma:Bool {
        switch self { case .checkFigma,.loginFigma,.frame: return true; default: return false }
    }
    enum Result { case status(String), choices([PlaudRecording],Int), item(ContextItem,String) }

    func run(mode:ProcessingMode) async throws -> Result {
        let peer = try SourceTransport(figma ? .figma : .plaud,mode:mode)
        defer { peer.close() }
        try await peer.initialize()
        switch self {
        case .loginFigma:
            let login = try await peer.request("mcpServer/oauth/login",["name":"figma","timeoutSecs":180])
            guard let raw = login["authorizationUrl"] as? String, let id = login["loginId"] as? String else {
                throw AgentError.invalidResponse
            }
            let url = try FigmaNode.loginURL(raw)
            try Task.checkCancellation()
            guard await MainActor.run(body:{ NSWorkspace.shared.open(url) }) else { throw AgentError.connection }
            try await peer.waitForLogin(id)
            return .status("Вхід завершено. Можна додати фрейм.")
        case .checkFigma:
            try await Self.check(peer)
            return .status("Figma підключена. Можна додати фрейм.")
        case .frame(let node,let ocr):
            try await Self.check(peer)
            // An ephemeral thread ID is required for direct MCP calls. Never send a turn or prompt.
            let started = try await peer.request("thread/start",["ephemeral":true,"cwd":peer.directory.path,
                                                                "sandbox":"read-only","approvalPolicy":"never"])
            guard let thread = (started["thread"] as? SourceJSON)?["id"] as? String else { throw AgentError.invalidResponse }
            func call(_ tool:String) async throws -> SourceJSON {
                try await peer.request("mcpServer/tool/call",["server":"figma","tool":tool,"threadId":thread,
                                                            "arguments":["fileKey":node.fileKey,"nodeId":node.nodeID]])
            }
            let layers = try FigmaNode.layers(await call("get_metadata"))
            var text = layers, warning = ""
            if ocr {
                if let recognized = try? FigmaNode.recognize(await call("get_screenshot")), !recognized.isEmpty {
                    text = recognized + "\n" + layers
                } else { warning = "Додано шари Figma. Текст на зображенні не вдалося розпізнати." }
            }
            try Task.checkCancellation()
            return .item(try ContextItem.imported(.figma,title:node.nodeID,text:text),warning)
        case .recordings(let page):
            let list = try await Self.plaud(peer,"list_files",["page":page,"page_size":20])
            return .choices(try PlaudRecording.list(list),page)
        case .transcript(let recording):
            let item = try await recording.transcript { try await Self.plaud(peer,"get_transcript",$0) }
            return .item(item,"")
        }
    }

    private static func check(_ peer:SourceTransport) async throws {
        let status = try await peer.request("mcpServerStatus/list",["serverName":"figma"])
        guard let row = (status["data"] as? [SourceJSON])?.first(where:{ $0["name"] as? String == "figma" }) else {
            throw AgentError.connection
        }
        if row["authStatus"] as? String == "notLoggedIn" { throw UIError("Натисніть «Увійти» та підтвердьте доступ у Figma.") }
        guard (row["tools"] as? SourceJSON)?["get_metadata"] != nil else {
            throw UIError("Інструмент get_metadata недоступний. Перевірте права облікового запису Figma.")
        }
    }

    private static func plaud(_ peer:SourceTransport,_ tool:String,_ args:SourceJSON) async throws -> SourceJSON {
        let result = try await peer.request("tools/call",["name":tool,"arguments":args])
        if result["isError"] as? Bool == true {
            throw UIError("PLAUD відхилив запит. Перевірте вхід у @plaud-ai/mcp та доступ до записів.")
        }
        guard let body = result["structuredContent"] as? SourceJSON else {
            throw UIError("У записі немає готової транскрипції. Перевірте його в PLAUD.")
        }
        return body
    }
}
