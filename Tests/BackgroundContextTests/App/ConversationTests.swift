import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("Voice room and one-time clarification")
struct ConversationTests {
    @Test func room() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=InterfaceCheck.syntheticModel(directory:demo.archive.directory)
        app.enterRoom()
        #expect(app.roomPhase == .waiting && !app.active && !app.loadingVoice)
        #expect(VoiceEngine.meter([])==0 && VoiceEngine.meter([0])==0)
        #expect(VoiceEngine.meter([0.025]) > VoiceEngine.meter([0.005]))
        #expect(VoiceEngine.meter([-1])==1)
        app.starting=true
        #expect(app.roomPhase == .starting)
        app.starting=false; app.listening=true; app.direct=true;app.single=true
        #expect(app.roomPhase == .listening)
        app.receive(.init(text:"sample",source:.microphone,time:Date()))
        #expect(!app.active && app.roomPhase == .thinking)
        app.toggleTurn()
        await app.ask?.value
        #expect(app.roomPhase == .stopped && !app.busy && app.messages.count==1)
        app.roomStopped=false;app.loadingVoice=true
        #expect(app.roomPhase == .preparing)
        app.roomSpeaking=true
        #expect(app.roomPhase == .speaking)
        app.toggleTurn()
        #expect(!app.loadingVoice && !app.roomSpeaking)
        app.roomStopped=false;app.notice="Test"
        #expect(app.roomPhase == .problem)
        app.chooseLayout(.indicator)
        #expect(!app.active && !app.voiceRoom)
    }

    @Test func exitDuringAnswer() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=Assistant(archive:demo.archive,calls:ProviderCalls(analyze:{_,_,_,_ in "Test result"},agent:{_,_,_,_,_,_ in throw AgentError.permission}))
        app.enterRoom()
        app.send("example",byVoice:true)
        app.exitRoom()
        await app.ask?.value
        #expect(app.messages.last?.text=="Test result" && !app.loadingVoice && app.speaking==nil)
    }

    @Test func clarificationPrivacy() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.pin(demo.project)
        _=try demo.write("Guide.md","NorthwindShip departs at 17:25 UTC.")
        app.send("NorthwindShip",searchOnly:true)
        await app.ask?.value
        let item=try #require(app.messages.last)
        let hit=try #require(item.hits.first)
        #expect(app.evidence([hit],speech:false,window:false).isEmpty)
        app.editProject{$0.shareSnippets=true}
        #expect(app.evidence([hit],speech:false,window:false)==[hit])
        var secret=hit;secret.detail="[приховано] xyz"
        var denied=hit;denied.privateSnapshot=true
        var outside=hit;outside.location=demo.other.appending(path:"Unrelated.md").path
        var voice=hit;voice.live = .transcript
        #expect(app.evidence([secret,denied,outside,voice],speech:false,window:false).isEmpty)
        app.threadText="synthetic unrelated history"
        app.consult(.claude,question:"What time?",item:item,hits:[hit],speech:false,window:false) { agent,prompt in
            #expect(agent == .claude && prompt.contains("17:25 UTC"))
            #expect(!prompt.contains("unrelated history") && !prompt.contains(demo.root.path))
            return "17:25 UTC [1]"
        }
        await app.ask?.value
        #expect(app.messages.last?.text.contains("[1]")==true && app.messages.last?.hits==[hit])
        let count=app.messages.count
        app.consult(.antigravity,question:"What time?",item:item,hits:[hit],speech:false,window:false) { _,_ in
            try await Task.sleep(for:.seconds(10))
            return "late"
        }
        #expect(app.busy)
        app.cancelReply()
        await app.ask?.value
        #expect(!app.busy && app.messages.count==count)
        app.setMode(.local)
        #expect(app.evidence([hit],speech:true,window:true).isEmpty)
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_CHECK_CONSULT"]=="1"))
    func appToAgents() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.pin(demo.project)
        app.editProject{$0.shareSnippets=true}
        _=try demo.write("Schedule.md","NorthwindShip departs at 17:25 UTC.")
        app.send("NorthwindShip",searchOnly:true)
        await app.ask?.value
        let item=try #require(app.messages.last)
        for agent in [EvidenceAgent.claude,.antigravity,.codex] {
            let start=Date()
            app.consult(agent,question:"What time does NorthwindShip depart? Cite [1].",item:item,hits:item.hits,speech:false,window:false)
            await app.ask?.value
            let text=app.messages.last?.text ?? ""
            let passed=text.hasPrefix(agent.rawValue) && text.contains("17:25") && text.contains("[1]")
            print("Consult",agent.rawValue,passed,Int(-start.timeIntervalSinceNow*1000),"ms",app.notice.prefix(110))
            #expect(passed)
        }
    }
}
