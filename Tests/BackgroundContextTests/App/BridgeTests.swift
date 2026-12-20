import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("Task inbox and harnesses")
struct BridgeTests {
    func setup(_ url:String="http://127.0.0.1:8787/mcp")->(MCPServer,TaskHarness,InboxBinding) {
        var s=MCPServer()
        s.url=url
        s.markValidated()
        s.enabled=true
        s.allowRead=true
        s.allowWrite=true
        let h=TaskHarness(name:"review",serverID:s.id,url:s.url,tool:"bc_submit",field:"goal")
        return (s,h,InboxBinding(serverID:s.id,url:s.url,project:"personal"))
    }
    @Test func isolateAndDeduplicate() throws {
        let (s,h,link)=setup()
        var p=Project(path:"/test/demo")
        p.servers=[s];p.harnesses=[h]
        let row=InboxPage.Entry(id:1,source:"telegram",ref:"1:2.1",goal:"Review PR 5",harness:"review")
        try InboxPage(project:"personal",tasks:[row]).validate(link)
        #expect(throws:AgentError.invalidResponse){ try InboxPage(project:"other",tasks:[row]).validate(link) }
        #expect(throws:AgentError.invalidResponse){ try InboxPage(project:"personal",tasks:[row,row]).validate(link) }
        #expect(TaskIntake.insert([row,row],namespace:"incoming",p:&p)==1)
        #expect(p.tasks[0].worker == .harness(h.id,h.name))
        #expect(!p.tasks[0].canStart(.executor,.online,confirmed:true))
        #expect(TaskIntake.worker("unknown",p:p) == .unassigned)
        p.servers[0].allowWrite=false
        #expect(p.harness(h.id)==nil)
        p.servers[0].url="https://example.org/mcp"
        p.servers[0].markValidated()
        p.servers[0].enabled=true;p.servers[0].allowRead=true;p.servers[0].allowWrite=true
        #expect(p.harness(h.id)==nil)
        p.manualWorker=true
        #expect(TaskIntake.worker("codex",p:p) == .unassigned)
        #expect(throws:AgentError.confirmation){try MCPClient(server:s,mode:.online,action:.create,access:.executor)}
        #expect(throws:AgentError.offline){try MCPClient(server:s,mode:.local,action:.read)}
    }
    @Test func declaredFields() {
        let props:MCPClient.Object=["prompt":["type":"string"],"count":["type":"integer"],"label":["type":"string"]]
        #expect(MCPClient.singleInput("review",schema:["properties":props,"required":["prompt"]])==["prompt"])
        #expect(MCPClient.singleInput("review",schema:["properties":props,"required":["prompt","count"]]).isEmpty)
    }
    @Test func plaud() throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.pin(demo.project)
        let source=try ContextItem.imported(.plaud,title:"Recording",text:"Discuss costs\n[01:12] Alex · Завдання: Звірити кошторис\n/task Check the release\nNo task: stop")
        #expect(source.plaudCommands == ["Звірити кошторис","Check the release"])
        app.importPlaud(source,recording:"audio1")
        app.importPlaud(source,recording:"audio1")
        #expect(app.project?.tasks.count==2)
        #expect(app.project?.tasks.allSatisfy{$0.state == .draft && $0.remoteID==nil}==true)
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_READ_SERVER"]=="1"))
    func deployedInboxReadOnly() async throws {
        let env=ProcessInfo.processInfo.environment
        let address=try #require(env["BC_MCP_URL"])
        guard address.hasPrefix("https://") else {throw AgentError.invalidEndpoint}
        let token=try #require(env["BC_TOKEN"])
        let (s,_,_)=setup(address)
        let link=InboxBinding(serverID:s.id,url:s.url,project:env["BC_PROJECT"] ?? "personal")
        let client=try MCPClient(server:s,mode:.online,action:.read,credential:{token})
        let page=try await client.inbox(link)
        #expect(page.project==link.project)
        #expect(client.inputs["bc_submit"]==["goal"])
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_BRIDGE_CHECK"]=="1"))
    func serverRoundTrip() async throws {
        let env=ProcessInfo.processInfo.environment
        let address=try #require(env["BC_ADDR"])
        guard address.hasPrefix("127.0.0.1:") else {throw AgentError.invalidEndpoint}
        let token=try #require(env["BC_TOKEN"])
        let (s,h,link)=setup("http://"+address+"/mcp")
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.pin(demo.project)
        app.editProject{$0.servers=[s];$0.harnesses=[h];$0.inbox=link}
        let uuid=UUID()
        for _ in 0..<2 {
            let client=try MCPClient(server:s,mode:.online,action:.create,access:.executor,confirmed:true,credential:{token})
            let answer=try await client.invoke(h,cardID:uuid,text:"Review PR 17")
            #expect(answer.contains("draft"))
        }
        for _ in 0..<2 {
            app.pullInbox(credential:{token})
            await app.pending?.value
            #expect(app.project?.inbox?.after==3)
            let cards=try #require(app.project?.tasks)
            #expect(cards.count==3)
            #expect(cards.allSatisfy{$0.state == .draft && $0.remoteID==nil})
            #expect(cards.first{$0.goal=="Check UI"}?.worker == .cli(.codex))
            #expect(cards.first{$0.goal=="План зустрічі"}?.worker == .harness(h.id,h.name))
        }
        let restored=Assistant(archive:demo.archive)
        #expect(restored.project?.inbox?.after==3)
        #expect(restored.project?.tasks.count==3)
    }
}
