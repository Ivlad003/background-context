import Foundation
import Testing
import CryptoKit
import Security
import LocalAuthentication
import AVFoundation
@testable import BackgroundContext

@MainActor @Suite("Speech path timing, no real microphone")
struct RoomTimingTests {
    final class SyntheticSpeech:VoiceInput {
        var pcm:[Float]
        init(_ bytes:Data) {
            var resample=VoiceResampler(rate:24000)
            pcm=resample.convert(bytes.dropFirst(44).withUnsafeBytes{ data in
                data.bindMemory(to:Int16.self).map{Float($0)/32768}
            })
        }
        func start(settings:AudioSettings,includeSystem:Bool) throws {
            guard !includeSystem else {throw VoiceIssue.invalidReply}
        }
        func read() throws -> ([Float],[Float]) {
            let result=Array(pcm.prefix(640))
            pcm.removeFirst(result.count)
            return (result.isEmpty ? [Float](repeating:0,count:640) : result,[])
        }
        func setDirect(_ enabled:Bool) {}
        func stop(){}
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_SYNTHETIC_WAV"] != nil))
    func liveSyntheticTurn() async throws {
        let path=try #require(ProcessInfo.processInfo.environment["BC_SYNTHETIC_WAV"])
        let bytes=try Data(contentsOf:URL(fileURLWithPath:path))
        guard SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()=="e2e1c04704bbd118bec9f71ea0322a9b8a1d42a2b91419e297955986d0577f97" else {throw VoiceIssue.invalidReply}
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let input=SyntheticSpeech(bytes)
        let provider=VoiceProvider(send:{r in
            let time=Date()
            let data=try await VoiceNetwork.send(r)
            print("Synthetic",r.url?.lastPathComponent ?? "-",Int(-time.timeIntervalSinceNow*1000),"ms")
            return data
        })
        let voice=VoiceEngine(provider:provider,permission:{true},makeInput:{input})
        let app=Assistant(archive:demo.archive,voiceEngine:voice)
        app.setMode(.online)
        app.prefs.language = .ukrainian
        app.prefs.audio.analysisModel="google/gemini-3-flash-preview"
        guard app.project==nil,app.allContext.isEmpty else {throw VoiceIssue.invalidReply}
        var audio=0.0
        voice.testPlayback={data,_ in
            audio+=try AVAudioPlayer(data:data).duration
        }
        app.enterRoom();let start=Date();app.toggleTurn()
        var seen=Set<String>()
        while app.active || app.busy || app.loadingVoice {
            let stage=app.recognizing ? "STT" : app.roomPhase.rawValue
            if seen.insert(stage).inserted {print("TURN",stage,Int(-start.timeIntervalSinceNow*1000))}
            try await Task.sleep(for:.milliseconds(10))
            if -start.timeIntervalSinceNow>80 {app.toggleTurn();break}
        }
        print("TURN COMPLETE",app.messages.count,"messages",audio,"s",app.dialogueSettings.ttsModel,app.dialogueSettings.ttsVoice,app.notice)
        print("Synthetic only",app.messages.map{String($0.text.prefix(100))})
        #expect(seen.contains("STT") && seen.contains("Слухаю"))
        #expect(app.messages.count==2 && audio>0 && !app.active && app.notice.isEmpty)
        #expect(app.messages.first?.text.localizedCaseInsensitiveContains("потяг")==true)
    }
    final class TimedInput:VoiceInput {
        var openAt=Date.distantPast
        var readAt=Date.distantPast
        var closed=false
        func start(settings:AudioSettings,includeSystem:Bool) throws {
            openAt=Date();closed=false
            Thread.sleep(forTimeInterval:0.025)
        }
        func read() throws -> ([Float],[Float]) {
            if readAt == .distantPast {readAt=Date()}
            return ([Float](repeating:0.01,count:320),[])
        }
        func setDirect(_ enabled:Bool) {}
        func stop(){closed=true}
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_MIC_TIMING"]=="1"))
    func measure() async throws {
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let input=TimedInput()
        let provider=VoiceProvider(loadKey:{ Thread.sleep(forTimeInterval:0.300); return "synthetic" },send:{_ in throw VoiceIssue.invalidReply})
        let engine=VoiceEngine(provider:provider,permission:{true},makeInput:{input})
        let app=Assistant(archive:demo.archive,voiceEngine:engine)
        app.prefs.audio.analysisModel="google/gemini-3-flash-preview"
        app.enterRoom()
        for turn in 0..<5 {
            input.readAt = .distantPast
            let start=Date()
            app.toggleTurn()
            let returned=Date()
            while input.readAt == .distantPast && Date().timeIntervalSince(start)<2 {
                try await Task.sleep(for:.milliseconds(1))
            }
            #expect(input.readAt != .distantPast)
            let ready=app.listening
            app.toggleTurn()
            print("TIMING",turn,"action",Int(returned.timeIntervalSince(start)*1000),"open",Int(input.openAt.timeIntervalSince(start)*1000),"buffer",Int(input.readAt.timeIntervalSince(start)*1000),"ready",ready)
            try await Task.sleep(for:.milliseconds(40))
        }
        app.exitRoom()
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_SPEECH_SAMPLE"] != nil))
    func liveSyntheticSpeech() async throws {
        let path=try #require(ProcessInfo.processInfo.environment["BC_SPEECH_SAMPLE"])
        let url=URL(fileURLWithPath:path)
        guard !FileManager.default.fileExists(atPath:path) else {throw VoiceIssue.invalidReply}
        var settings=AudioSettings()
        settings.ttsModel="google/gemini-3.8-flash-tts"
        settings.ttsVoice="Sulafat"
        if let model=ProcessInfo.processInfo.environment["BC_COMPARE"],["eleven-v3","eleven-multilingual-v2"].contains(model) {
            settings.ttsModel="elevenlabs/"+model
            settings.ttsVoice="sarah"
        }
        let provider=VoiceProvider(loadKey:{
            let context=LAContext()
            context.interactionNotAllowed=true
            var result:CFTypeRef?
            let lookup:[String:Any]=[kSecClass as String:kSecClassGenericPassword,
                kSecAttrService as String:"app.background-context.openrouter",kSecAttrAccount as String:"api-key",
                kSecUseAuthenticationContext as String:context,kSecReturnData as String:true]
            let start=Date()
            let status=SecItemCopyMatching(lookup as CFDictionary,&result)
            print("Keychain status",status,"ms",Int(-start.timeIntervalSinceNow*1000))
            guard status==errSecSuccess,let bytes=result as? Data,let key=String(data:bytes,encoding:.utf8),!key.isEmpty else {throw VoiceIssue.keychain}
            return key
        })
        let start=Date()
        let data=try await provider.synthesize("Привіт! Твій потяг вирушає о п’ятій. Маєш час спокійно випити кави.",settings:settings)
        let duration=try AVAudioPlayer(data:data).duration
        #expect(duration>1)
        print("OpenRouter speech",settings.ttsModel,settings.ttsVoice,data.count,"bytes",duration,"s",Int(-start.timeIntervalSinceNow*1000),"ms")
        try data.write(to:url,options:.withoutOverwriting)
    }
}
