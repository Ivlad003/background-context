import SwiftUI

struct CatalogView: View {
    @ObservedObject var model: Assistant
    let project: Project
    @PanelState private var newURL = ""
    @PanelState private var newName = ""
    @PanelState private var importing = false
    @PanelState private var importText = ""
    @PanelState private var details: [UUID:String] = [:]
    @PanelState private var template = false
    var body: some View {
        DraftConnectorView(model:model,project:project)
        ForEach(project.servers) { server in
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text(server.name).font(.headline).lineLimit(1)
                    Spacer()
                    if !linked(server.id) {
                        Glyph("trash","Видалити з проєкту") {
                            do {
                                try server.setToken("")
                                model.editProject { $0.servers.removeAll { $0.id == server.id } }
                                model.remoteOptions[server.id] = nil
                            } catch { model.notice = error.localizedDescription }
                        }
                    }
                }
                if !server.importNote.isEmpty { Text(server.importNote).font(.caption).foregroundStyle(.secondary) }
                if server.endpoint != nil {
                    Text(server.url).textSelection(.enabled).font(.callout)
                    KeyEditor(label:"Токен MCP",exists:{server.hasToken},save:server.setToken)
                    HStack {
                        Button("Перевірити") { validate(server) }.disabled(model.isLocal)
                        if server.isValidated {
                            Toggle("Активний",isOn:flag(server,\.enabled)).disabled(model.isLocal)
                        }
                    }
                    if let tools = details[server.id] { Text(tools).font(.caption).foregroundStyle(.secondary) }
                    if server.isValidated {
                        Toggle("Читати чернетки, агентів і статуси",isOn:flag(server,\.allowRead))
                        Toggle("Запис і запуск у Виконавці",isOn:flag(server,\.allowWrite))
                            .disabled(!server.allowRead)
                        if server.enabled && server.allowRead {
                            Button("Отримати агентів") { model.loadAgents(server) }.disabled(model.isLocal)
                            if let agents = model.remoteOptions[server.id] {
                                Text(agents.map(\.name).joined(separator:", ")).font(.caption)
                            }
                        }
                    }
                }
            }.padding(12).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:12))
                .disabled(model.locked)
        }
        Group {
            Text("Додати сервер").font(.headline)
            TextField("Назва, наприклад Multica",text:$newName)
            TextField("https://host/w/workspace/mcp",text:$newURL)
            HStack {
                Button("Додати") {
                    var server = MCPServer()
                    server.name = newName.trimmed
                    server.url = newURL.trimmed
                    guard server.endpoint != nil, !MCPServer.sensitive(server.name), !server.name.isEmpty else {
                        model.notice = AgentError.invalidEndpoint.localizedDescription
                        return
                    }
                    insert([server])
                    newName = ""; newURL = ""
                }
                Button("BC Server") {newName="BC Server";newURL="http://127.0.0.1:8787/mcp"}
                Button("Шаблон Multica") {
                    newName = "Multica"
                    newURL = "https://host/w/workspace/mcp"
                    template = true
                }
            }
            if template {
                Text("Замініть host і workspace. Укажіть токен окремо після додавання.").font(.caption)
                Text("{\"mcpServers\":{\"Multica\":{\"url\":\"https://host/w/workspace/mcp\"}}}")
                    .textSelection(.enabled).font(.system(.caption,design:.monospaced))
            }
            DisclosureGroup("Імпорт JSON, TOML або YAML",isExpanded:$importing) {
                VStack(alignment:.leading) {
                    SecureField("Вставити конфіг",text:$importText)
                    HStack {
                        Button("Імпортувати") { parse(importText) }.disabled(importText.isEmpty)
                        Button("З файлу…") {
                            let panel = NSOpenPanel()
                            panel.showsHiddenFiles = true
                            if panel.runModal() == .OK, let file = panel.url,
                               let meta = try? file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey]),
                               meta.isRegularFile == true, (meta.fileSize ?? .max) <= 1_000_000,
                               let text = try? String(contentsOf:file,encoding:.utf8) { parse(text) }
                        }
                    }
                }.padding(.vertical,5)
            }
            Text("Імпорт додає вимкнені записи. Команди не запускаються. Чернетки й інші виконавці доступні в «Агенти».")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.disabled(model.locked)
    }
    func linked(_ id: UUID) -> Bool {
        project.activeWebhook?.serverID == id || project.inbox?.serverID==id || (project.harnesses ?? []).contains{$0.serverID==id} || project.tasks.contains { if case let .mcp(server,_,_) = $0.worker { return server == id }; return false }
    }
    func parse(_ text: String) {
        defer { importText = "" }
        do { insert(try AgentService.importServers(text)) }
        catch { model.notice = error.localizedDescription }
    }
    func insert(_ servers: [MCPServer]) {
        model.editProject { p in
            for s in servers where !p.servers.contains(where:{ s.url.isEmpty ? s.name == $0.name : s.url == $0.url }) {
                p.servers.append(s)
            }
        }
    }
    func validate(_ server: MCPServer) {
        guard !model.isLocal, !model.locked else { return }
        model.networkAction = true
        model.pending = Task {
            defer { model.networkAction = false }
            do {
                let tools = try await AgentService.validate(server,mode:model.prefs.mode)
                details[server.id] = tools.prefix(14).joined(separator:", ")
                model.editProject { p in
                    if let i = p.servers.firstIndex(of:server) { p.servers[i].markValidated() }
                }
            } catch { model.notice = error.localizedDescription }
        }
    }
    func flag(_ s: MCPServer, _ path: WritableKeyPath<MCPServer,Bool>) -> Binding<Bool> {
        Binding(get:{ s[keyPath:path] },set:{ value in
            model.poll?.cancel()
            model.remoteOptions[s.id] = nil
            model.editProject { p in
                guard let index = p.servers.firstIndex(where: { $0.id == s.id }) else { return }
                p.servers[index][keyPath:path] = value
                if !p.servers[index].allowRead { p.servers[index].allowWrite = false }
            }
            model.resumePolling()
        })
    }
}
