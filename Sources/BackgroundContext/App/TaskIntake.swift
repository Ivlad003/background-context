import SwiftUI

struct TaskHarness:Identifiable,Codable,Equatable {
    var id=UUID()
    let name:String
    let serverID:UUID
    let url:String
    let tool:String
    let field:String
    var enabled=true
    var valid:Bool {
        MCPClient.safeID(tool) && MCPClient.safeID(field) && !name.isEmpty && name.count<=56 &&
        !MCPServer.sensitive(name) && !MCPServer.sensitive(tool) && !MCPServer.sensitive(field) &&
        !["bc_tasks","bc_plaud","bc_webhooks"].contains(tool) && (tool != "bc_submit" || field=="goal")
    }
}
struct InboxBinding:Codable,Equatable {
    let serverID:UUID
    let url:String
    let project:String
    var after=0
}
struct InboxPage:Decodable {
    struct Entry:Decodable {
        let id:Int
        let source:String
        let ref:String
        let goal:String
        let harness:String?
    }
    let project:String
    let tasks:[Entry]
    func validate(_ link:InboxBinding)throws {
        guard project==link.project,MCPClient.safeID(project),tasks.count<=25,link.after>=0,
              link.after<=Int.max-26 else {throw AgentError.invalidResponse}
        for (index,t) in tasks.enumerated() {
            guard t.id==link.after+index+1,["plaud","telegram","mcp"].contains(t.source),
                  MCPClient.safeID(t.ref),!t.goal.trimmed.isEmpty,t.goal.count<=1200,
                  t.harness.map(MCPClient.safeID) ?? true else {throw AgentError.invalidResponse}
        }
    }
}
extension Project {
    func remote(_ id:UUID,url:String,write:Bool)->MCPServer? {
        servers.first{$0.id==id && $0.url==url && $0.isValidated && $0.enabled && $0.allowRead && (!write || $0.allowWrite)}
    }
    func harness(_ id:UUID)->(TaskHarness,MCPServer)? {
        guard let h=harnesses?.first(where:{$0.id==id && $0.enabled && $0.valid}),
              let server=remote(h.serverID,url:h.url,write:true) else {return nil}
        return (h,server)
    }
}
enum TaskIntake {
    static func commands(_ raw:String)->[String] {
        let pattern=#"(?i)^\s*(?:\[[0-9:]+\]\s*)?(?:[^·\n]{1,60}\s*·\s*)?(?:/task\s+|(?:завдання|задача|task)\s*[:—-]\s*)(.+)$"#
        guard let regex=try? NSRegularExpression(pattern:pattern) else {return []}
        return raw.components(separatedBy:.newlines).compactMap{line in
            guard let match=regex.firstMatch(in:line,range:NSRange(line.startIndex...,in:line)) else {return nil}
            let value=(line as NSString).substring(with:match.range(at:1)).trimmed
            return value.isEmpty ? nil : value
        }
    }
    static func worker(_ alias:String?,p:Project)->Worker {
        guard let alias,!p.manualWorker else {return .unassigned}
        let name=alias.lowercased()
        if let h=p.harnesses?.first(where:{$0.name.lowercased()==name}) {
            return p.harness(h.id) != nil ? .harness(h.id,h.name) : .unassigned
        }
        if let local=LocalAgent(rawValue:["agy":"antigravity","claude-code":"claude","kiro-cli":"kiro"][name] ?? name) {return .cli(local)}
        if alias.lowercased()=="cursor-acp" {return .acp(.cursor)}
        return .unassigned
    }
    static func insert(_ rows:[InboxPage.Entry],namespace:String,p:inout Project)->Int {
        var added=0
        for row in rows {
            let text=row.goal.trimmed
            let key=namespace+"/"+row.source+"/"+row.ref
            guard !text.isEmpty,text.count<=1200,text==text.withoutSecrets,!ResearchText.sensitive(text),
                  !p.tasks.contains(where:{$0.intakeRef==key}) else {continue}
            var card=WorkCard(goal:text)
            card.worker=worker(row.harness,p:p)
            card.intakeRef=key
            card.context="Джерело · "+row.source.uppercased()+" · "+row.ref
            card.reason="Вхідна чернетка. Звірте мету, отримувача й критерій готовності."
            if let alias=row.harness {card.reason+=" Запитаний виконавець · "+alias}
            guard p.accepts(card) else {continue}
            p.tasks.insert(card,at:0)
            added+=1
        }
        return added
    }
}

extension Assistant {
    func pullInbox(credential:(() throws -> String?)?=nil) {
        guard let p=project,let link=p.inbox,!busy,!locked,!isLocal,
              let remote=p.remote(link.serverID,url:link.url,write:false) else {notice="Перевірте сервер та дозвіл читання.";return}
        let token=session
        networkAction=true
        pending=Task { [weak self] in
            guard let self else {return}
            defer {self.networkAction=false}
            do {
                let client=try MCPClient(server:remote,mode:self.prefs.mode,action:.read,credential:credential)
                let page=try await client.inbox(link)
                guard !Task.isCancelled,self.session==token,!self.isLocal,self.project?.id==p.id,
                      self.project?.inbox==link,self.project?.servers==p.servers else {return}
                var count=0
                let before=self.prefs
                self.editProject{ project in
                    count=TaskIntake.insert(page.tasks,namespace:link.serverID.uuidString+"/"+link.project,p:&project)
                    if let last=page.tasks.last {project.inbox?.after=last.id}
                }
                guard self.storageOK else {self.prefs=before;self.notice="Чернетки не збережені. Повторіть синхронізацію.";return}
                self.notice="Додано чернеток · \(count). Дублі або захищені рядки · \(page.tasks.count-count)."+(page.tasks.count==25 ? " Завантажте наступну сторінку." : "")
            } catch {if !Task.isCancelled,self.session==token {self.notice=error.localizedDescription}}
        }
    }
    func importPlaud(_ item:ContextItem,recording:String) {
        guard project != nil,item.source == .plaud,!locked,!isLocal else {return}
        let rows=item.plaudCommands.enumerated().map{index,goal in
            InboxPage.Entry(id:index+1,source:"plaud",ref:String(recording.prefix(100))+".\(index+1)",goal:goal,harness:nil)
        }
        guard !rows.isEmpty else {notice="Не знайдено рядків із позначкою «Завдання:», «Task:» або /task.";return}
        var count=0
        editProject{count=TaskIntake.insert(rows,namespace:"mac",p:&$0)}
        if storageOK {notice="PLAUD · нових чернеток \(count) із \(rows.count)."+(item.partial ? " Запис частковий." : "")}
    }
}
