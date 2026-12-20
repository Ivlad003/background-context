import Foundation
import AVFoundation
import Testing
@testable import BackgroundContext

@Suite("Hands free dialogue") @MainActor
struct LoopTests {
    final class Mic:VoiceInput,@unchecked Sendable {
        let lock=NSLock()
        var left=0,starts=0,reads=0,closes=0
        var totals:[Int]{lock.withLock{[starts,reads,closes]}}
        func say(_ count:Int){lock.withLock{left=count}}
        func start(settings:AudioSettings,includeSystem:Bool)throws {lock.withLock{starts+=1}}
        func read()throws->([Float],[Float]){
            lock.withLock {
                reads+=1
                let level:Float=left>0 ? 0.07 : 0
                left=max(left-1,0)
                return ([Float](repeating:level,count:1600),[])
            }
        }
        func setDirect(_ enabled:Bool){}
        func stop(){lock.withLock{closes+=1}}
    }
    actor Service {
        var stt=0,tts=0,answers=0
        var wait=false
        func hold(){wait=true}
        func counters()->[Int]{[stt,answers,tts]}
        func send(_ r:URLRequest) async throws ->Data {
            switch r.url?.lastPathComponent {
            case "transcriptions":
                stt+=1
                if wait {try await Task.sleep(for:.seconds(2))}
                return Data(#"{"text":"Коли прийде потяг?"}"#.utf8)
            case "completions":
                answers+=1
                return Data(#"{"choices":[{"message":{"content":"О сімнадцятій годині."}}]}"#.utf8)
            case "speech":
                tts+=1
                return Data("ID3syntheticbytes".utf8)
            default:throw VoiceIssue.invalidReply
            }
        }
    }
    func wait(_ check:()->Bool) async throws {
        for _ in 0..<400 {
            if check(){return}
            try await Task.sleep(for:.milliseconds(10))
        }
        try #require(check())
    }
    @Test func pauseFlushResumeAndStop() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let mic=Mic(),service=Service()
        let voice=VoiceEngine(provider:VoiceProvider(loadKey:{"test"},send:{try await service.send($0)}),permission:{true},makeInput:{mic})
        let app=Assistant(archive:demo.archive,voiceEngine:voice)
        app.prefs.audio.analysisModel="google/gemini-3-flash-preview"
        var plays=0
        voice.testPlayback={_,activity in
            let stats=mic.totals
            #expect(!app.active && stats[0]==stats[2])
            plays+=1;activity(true,0.4);try await Task.sleep(for:.milliseconds(120));activity(false,0)
        }
        app.enterRoom()
        #expect(mic.totals[0]==0)
        app.beginConversation()
        try await wait{app.listening}
        #expect(app.oneShotTimeout==nil)
        mic.say(5)
        try await wait{mic.totals[1]>=7}
        app.pauseConversation()
        try await wait{mic.totals[2]==1}
        let saved=mic.totals
        try await Task.sleep(for:.milliseconds(200))
        #expect(app.pendingPhrase != nil && mic.totals==saved && !app.active && app.paused)
        #expect(await service.counters()==[0,0,0])
        app.resumeConversation()
        try await wait{app.listening && mic.totals[0]==2}
        #expect(plays==1 && app.pendingPhrase==nil)
        mic.say(6)
        try await wait{app.listening && mic.totals[0]==3}
        #expect(plays==2 && app.messages.count==4 && !app.directHistory.isEmpty)
        #expect(await service.counters()==[2,2,2])
        mic.say(5)
        try await wait{app.roomSpeaking}
        app.pauseConversation()
        try await Task.sleep(for:.milliseconds(710))
        #expect(!app.active && !app.loadingVoice && !app.roomSpeaking && mic.totals[0]==3)
        app.resumeConversation()
        try await wait{app.listening}
        await service.hold()
        mic.say(5)
        try await wait{app.recognizing}
        app.pauseConversation()
        #expect(app.pendingPhrase != nil && app.retryPhrase)
        app.endConversation()
        try await Task.sleep(for:.milliseconds(650))
        #expect(!app.active && !app.continuous && app.pendingPhrase==nil && plays==3)
        app.beginConversation();app.exitRoom()
        try await Task.sleep(for:.milliseconds(100))
        #expect(!app.continuous && !app.voiceRoom && !app.active && mic.totals[0]==mic.totals[2])
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_SILENT_ROUTE"]=="1"))
    func silentSpeaker() throws {
        let outputs=VoiceDevices.speakers()
        let selected=try VoiceDevices.speaker(nil)
        let other=try #require(outputs.first(where:{$0.id != selected.id && $0.name.contains("MacBook")}) ?? outputs.first(where:{$0.id != selected.id}))
        for speaker in [selected,other] {
            let player=try AVAudioPlayer(data:VoiceSegments.wav([Float](repeating:0,count:1600)))
            player.volume=0
            try VoiceEngine.route(player,to:speaker)
            #expect(player.play())
            Thread.sleep(forTimeInterval:0.05)
            #expect(player.currentDevice==speaker.id)
            player.stop()
            print("Silent routed",speaker.name)
        }
        #expect(try VoiceDevices.speaker(nil)==selected)
        #expect(throws:VoiceIssue.self){try VoiceDevices.speaker("missing-output-id")}
    }
}
