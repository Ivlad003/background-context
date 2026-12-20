import AVFoundation
import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("0.12 · Live voice devices")
struct RouteTests {
    final class Events:@unchecked Sendable {
        private let lock=NSLock()
        private var records=[String]()
        func log(_ record:String){lock.withLock{records.append(record)}}
        var list:[String]{lock.withLock{records}}
    }
    final class TestInput:VoiceInput {
        let events:Events
        var uid="system"
        init(_ events:Events){self.events=events}
        func start(settings:AudioSettings,includeSystem:Bool)throws {
            uid=settings.micUID ?? "system"
            events.log("start "+uid+(includeSystem ? " tap" : ""))
            if uid=="gone" {throw VoiceIssue.microphoneUnavailable}
            if uid=="slow" {Thread.sleep(forTimeInterval:0.18)}
        }
        func read()throws->([Float],[Float]) {([Float](repeating:0,count:640),[])}
        func setDirect(_ enabled:Bool){}
        func stop(){events.log("stop "+uid)}
    }
    func make(_ demo:ReleaseTests.Demo,_ log:Events)->Assistant {
        let service=LoopTests.Service()
        let voice=VoiceEngine(provider:VoiceProvider(loadKey:{"test"},send:{try await service.send($0)}),
                              permission:{true},makeInput:{TestInput(log)})
        let app=Assistant(archive:demo.archive,voiceEngine:voice)
        app.prefs.audio.analysisModel="google/gemini-3-flash-preview"
        return app
    }
    @Test func petDuringConversation() async throws {
        let demo=try ReleaseTests.Demo();defer{demo.remove()}
        let log=Events(),app=make(demo,log)
        app.enterRoom();app.chooseLayout(.pet);app.beginConversation()
        try await LoopTests().wait{app.listening}
        let session=app.session,loop=app.loopID,token=app.microphoneID
        app.configureMic("USB")
        await app.micChange?.value
        #expect(log.list==["start system","start USB","stop system"])
        #expect(app.layout == .pet && app.listening && app.continuous && !app.paused)
        #expect(app.session==session && app.loopID==loop && app.microphoneID==token)
        #expect(try demo.archive.read().audio.micUID=="USB")
        app.configureMic("gone")
        await app.micChange?.value
        #expect(!app.routeError.isEmpty && app.prefs.audio.micUID=="USB" && app.listening)
        #expect(!log.list.contains("stop USB"))
        app.pauseConversation()
        app.configureMic("Desk")
        #expect(app.paused && !app.active && !log.list.contains("start Desk"))
        app.resumeConversation()
        try await LoopTests().wait{app.listening}
        #expect(log.list.last=="start Desk")
        app.endConversation()
        try await LoopTests().wait{log.list.last=="stop Desk"}
    }
    @Test func stopWhileOpeningAndNoLateRestart() async throws {
        let demo=try ReleaseTests.Demo();defer{demo.remove()}
        let log=Events(),app=make(demo,log)
        app.enterRoom();app.beginConversation()
        try await LoopTests().wait{app.listening}
        app.configureMic("slow")
        try await LoopTests().wait{log.list.contains("start slow")}
        app.endConversation()
        try await LoopTests().wait{log.list.contains("stop slow") && log.list.contains("stop system")}
        #expect(!app.active && !app.continuous && app.prefs.audio.micUID==nil && !app.switchingMic)
    }
    @Test func selectedUSBDeviceKeepsItsOwnClock() throws {
        let log=Events()
        let first=VoiceCapture(microphone:TestInput(log))
        let next=VoiceCapture(microphone:TestInput(log))
        var settings=AudioSettings()
        settings.micUID="USB 48k"
        try first.start(settings:settings,includeSystem:false)
        #expect(try first.read().0.count==640)
        settings.micUID="Bluetooth 24k"
        try next.start(settings:settings,includeSystem:false)
        first.adoptMicrophone(from:next)
        #expect(log.list==["start USB 48k","start Bluetooth 24k","stop USB 48k"])
        #expect(try first.read().1.isEmpty)
        first.stop()
        #expect(log.list.last=="stop Bluetooth 24k")
        for (rate,channels) in [(48000,4),(24000,1)] {
            let ring=VoiceRing(rate:Double(rate))
            var data=Array(repeating:Float(-1),count:rate/10*channels)
            for index in stride(from:0,to:data.count,by:channels) { data[index]=0.25 }
            data.withUnsafeBufferPointer{ring.append($0.baseAddress!,count:rate/10,stride:channels)}
            let converted=ring.drain()
            #expect(converted.count==1600 && converted.allSatisfy { abs($0-0.25)<0.0001 })
        }
    }
    @Test func diagnosticNeverReturnsAudio() {
        let ring=VoiceRing(rate:48000,presenceOnly:true)
        var sample:Float=0.91
        ring.append(&sample,count:1,stride:1)
        #expect(ring.drain()==[0] && ring.drain().isEmpty)
        ring.reset(enabled:false)
        ring.append(&sample,count:1,stride:1)
        #expect(ring.drain().isEmpty)
    }
    @Test func meetingSurvivesMicrophoneChange() async throws {
        let demo=try ReleaseTests.Demo();defer{demo.remove()}
        let log=Events(),app=make(demo,log)
        app.start()
        try await LoopTests().wait{app.listening}
        app.storeLine(.init(text:"Alpha",source:.microphone,time:Date()),normalized:"Alpha")
        app.configureMic("second")
        await app.micChange?.value
        #expect(app.listening && app.transcript.first?.text=="Alpha" && !app.prefs.includeSystem)
        #expect(log.list==["start system","start second","stop system"])
        app.stop()
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_SILENT_ROUTE"]=="1"))
    func switchWhilePlayingSilence() async throws {
        let system=try VoiceDevices.speaker(nil)
        let other=try #require(VoiceDevices.speakers().first{$0.name=="MiniFuse 2" && $0.id != system.id})
        var player=try AVAudioPlayer(data:VoiceSegments.wav([Float](repeating:0,count:16000*5)))
        player.volume=0
        try VoiceEngine.route(player,to:system)
        guard player.play() else {throw VoiceIssue.speaker}
        defer {player.stop()}
        try await Task.sleep(for:.milliseconds(180))
        for device in [other,system] {
            let before=player.currentTime
            let previous=player
            player=try VoiceEngine.reroute(player,to:device)
            #expect(!previous.isPlaying)
            try await Task.sleep(for:.milliseconds(220))
            #expect(player.currentDevice==device.id && player.isPlaying && player.currentTime>before && player.volume==0)
            print("Silent handoff",device.name,before,player.currentTime)
        }
        #expect(try VoiceDevices.speaker(nil)==system)
        let demo=try ReleaseTests.Demo();defer{demo.remove()}
        let app=make(demo,Events())
        app.enterRoom();app.chooseLayout(.pet);app.continuous=true;app.loadingVoice=true
        app.configureSpeaker(other.id)
        app.configureSpeaker("missing-output")
        #expect(!app.routeError.isEmpty && app.prefs.audio.speakerUID==other.id)
        app.configureSpeaker(nil)
        #expect(app.prefs.audio.speakerUID==nil && app.continuous && app.loadingVoice)
        app.endConversation()
    }
}
