import SwiftUI

struct MCPProposal: Equatable {
    let name: String
    let address: String
    let comment: String

    static func prepare(_ input: String) throws -> MCPProposal {
        let text = input.trimmed
        guard (4...640).contains(text.count), text == text.withoutSecrets,
              !MCPServer.sensitive(text), !text.contains(where:\.isNewline),
              text.range(of:#"(?i)(\b(token|secret|ключ|токен|authorization|npx|node|shell|bash|sudo|password|curl|stdio|command)\b|[\x60|;$<>])"#,options:.regularExpression) == nil
        else { throw UIError("Введіть короткий опис без ключів, команд і секретів.") }
        let words = text.split(whereSeparator:\.isWhitespace).map(String.init)
        let addresses = words.filter { $0.contains("://") }
        guard addresses.count == 1, var raw = addresses.first else {
            throw UIError("Вкажіть одну повну HTTPS-адресу MCP або домен Multica з https:// і назвою простору.")
        }
        if raw.hasSuffix(",") { raw.removeLast() }
        var proposed = MCPServer()
        proposed.url = raw
        guard let endpoint = proposed.endpoint, let host = endpoint.host else { throw AgentError.invalidEndpoint }
        let multica = text.localizedCaseInsensitiveContains("multica") || text.localizedCaseInsensitiveContains("мультика")
        if multica && (endpoint.path == "" || endpoint.path == "/") {
            guard let regex = try? NSRegularExpression(pattern:#"(?i)(?:workspace|простір|простору|slug)\s*[:=]?\s+([a-z0-9][a-z0-9_-]{0,65})(?:\s|$)"#),
                  let match = regex.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),
                  let range = Range(match.range(at:1),in:text) else { throw UIError("Додайте «простір demo» або повний шлях /w/demo/mcp.") }
            proposed.url = endpoint.appendingPathComponent("w").appendingPathComponent(String(text[range])).appendingPathComponent("mcp").absoluteString
        }
        guard proposed.endpoint != nil else { throw AgentError.invalidEndpoint }
        let friendlyName = multica ? "Multica" : host
        let description = text.range(of:#"(?i)(лише читання|тільки читання|read.only)"#,options:.regularExpression) != nil
            ? "Бажаний режим — читання. Усі права вимкнені." : "Перевірте сервер і виберіть дозволи окремо."
        return MCPProposal(name:friendlyName,address:proposed.url,comment:description)
    }
    func server(confirmed:Bool) throws -> MCPServer {
        guard confirmed else { throw AgentError.confirmation }
        var server = MCPServer()
        server.name = name
        server.url = address
        guard server.endpoint != nil else { throw AgentError.invalidEndpoint }
        return server
    }
}

struct DraftConnectorView: View {
    @ObservedObject var model: Assistant
    let project: Project
    @PanelState private var expanded = false
    @PanelState private var input = ""
    @PanelState private var result: MCPProposal?
    @PanelState private var issue = ""
    var body: some View {
        DisclosureGroup("Чернетка MCP із запиту",isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:9) {
                Text("Опишіть сервер і вкажіть URL. Для Multica можна додати назву простору. Обробка на Mac без мережі, ключів і команд.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                TextField("Додай Multica https://example.org простір demo",text:$input,axis:.vertical)
                    .lineLimit(2...4).onChange(of:input) { _,_ in result = nil; issue = "" }
                Button("Підготувати") {
                    do { result = try MCPProposal.prepare(input); issue = "" }
                    catch { issue = error.localizedDescription }
                }.disabled(input.trimmed.isEmpty)
                if let draft = result {
                    Text(draft.name).bold()
                    Text(draft.address).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Text(draft.comment).font(.caption).foregroundStyle(.secondary)
                    Label("Сервер вимкнений · без дозволів",systemImage:"lock.fill").font(.caption)
                    HStack {
                        Button("Відхилити") { result = nil }
                        Button("Підтвердити й додати") {
                            do {
                                let server = try draft.server(confirmed:true)
                                guard model.prefs.selected == project.id, !project.servers.contains(where:{ $0.url == server.url }) else {
                                    throw UIError("Перевірте папку або наявний запис з таким URL.")
                                }
                                model.editProject { $0.servers.append(server) }
                                input = ""; result = nil; expanded = false
                            } catch { issue = error.localizedDescription }
                        }
                    }
                }
                if !issue.isEmpty { Text(issue).font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true) }
            }.padding(.top,6)
        }.disabled(model.locked)
    }
}

struct ACPSettingsView: View {
    @ObservedObject var model: Assistant
    @PanelState private var status = ""
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Divider()
            Text("ACP · сесії задач").font(.headline)
            Text("Виберіть ACP у картці й підтвердьте окремий запуск. Кожна задача має власну сесію. Перевірка протоколу не надсилає завдання або ключ.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            ForEach(ACPAdapter.allCases) { adapter in
                HStack {
                    Text(adapter.title).bold()
                    Spacer()
                    Button("Перевірити ACP") { verify(adapter) }
                        .disabled(model.locked || model.isLocal || adapter.unavailableReason != nil)
                }
                if let reason = adapter.unavailableReason {
                    Text(reason).foregroundStyle(.orange).font(.callout)
                }
            }
            if !status.isEmpty { Text(status).font(.callout).fixedSize(horizontal:false,vertical:true) }
        }
    }
    func verify(_ adapter: ACPAdapter) {
        guard !model.locked, !model.isLocal else { return }
        status = "Перевірка протоколу…"
        model.networkAction = true
        model.pending = Task {
            defer { model.networkAction = false }
            do { status = try await model.acp.handshake(adapter:adapter,mode:model.prefs.mode) }
            catch { status = error.localizedDescription }
        }
    }
}
