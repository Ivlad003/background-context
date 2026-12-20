import Darwin
import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("Local MCP grants and interoperability")
struct LocalMCPTests {
    func connect(_ path:String) throws -> Int32 {
        let fd=try LocalMCPTransport.socketFD()
        var timeout=timeval(tv_sec:4,tv_usec:0)
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
        guard try LocalMCPTransport.address(path,{Darwin.connect(fd,$0,$1)})==0 else {throw AgentError.connection}
        return fd
    }
    func request(_ fd:Int32,_ name:String,_ args:[String:String]=[:]) async throws -> String {
        let initCall=name=="initialize"
        let params:SourceJSON=initCall ? ["clientInfo":["name":"Test"],"protocolVersion":"2025-06-18"] : ["name":name,"arguments":args]
        let msg:SourceJSON=["jsonrpc":"2.0","id":1,"method":initCall ? name : "tools/call","params":params]
        var data=try JSONSerialization.data(withJSONObject:msg)
        data.append(10)
        let result=try await Task.detached { () throws -> Data in
            guard LocalMCPTransport.writeAll(data,fd) else { throw AgentError.connection }
            var r=Data(), b=[UInt8](repeating:0,count:8192)
            while !r.contains(10) && r.count<65536 {
                let n=Darwin.read(fd,&b,b.count)
                guard n>0 else {throw AgentError.connection}
                r.append(contentsOf:b.prefix(n))
            }
            return r
        }.value
        let json=try #require(JSONSerialization.jsonObject(with:result) as? SourceJSON)
        let response=try #require(json["result"] as? SourceJSON)
        if initCall {return response["protocolVersion"] as? String ?? ""}
        let parts=try #require(response["content"] as? [SourceJSON])
        return (response["isError"] as? Bool == true ? "DENIED " : "") + (parts.first?["text"] as? String ?? "")
    }
    @Test func accessLifecycle() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.setMode(.local)
        let host=app.localMCP
        #expect(throws:AgentError.offline) {try host.start(app)}
        app.setMode(.online)
        app.pin(demo.project)
        _=try demo.write("Schedule.md","The NorthwindRelease date is Monday.\npassword=synthetic_private_value")
        let item=try ContextItem.text("The ruby fixture must stay private")
        app.addContext(item)
        let socket="/private/tmp/bc-mcp-\(UUID())/session.sock"
        try host.start(app,at:socket)
        defer {host.stop();try? FileManager.default.removeItem(at:URL(fileURLWithPath:socket).deletingLastPathComponent())}
        let first=try connect(socket)
        defer {close(first)}
        #expect(try await request(first,"initialize")=="2025-06-18")
        #expect(try await request(first,"projects_list").hasPrefix("DENIED"))
        let id=try #require(host.clients.first?.id)
        host.selection=[.project,.settings,.inbox,.attachments]
        host.approve(id)
        #expect(try await request(first,"projects_list").contains("Example"))
        #expect(try await request(first,"sources_search",["query":"NorthwindRelease"]).contains("Monday")==false)
        app.editProject{$0.shareSnippets=true}
        let hit=try await request(first,"sources_search",["query":"NorthwindRelease"])
        #expect(hit.contains("Monday") && !hit.contains("synthetic_private") && !hit.contains(demo.root.path))
        let separate=try demo.write("Deals.md","OctoberLedger is confidential memo number 167.")
        app.addContext(try ContextItem.file(separate))
        #expect(try await request(first,"sources_search",["query":"OctoberLedger"]).contains("167")==false)
        #expect(try await request(first,"settings_list").contains("captureInterval"))
        #expect(try await request(first,"context_read").contains("ruby")==false)
        #expect(try await request(first,"hint_send",["text":"[приховано] sample_value"]).hasPrefix("DENIED"))
        #expect(try await request(first,"sources_search",["query":"ruby"]).contains("stay private")==false)
        app.allowItem(item)
        #expect(try await request(first,"sources_search",["query":"ruby"]).contains("stay private"))
        #expect(try await request(first,"sources_search",["query":"ruby","path":"/etc"]).hasPrefix("DENIED"))
        let change=["key":"captureInterval","value":"8"]
        #expect(try await request(first,"settings_validate",change).contains("valid"))
        #expect(try await request(first,"settings_set",change).hasPrefix("DENIED"))
        #expect(try await request(first,"settings_set",["key":"mode","value":"online"]).hasPrefix("DENIED"))
        #expect(try await request(first,"question_send",["text":"Is Monday confirmed?"]).contains("delivered"))
        #expect(app.messages.last?.text.contains("Monday")==true && app.ask==nil)
        let second=try connect(socket)
        defer {close(second)}
        _=try await request(second,"initialize")
        #expect(try await request(second,"settings_read").hasPrefix("DENIED"))
        host.selection=[.settings,.change,.inbox]
        host.approve(try #require(host.clients.last?.id))
        #expect(try await request(second,"settings_set",change).contains("saved"))
        #expect(try demo.archive.read().captureInterval==8)
        #expect(try await request(second,"settings_set",["key":"captureInterval","value":"0"]).hasPrefix("DENIED"))
        #expect(try await request(second,"settings_set",["key":"shareSnippets","value":"true"]).hasPrefix("DENIED"))
        #expect(try await request(second,"settings_list").contains("project.semantic")==false)
        #expect(try await request(second,"settings_set",["key":"project.semantic","value":"false"]).hasPrefix("DENIED"))
        #expect(try await request(first,"settings_list").contains("project.relatedGlossary"))
        #expect(try await request(first,"settings_set",["key":"project.semantic","value":"false"]).hasPrefix("DENIED"))
        let scoped=try connect(socket)
        defer {close(scoped)}
        _=try await request(scoped,"initialize")
        host.selection=[.project,.settings,.change]
        let scopedID=try #require(host.clients.last?.id)
        host.approve(scopedID)
        let before=app.session, messageIDs=app.messages.map(\.id)
        app.input="draft for retention"
        let voiceModel=app.prefs.audio.ttsModel
        let otherVoice=try #require(app.catalog.find(.tts,voiceModel)?.voices.first(where:{$0 != app.prefs.audio.ttsVoice}))
        let expected=["multilingualOCR":"false","answerSentences":"4","ttsVoice":otherVoice,"project.semantic":"false",
                      "project.relatedGlossary":"false","project.rewriteLimit":"2"]
        for (k,v) in expected {
            let args=["key":k,"value":v]
            let old=try await request(scoped,"settings_read")
            #expect(try await request(scoped,"settings_validate",args).contains("valid"))
            #expect(try await request(scoped,"settings_read")==old)
            #expect(try await request(scoped,"settings_set",args).contains("saved"))
        }
        let saved=try demo.archive.read()
        #expect(saved.current?.sources.semantic==false && saved.current?.sources.relatedGlossary==false)
        #expect(saved.current?.sources.rewriteCount==2 && saved.multilingualOCR==false && saved.answerSentences==4)
        #expect(saved.audio.ttsVoice==otherVoice && saved.audio.ttsModel==voiceModel)
        #expect(app.session==before && app.messages.map(\.id)==messageIDs && app.input=="draft for retention")
        #expect(app.sharedItems.contains(item.id) && host.running)
        let current=try await request(scoped,"settings_read")
        #expect(!current.contains(demo.root.path) && !current.contains("ruby") && !current.contains(voiceModel))
        for (key,value) in ["multilingualOCR":"yes","ttsVoice":"missing-voice","project.rewriteLimit":"5",
                             "project.relatedGlossary":"0","answerSentences":"0","project.code":"true",
                             "project.documents":"true","project.web":"true","glossary":"test","selected":"test",
                             "agent":"cursor","access":"executor","whisperPath":"/bin/sh","includeSystem":"true",
                             "analysisModel":"other","hints":"bogus","window":"true","project.semantic":"1"] {
            let args=["key":key,"value":value]
            #expect(try await request(scoped,"settings_validate",args).hasPrefix("DENIED"))
            #expect(try await request(scoped,"settings_set",args).hasPrefix("DENIED"))
        }
        app.listening=true
        #expect(try await request(scoped,"settings_set",["key":"multilingualOCR","value":"true"]).hasPrefix("DENIED"))
        app.listening=false
        #expect(try await request(scoped,"settings_read")==current)
        host.revoke(scopedID)
        #expect(try await request(second,"task_create",["text":"Check the synthetic release"]).contains("draft"))
        #expect(app.project?.tasks.last?.worker == .unassigned && app.project?.tasks.last?.state == .draft)
        try await Task.sleep(for:.milliseconds(1050))
        #expect(try await request(first,"hint_send",["text":"A synthetic tip"]).contains("delivered"))
        #expect(app.messages.last?.hint==true)
        host.revoke(id)
        #expect(host.clients.count==1)
        app.clearSession()
        #expect(!host.running && host.clients.isEmpty && !FileManager.default.fileExists(atPath:socket))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BC_MCP_SMOKE"]=="1"))
    func syntheticClient() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.pin(demo.project)
        _=try demo.write("Northwind.md","NorthwindShip cutoff is 17:25 UTC on Friday.")
        app.editProject{$0.shareSnippets=true}
        let host=app.localMCP
        try host.start(app,at:LocalMCPTransport.path)
        defer {host.stop()}
        for _ in 0..<1800 {
            for c in host.clients where !c.approved {
                host.selection=[.project,.inbox,.settings,.change]
                host.approve(c.id)
            }
            if app.messages.contains(where:{$0.hint && $0.text.contains("17:25")}) {
                print("MCP CLIENT PASS · synthetic hint delivered, draft count \(app.project?.tasks.count ?? 0)")
                try await Task.sleep(for:.seconds(2))
                return
            }
            try await Task.sleep(for:.milliseconds(80))
        }
        Issue.record("Did not receive the synthetic hint.")
    }
}
