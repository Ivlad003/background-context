import Foundation
import AVFoundation
import Testing
@testable import BackgroundContext

@Suite("Catalog, model selection and dispatch")
struct VoiceCatalogTests {
    typealias Row = [String:Any]
    static func speech(_ voices:[String], _ formats:[String], stream:[String] = ["audio"]) -> Row {
        ["input_modalities":[["type":"text"]],"output_modalities":[["type":"speech","supported_parameters":[
            "response_format":["type":"enum","values":formats],
            "voice":["type":"enum","values":voices],
            "stream_format":["type":"enum","values":stream]
        ]]]]
    }
    static func row(_ id:String, base:Row, endpoints:[Row]) -> Row {
        var entry = base
        entry["name"] = "Demo Narrator"
        entry["id"] = id
        entry["endpoints"] = endpoints
        return entry
    }
    static func payload(_ rows:[Row]) throws -> Data {
        try JSONSerialization.data(withJSONObject:["data":rows])
    }
    static func sample(_ request:URLRequest) throws -> Data {
        guard request.httpMethod == "GET", request.value(forHTTPHeaderField:"Authorization") == nil,
              request.value(forHTTPHeaderField:"Cookie") == nil,request.httpBody == nil,
              let url = request.url?.absoluteString,let route = VoiceCatalog.Endpoints(rawValue:url)
        else { throw VoiceIssue.invalidReply }
        switch route {
        case .recognition:
            let base:Row = ["input_modalities":[["type":"audio"]],"output_modalities":[["type":"transcription",
                "supported_parameters":["response_format":["type":"enum","values":["json"]]]]]]
            return try payload([row("demo/recognize",base:base,endpoints:[base])])
        case .chat:
            return try payload([["name":"Demo Analyst","id":"demo/analyst","supported_parameters":["max_tokens"],
                                 "endpoints":["/api/v1/chat/completions"],"architecture":["input_modalities":["text"],"output_modalities":["text"]]]])
        case .speech:
            let base = speech(["Alpha","Beta"],["mp3"])
            return try payload([row("demo/reader",base:base,endpoints:[base])])
        }
    }
    actor Spy {
        var paths = [String]()
        func receive(_ request:URLRequest) throws -> Data {
            paths.append(request.url?.absoluteString ?? "")
            return try VoiceCatalogTests.sample(request)
        }
    }

    @Test func modelEndpointVoiceAndFormatMustIntersect() throws {
        let first = Self.speech(["Marie","Kai"],["mp3","pcm"])
        let second = Self.speech(["Marie"],["mp3"])
        let raw = Self.speech(["Kai"],["pcm"])
        let sse = Self.speech(["Marie"],["mp3"],stream:["sse"])
        let missing = Self.speech([],["mp3"])
        let invalid = [
            Self.row("unsupported/pcm",base:raw,endpoints:[raw]),
            Self.row("unsupported/sse",base:sse,endpoints:[sse]),
            Self.row("unsupported/missing",base:missing,endpoints:[missing]),
            Self.row("unsupported/mixed",base:first,endpoints:[raw,second]),
            Self.row("bad/params:online",base:first,endpoints:[first])]
        let accepted = Self.row("demo/narrator",base:first,endpoints:[first,second])
        let list = try AudioCatalog.parse(Self.payload(invalid + [accepted]),role:.tts)
        #expect(list.count == 1)
        #expect(list.first?.id == "demo/narrator")
        #expect(list.first?.voices == ["Marie"])
        #expect(list.first?.format == "mp3")
        #expect(throws:VoiceIssue.self) { try AudioCatalog.parse(Self.payload(invalid),role:.tts) }
    }

