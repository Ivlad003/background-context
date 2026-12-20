import SwiftUI

struct HarnessSettings:View {
    @ObservedObject var app:Assistant
    let p:Project
    @PanelState private var selected:UUID?
    @PanelState private var slug="personal"
    @PanelState private var webhookProject=""
    @PanelState private var discoveredServer:MCPServer?
    @PanelState private var tools=[String]()
    @PanelState private var fields=[String:[String]]()
    @PanelState private var tool=""
    @PanelState private var field="prompt"
    @PanelState private var label=""
    @PanelState private var loading=false
    @PanelState private var query:Task<Void,Never>?
    var current:MCPServer? {p.servers.first{$0.id==selected && $0.enabled && $0.isValidated && $0.allowRead}}
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Text("Скриньки та виконавці").font(.headline)
            Text("Підключіть Zapier для задач і контексту, чернетки Telegram, PLAUD і MCP або виконавця. Токен зберігається у В’язці ключів.").font(.caption).foregroundStyle(.secondary)
            if let inbox=p.inbox {
                Text("Скринька · "+inbox.project+" · "+inbox.url).font(.caption).textSelection(.enabled)
                HStack{
                    Button("Отримати чернетки"){app.pullInbox()}.disabled(app.isLocal)
                    Button("Від’єднати"){app.editProject{$0.inbox=nil}}.buttonStyle(.link)
                }
            }
            if let inbox = p.activeWebhook {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Zapier → \(p.name)").font(.headline)
                    HStack {
                        Text("project").font(.caption).foregroundStyle(.secondary)
                        Text(inbox.project).font(.body.monospaced()).textSelection(.enabled)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(inbox.project, forType:.string)
                        } label: { Image(systemName:"doc.on.doc") }
                        .buttonStyle(.plain).help("Копіювати значення project для Zapier")
                        .accessibilityLabel("Копіювати project")
                    }
                    Text(inbox.url).font(.caption).textSelection(.enabled)
                    HStack {
                        Button("Отримати із Zapier") { app.pullWebhooks() }.disabled(app.isLocal)
                        Button("Від’єднати") { app.disconnectWebhooks(profile: p.id) }.buttonStyle(.link)
                    }
                    Text(app.isLocal ? "Імпорт призупинено в локальному режимі." :
                            "Позиція \(inbox.webhookAfter). Від’єднання зберігає матеріали й прив’язку до папки.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(p.harnesses ?? []){ h in
                VStack(alignment:.leading,spacing:3) {
                    HStack {
                        Toggle(h.name,isOn:Binding(get:{h.enabled},set:{on in
                            app.editProject{project in
                                if let i=project.harnesses?.firstIndex(where:{$0.id==h.id}) {project.harnesses?[i].enabled=on}
                            }
                        }))
                        Spacer()
                        Button("Прибрати"){app.editProject{$0.harnesses?.removeAll{$0.id==h.id}}}.buttonStyle(.link)
                    }
                    Text(h.url+" · "+h.tool+"("+h.field+")").font(.caption).foregroundStyle(.secondary)
                }.padding(7).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:9))
            }
            DisclosureGroup("Підключити сервер або harness") {
                VStack(alignment:.leading,spacing:7) {
                    Button("Додати або перевірити адресу в MCP…"){app.configuration = .mcp}.buttonStyle(.link)
                    Text("Увімкніть перевірений сервер і дозвольте читання. Для запуску задач через harness також потрібен запис.").font(.caption)
                    Picker("Сервер",selection:$selected) {
                        Text("Виберіть підключення").tag(nil as UUID?)
                        ForEach(p.servers.filter{$0.isValidated && $0.enabled && $0.allowRead}){s in Text(s.name).tag(Optional(s.id))}
                    }.onChange(of:selected){_,_ in tools=[];tool="";webhookProject="";discoveredServer=nil}
                    if let server=current {
                        Text(server.url).font(.caption).textSelection(.enabled)
                        Button(loading ? "Перевіряю…" : "Отримати інструменти"){discover(server)}
                        if discoveredServer == server, tools.contains("bc_webhooks"), p.activeWebhook == nil {
                            webhookSetup(server)
                        }
                        if tools.contains("bc_tasks") {
                            TextField("BC_PROJECT",text:$slug)
                            Button("Прив’язати вхідні задачі") {
                                app.editProject{$0.inbox=InboxBinding(serverID:server.id,url:server.url,project:slug.trimmed)}
                            }.disabled(!MCPClient.safeID(slug.trimmed) || MCPServer.sensitive(slug) || p.inbox != nil)
                        }
                        if !tools.isEmpty && server.allowWrite {
                            TextField("Назва виконавця",text:$label)
                            Picker("Інструмент",selection:$tool){
                                Text("Виберіть").tag("")
                                ForEach(tools.filter{!["bc_tasks","bc_plaud","bc_webhooks"].contains($0)},id:\.self){Text($0).tag($0)}
                            }.onChange(of:tool){_,name in field=fields[name]?.first ?? "prompt"}
                            if let options=fields[tool],!options.isEmpty {
                                Picker("Текстове поле",selection:$field) {ForEach(options,id:\.self){Text($0).tag($0)}}
                            } else { TextField("Назва поля, наприклад prompt",text:$field) }
                            Button("Додати виконавця"){save(server)}.disabled(tool.isEmpty || label.trimmed.isEmpty)
                        }
                    }
                }.disabled(app.isLocal || loading)
            }
            .onDisappear {query?.cancel();loading=false}
            Divider()
        }.disabled(app.locked || app.busy)
    }
    func webhookSetup(_ server: MCPServer) -> some View {
        let name = webhookProject.trimmed
        let valid = WebhookInbox.validProject(name)
        let taken = valid && app.webhookTaken(url: server.url, project: name, excluding: p.id)
        return VStack(alignment: .leading, spacing: 5) {
            Text("Zapier → \(p.name)").font(.headline)
            TextField("project із Zapier, наприклад personal", text: $webhookProject)
            Text("Введіть точне значення project без шляху до папки. Ця скринька залишиться за цією папкою навіть після від’єднання.")
            if taken { Text("Скринька вже належить іншій папці. Вкажіть окремий project.").foregroundStyle(.orange) }
            else if !valid && !name.isEmpty { Text("Перевірте ідентифікатор проєкту.").foregroundStyle(.orange) }
            Text("task створює чернетку, context додає текст до вкладень проєкту на цьому Mac. Імпорт запускається вручну.")
            Button("Прив’язати Zapier") { app.bindWebhooks(server, project: name, profile: p.id) }.disabled(!valid || taken)
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .padding(8).background(Color.tintPanel, in: RoundedRectangle(cornerRadius: 9))
    }
    func save(_ server:MCPServer) {
        let h=TaskHarness(name:label.trimmed,serverID:server.id,url:server.url,tool:tool,field:field.trimmed)
        guard h.valid,tools.contains(tool),server.allowWrite,
              !(LocalAgent.allCases.map(\.rawValue)+["cursor-acp","agy","claude-code","kiro-cli"]).contains(h.name.lowercased()),
              !(p.harnesses ?? []).contains(where:{$0.name.lowercased()==h.name.lowercased()}) else {app.notice="Перевірте унікальну назву, інструмент і текстовий параметр.";return}
        app.editProject{$0.harnesses=($0.harnesses ?? [])+[h]}
        label="";tool=""
    }
    func discover(_ server:MCPServer) {
        guard !app.isLocal,!app.interfaceOnly,!loading else {return}
        loading=true;tools=[];tool="";discoveredServer=nil
        let session=app.session
        query=Task { @MainActor in
            defer {loading=false}
            do {
                let client=try MCPClient(server:server,mode:app.prefs.mode,action:.read)
                let found=try await client.discover()
                guard !Task.isCancelled,app.session==session,app.project?.id==p.id,!app.isLocal,app.project?.servers.contains(server)==true else {return}
                fields=client.inputs
                discoveredServer=server
                tools=found.filter{!MCPServer.sensitive($0) && (["bc_tasks","bc_webhooks"].contains($0) || ($0 != "bc_plaud" && fields[$0]?.isEmpty != true))}
                if tools.isEmpty {app.notice="Сервер не надав сумісних інструментів."}
            } catch {if !Task.isCancelled {app.notice=error.localizedDescription}}
        }
    }
}
