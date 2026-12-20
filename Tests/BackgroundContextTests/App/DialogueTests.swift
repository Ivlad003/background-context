import Testing
import Foundation
@testable import BackgroundContext

@MainActor @Suite("Explicit model speech")
struct DialogueTests {
    actor Responses {
        var history=[String]()
        func speak(_ request:URLRequest) throws -> Data {
            #expect(request.url?.path=="/api/v1/audio/speech")
            let data=try #require(request.httpBody)
            let json=try #require(JSONSerialization.jsonObject(with:data) as? [String:String])
            #expect(json["model"]==DialogueSpeech.model && json["voice"]=="sarah")
            history.append(json["input"] ?? "")
            return Data("ID3fakepayload".utf8)
        }
    }
    @Test func queueConsentAndStop() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let service=Responses()
        let voice=VoiceEngine(provider:VoiceProvider(loadKey:{"test"},send:{try await service.speak($0)}))
        let app=Assistant(archive:demo.archive,voiceEngine:voice)
        app.setMode(.local)
        app.enterRoom()
        var plays=0,playing=false
        voice.testPlayback={_,callback in
            #expect(!playing)
            playing=true
            defer{playing=false}
            plays+=1
            callback(true,0.5)
            #expect(app.roomSpeaking)
            try await Task.sleep(for:.milliseconds(40))
            callback(false,0)
        }
        let text="До зупинки залишилося декілька хвилин. "+String(repeating:"Зачекайте трохи. ",count:26)
        let line=Exchange(text:text)
        app.add(line);app.roomLine=line.id
        app.offerRoomSpeech(line,text:text,allowLocal:true)
        #expect(app.roomExport==line.id && !app.loadingVoice)
        #expect(await service.history.isEmpty)
        app.readRoomOnce(line.id)
        await app.speaking?.value
        #expect(plays==2 && !app.loadingVoice && !app.roomSpeaking)
        #expect(await service.history==DialogueSpeech.parts(text))
        app.readRoomOnce(line.id)
        #expect(!app.loadingVoice)
        app.offerRoomSpeech(line,text:text,allowLocal:false)
        #expect(app.roomExport==nil)
        app.playDialogue(DialogueSpeech.sample)
        for _ in 0..<100 where !app.roomSpeaking {try await Task.sleep(for:.milliseconds(2))}
        app.exitRoom()
        await app.speaking?.value
        #expect(!app.loadingVoice && !app.roomSpeaking && !app.active && !playing)
    }
    @Test func cleanSpeech() {
        #expect(DialogueSpeech.parts("## **Вітаю!** [1] [Час](https://example.org) — п’ята. [whispers]") == ["Вітаю! Час — п’ята."])
        #expect(DialogueSpeech.parts(String(repeating:"Добрий день! ",count:240)).joined(separator:" ").last=="!")
    }
    @Test func noFallback() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let voice=VoiceEngine(provider:VoiceProvider(loadKey:{throw VoiceIssue.missingKey},send:{_ in Issue.record("No network");throw VoiceIssue.invalidReply}))
        voice.testPlayback={_,_ in Issue.record("No playback")}
        let app=Assistant(archive:demo.archive,voiceEngine:voice)
        app.enterRoom()
        app.playDialogue(DialogueSpeech.sample)
        await app.speaking?.value
        #expect(!app.loadingVoice && app.notice.contains("OpenRouter"))
        #expect(!DialogueSpeech.safe("Authorization: Bearer example"))
        #expect(!DialogueSpeech.safe("Sample [приховано] value"))
    }
}
