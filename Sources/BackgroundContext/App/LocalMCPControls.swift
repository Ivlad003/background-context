import SwiftUI

struct LocalMCPControls:View {
    @ObservedObject var app:Assistant
    @ObservedObject var server:LocalMCPHost
    @PanelState private var expanded=false
    var body:some View {
        DisclosureGroup(isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:9) {
                Text("Під’єднайте клієнт через stdio. Доступ діє для одного підключення в цій розмові. Після переходу в інший проєкт або очищення чату сервер вимкнеться.")
                    .fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button(server.running ? "Вимкнути MCP" : "Увімкнути MCP") {
                        if server.running { server.stop() }
                        else {
                            do { try server.start(app); app.notice="" }
                            catch { app.notice=error.localizedDescription }
                        }
                    }.disabled(!server.running && (app.isLocal || app.interfaceOnly))
                    Button("Копіювати JSON") {
                        guard let path=Bundle.main.executableURL?.path else { return }
                        let value:SourceJSON=["mcpServers":["background-context":["command":path,"args":["--mcp-stdio"]] as SourceJSON]]
                        if let data=try? JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(String(decoding:data,as:UTF8.self),forType:.string)
                            app.notice="Конфігурацію MCP скопійовано."
                        }
                    }
                }
                if server.running {
                    if server.clients.isEmpty {Text("Очікую підключення…").foregroundStyle(.secondary)}
                    if server.clients.contains(where:{!$0.approved}) {
                        Text("Оберіть дозволи для наступного клієнта").font(.headline)
                        Text("Налаштування охоплюють мову, довжину відповіді, підказки, OCR і голос поточної моделі. Для параметрів пошуку потрібен також дозвіл на проєкт. Доступу до ключів та зміни моделі немає.")
                            .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        ForEach(MCPGrant.allCases,id:\.self) { scope in
                            Toggle(scope.rawValue,isOn:Binding(get:{server.selection.contains(scope)},set:{ yes in
                                if yes {server.selection.insert(scope)}
                                else {
                                    server.selection.remove(scope)
                                    if scope == .settings {server.selection.remove(.change)}
                                }
                            })).disabled(scope == .change && !server.selection.contains(.settings))
                        }
                        Text("Пошук у файлах потребує дозволу на уривки в проєкті. Для вікна потрібен окремий дозвіл на текст. Назву клієнт повідомляє сам. Схвалюйте тільки щойно запущене з’єднання.")
                            .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    ForEach(server.clients) { peer in
                        VStack(alignment:.leading) {
                            Text(peer.label+" · "+peer.id.uuidString.prefix(6)).font(.headline)
                            if peer.approved {
                                Text(peer.grants.map(\.rawValue).sorted().joined(separator:" · ")).font(.caption).fixedSize(horizontal:false,vertical:true)
                            }
                            HStack {
                                if !peer.approved {Button("Дозволити вибране") {server.approve(peer.id)}.disabled(server.selection.isEmpty)}
                                Button(peer.approved ? "Від’єднати" : "Відхилити") {server.revoke(peer.id)}
                            }
                        }
                    }
                }
            }.font(.callout).padding(.vertical,8)
        } label:{
            HStack {
                Label("Локальний MCP",systemImage:"point.3.connected.trianglepath.dotted").font(.headline)
                Spacer()
                Text(server.running ? "Увімкнено · \(server.clients.count)" : "Вимкнено").font(.caption)
            }
        }.padding(10).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:10))
    }
}