    @Test func bundleSearchAndLegacySelection() throws {
        let catalog = VoiceCatalog.bundled
        #expect(catalog.transcription.count > 4)
        #expect(catalog.analysis.count > 100)
        #expect(catalog.speech.count > 3)
        for id in ["openai/whisper-large-v3-turbo","openai/whisper-1","openai/gpt-4o-transcribe","openai/gpt-4o-mini-transcribe"] {
            #expect(catalog.find(.stt,id)?.format == "json")
        }
        let stt = try #require(catalog.find(.stt,"openai/whisper-large-v3-turbo"))
        #expect(stt.matches("GroQ Turbo"))
        #expect(stt.matches("OPENAI/WHISPER"))
        #expect(!stt.matches("absent provider"))
        for id in ["google/gemini-2.5-flash-tts","google/gemini-2.5-pro-tts","google/gemini-3.8-flash-tts"] {
            let model = try #require(catalog.find(.tts,id))
            #expect(model.format == "wav")
            #expect(Set(["Kore","Puck","Zephyr","Charon","Aoede","Leda","Fenrir","Orus"]).isSubset(of:Set(model.voices)))
        }
        let original = AudioSettings()
        #expect(throws:VoiceIssue.self) { try catalog.selecting(.tts,id:"elevenlabs/eleven-v3",in:original) }
        #expect(throws:VoiceIssue.self) { try catalog.selecting(.tts,id:"elevenlabs/eleven-v3",voice:"George",in:original) }
        let pair = try catalog.selecting(.tts,id:"elevenlabs/eleven-v3",voice:"george",in:original)
        #expect(pair.ttsVoice == "george" && pair.ttsModel == "elevenlabs/eleven-v3")
        #expect(pair.analysisModel == original.analysisModel && pair.sttModel == original.sttModel)
        #expect(!CatalogModel(id:"demo/x",name:"Demo",expires:"2000-01-01").isCurrent)
    }

