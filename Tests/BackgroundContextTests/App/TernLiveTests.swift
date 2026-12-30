import AVFoundation
import Foundation
import LocalAuthentication
import Security
import Testing
@testable import BackgroundContext

/// Opt in only. Uses a generated phrase, a fake audio input, read-only real Tern queries,
/// and a private output file. The test never opens a microphone or plays through speakers.
@MainActor @Suite("Tern read-only speech path")
struct TernLiveTests {
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_TERN_LIVE"] != nil))
    func syntheticCommandAndReply() async throws {
        let env=ProcessInfo.processInfo.environment
        let dir=URL(fileURLWithPath:try #require(env["BC_TERN_LIVE"]))
        let project=Project(path:try #require(env["BC_TERN_REPO"]))
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let client=TernClient {url,argv,bytes in
            guard argv==["orchestrate","ls","-json"] || argv==["status","-json"] || argv==["orchestrate","check","-"]
            else {throw TernProblem("Only read-only calls allowed")}
            return try await TernClient().invoke(url,argv,bytes)
        }
        let initial=try await client.snapshot(project.url)
        print("CHECK initial",initial.runs.count,"runs",initial.sessions.count,"sessions")
        if let source=env["BC_TERN_PLAN"] {
            let plan=try await client.check(URL(fileURLWithPath:source),root:project.url)
            print("CHECK plan",plan.hash.prefix(12))
        }
        let settings=try Archive().read().audio
        let provider=VoiceProvider(loadKey:{
            let context=LAContext()
            context.interactionNotAllowed=true
            var result:CFTypeRef?
            let lookup:[String:Any]=[kSecClass as String:kSecClassGenericPassword,
                kSecAttrService as String:"app.background-context.openrouter",kSecAttrAccount as String:"api-key",
                kSecUseAuthenticationContext as String:context,kSecReturnData as String:true]
            let status=SecItemCopyMatching(lookup as CFDictionary,&result)
            guard status==errSecSuccess,let bytes=result as? Data,let key=String(data:bytes,encoding:.utf8),!key.isEmpty else {
                print("Keychain status",status)
                throw VoiceIssue.keychain
            }
            return key
        })
        let command=dir.appending(path:"command.wav")
        try #require(!FileManager.default.fileExists(atPath:command.path))
        let bytes=try await provider.synthesize("Покажи запуски.",settings:settings)
        try bytes.write(to:command,options:.withoutOverwriting)
        let sound=try AVAudioPlayer(data:bytes)
        print("CHECK command",sound.format.sampleRate,sound.duration,settings.sttModel,settings.ttsModel,settings.ttsVoice)
        try #require(bytes.starts(with:"RIFF".utf8) && sound.format.sampleRate==24000 && sound.format.channelCount==1)
        let input=RoomTimingTests.SyntheticSpeech(bytes)
        let engine=VoiceEngine(provider:provider,permission:{true},makeInput:{input})
        let app=Assistant(archive:demo.archive)
        app.prefs.projects=[project]
        app.prefs.selected=project.id
        app.prefs.audio=settings
        app.prefs.audio.microphoneOff=false
        app.prefs.includeSystem=true
        let voice=TernVoice(app,client:client,engine:engine)
        var duration=0.0
        engine.testPlayback={data,activity in
            duration=try AVAudioPlayer(data:data).duration
            activity(true,0.5)
            try data.write(to:dir.appending(path:"tern-reply.wav"),options:.withoutOverwriting)
        }
        let start=Date()
        voice.microphone()
        var stages=Set<String>()
        while voice.busy && -start.timeIntervalSinceNow<85 {
            if stages.insert(voice.phase.rawValue).inserted {print("TURN",voice.phase.rawValue)}
            try await Task.sleep(for:.milliseconds(15))
        }
        print("TURN result",voice.transcript,voice.answer,voice.issue,duration,"s")
        #expect(try TernIntent.parse(voice.transcript) == .runs)
        #expect(voice.snapshot==initial)
        #expect(voice.answer.contains("запуск") && duration>1)
        #expect(!voice.busy && !app.ternAudioActive && voice.issue.isEmpty && voice.pending==nil)
        voice.reset()
        if env["BC_TERN_TWO_TURNS"]=="1" {
            try await twoTurns(app,provider:provider,settings:settings,dir:dir)
        }
    }
    // Optional second proof. Even a successful confirmation is routed to a recorder,
    // never to a real Cursor account or a real repository.
    private actor LaunchSink {
        var launches=[[String]]()
        func receive(_ argv:[String]) throws -> Data {
            if argv==["status","-json"] || argv==["orchestrate","ls","-json"] {return Data("[]".utf8)}
            guard argv.count==7,Array(argv.prefix(4))==["new","--agent","cursor-agent","--task"],
                  argv[4].hasPrefix("voice-"),argv[5].hasPrefix("--prompt="),argv[6]=="-json" else {
                throw TernProblem("Unexpected action")
            }
            launches.append(argv)
            return Data(#"{"session":{"id":"example","agent":"cursor-agent","status":"run"}}"#.utf8)
        }
    }
    private func twoTurns(_ app:Assistant,provider:VoiceProvider,settings:AudioSettings,dir:URL) async throws {
        let sink=LaunchSink()
        let client=TernClient {_,args,_ in try await sink.receive(args)}
        let source=RoomTimingTests.SyntheticSpeech(Data())
        let engine=VoiceEngine(provider:provider,permission:{true},makeInput:{source})
        let voice=TernVoice(app,client:client,engine:engine)
        voice.spoken=false
        for (index,sentence) in ["Запусти Курсор, перевір тести кошика.","Підтверджую."].enumerated() {
            let data=try await provider.synthesize(sentence,settings:settings)
            source.pcm=RoomTimingTests.SyntheticSpeech(data).pcm
            voice.microphone()
            let deadline=Date().addingTimeInterval(42)
            while voice.busy,Date()<deadline {try await Task.sleep(for:.milliseconds(25))}
            let requests=await sink.launches
            print("TURN synthetic",voice.transcript,voice.answer,voice.issue,requests.count)
            try #require(!voice.busy && voice.issue.isEmpty && !app.ternAudioActive)
            if index==0 {
                try #require(voice.pending != nil && requests.isEmpty)
            } else {
                try #require(voice.pending==nil && requests.count==1 && requests[0][5].contains("кошик"))
                try JSONEncoder().encode(requests[0]).write(to:dir.appending(path:"launch-args.json"),options:.withoutOverwriting)
            }
        }
        voice.reset()
    }
}