    @Test @MainActor func anonymousManualRefreshCacheAndFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let archive = Archive(directory:directory)
        let app = Assistant(archive:archive)
        app.prefs.audio.whisperModel = "/synthetic/whisper.bin"
        app.prefs.audio.ollamaModel = "lab/here:small"
        app.chooseModel(.tts,id:"elevenlabs/eleven-v3",voice:"george")
        let original = app.prefs.audio
        let before = try Data(contentsOf:archive.url)
        let spy = Spy()
        app.refreshCatalog { try await spy.receive($0) }
        await app.catalogRequest?.value
        #expect(app.catalogProblem.isEmpty)
        #expect(!app.catalogLoading)
        #expect(await spy.paths.sorted() == VoiceCatalog.Endpoints.allCases.map(\.rawValue).sorted())
        #expect(app.prefs.audio == original)
        #expect(try Data(contentsOf:archive.url) == before)
        #expect(app.catalog.speech.first?.id == "demo/reader")
        #expect(throws:VoiceIssue.self) { try app.catalog.require(.tts,original) }
        let restored = Assistant(archive:archive)
        #expect(restored.catalog == app.catalog && restored.voice.catalog == app.catalog)
        #expect(restored.prefs.audio == original)
        let intact = try Data(contentsOf:archive.catalogFile)
        restored.refreshCatalog { request in
            if request.url?.path == "/api/v1/models" { throw URLError(.notConnectedToInternet) }
            return try Self.sample(request)
        }
        await restored.catalogRequest?.value
        #expect(!restored.catalogProblem.isEmpty)
        #expect(restored.catalog == app.catalog && restored.prefs.audio == original)
        #expect(try Data(contentsOf:archive.catalogFile) == intact)
        restored.refreshCatalog { _ in Data("{}".utf8) }
        await restored.catalogRequest?.value
        #expect(try Data(contentsOf:archive.catalogFile) == intact)
        restored.chooseModel(.tts,id:"demo/reader",voice:"Beta")
        #expect(restored.prefs.audio.ttsVoice == "Beta" && restored.prefs.audio.ttsModel == "demo/reader")
        #expect(restored.prefs.audio.whisperModel == original.whisperModel && restored.prefs.audio.ollamaModel == original.ollamaModel)
        try Data("broken".utf8).write(to:archive.catalogFile)
        let recovered = Assistant(archive:archive)
        #expect(recovered.catalog == VoiceCatalog.bundled)
        #expect(recovered.prefs.audio == restored.prefs.audio)
    }

    @Test @MainActor func localBlocksCatalogAndCancelsPendingRefresh() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let archive = Archive(directory:directory)
        let app = Assistant(archive:archive)
        let spy = Spy()
        app.refreshCatalog { request in
            try await Task.sleep(for:.milliseconds(100))
            return try await spy.receive(request)
        }
        let task = app.catalogRequest
        app.setMode(.local)
        await task?.value
        app.refreshCatalog { try await spy.receive($0) }
        await #expect(throws:VoiceIssue.self) {
            _ = try await VoiceCatalog.download(mode:.local) { try await spy.receive($0) }
        }
        #expect(await spy.paths.isEmpty && !app.catalogLoading)
        #expect(app.catalogRequest == nil)
        #expect(!FileManager.default.fileExists(atPath:archive.catalogFile.path))
        let settings = app.prefs.audio
        app.chooseModel(.stt,id:"openai/whisper-1")
        #expect(app.prefs.audio == settings)
    }

    @Test func providerUsesExactIDsCodecsAndTokenParameters() async throws {
        // A single 24 kHz mono MPEG frame of generated silence, repeated without playing.
        let frame = try #require(Data(base64Encoded:"//NExAAAAANIAAAAAExBTUU0LjFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVTEFNRTQu"))
        let mp3 = Data(Array(repeating:frame,count:10).joined())
        let catalog = VoiceCatalog.bundled
        var settings = try catalog.selecting(.tts,id:"elevenlabs/eleven-v3",voice:"george",in:AudioSettings())
        settings.analysisModel = "openai/gpt-5-mini"
        settings.sttModel = "deepgram/nova-3"
        let provider = VoiceProvider(loadKey:{ "synthetic" },send:{ request in
            let bytes = try #require(request.httpBody)
            let data = try #require(JSONSerialization.jsonObject(with:bytes) as? Row)
            switch request.url?.lastPathComponent {
            case "speech":
                #expect(data["model"] as? String == "elevenlabs/eleven-v3")
                #expect(data["voice"] as? String == "george")
                #expect(data["response_format"] as? String == "mp3")
                #expect(data["stream_format"] as? String == "audio")
                return mp3
            case "transcriptions":
                #expect(data["model"] as? String == "deepgram/nova-3")
                #expect(data["response_format"] as? String == "json")
                #expect(data["language"] as? String == "en")
                return Data(#"{"text":"hello"}"#.utf8)
            case "completions":
                #expect(data["model"] as? String == "openai/gpt-5-mini")
                #expect(data["max_completion_tokens"] as? Int == 1200 && data["max_tokens"] == nil)
                #expect((data["provider"] as? [String:String])?["data_collection"] == "deny")
                return Data(#"{"choices":[{"message":{"content":"test"}}]}"#.utf8)
            default: throw VoiceIssue.invalidReply
            }
        },catalog:catalog)
        let result = try await provider.synthesize("test",settings:settings)
        let player = try AVAudioPlayer(data:result)
        #expect(!player.isPlaying && player.duration > 0)
        let wave = VoiceSegments.wav(Array(repeating:0,count:1000))
        let transcribed = try await provider.transcribe(wave,mode:.online,settings:settings,language:.english)
        #expect(transcribed == "hello")
        #expect(try await provider.analyze("test",mode:.online,settings:settings) == "test")
        let incompatible = VoiceProvider(loadKey:{"synthetic"},send:{ _ in wave },catalog:catalog)
        await #expect(throws:VoiceIssue.self) { _ = try await incompatible.synthesize("test",settings:settings) }
        let missing = VoiceProvider(loadKey:{ Issue.record("Read key for missing model"); throw VoiceIssue.invalidReply },send:{ _ in
            Issue.record("Called provider for missing model"); return Data()
        },catalog:catalog)
        settings.ttsModel = "absent/voice"
        await #expect(throws:VoiceIssue.self) { _ = try await missing.synthesize("test",settings:settings) }
    }
}
