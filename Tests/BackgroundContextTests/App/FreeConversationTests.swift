import Foundation
import Testing
@testable import BackgroundContext

@Suite("Project-free microphone and chat")
struct FreeConversationTests {
    final class Source:VoiceInput, @unchecked Sendable {
        let lock = NSLock()
        private var pending = false
        private var started = [Bool]()
        private var direct = false
        private var closed = 0
        var requests:[Bool] { lock.withLock { started } }
        var stops:Int { lock.withLock { closed } }
        var asking:Bool { lock.withLock { direct } }
        func start(settings:AudioSettings,includeSystem:Bool) throws {
            lock.withLock { started.append(includeSystem); direct = false }
        }
        func sayPhrase() { lock.withLock { pending = true } }
        func read() throws -> ([Float],[Float]) {
            let phrase = lock.withLock { defer { pending = false }; return pending }
            let signal = phrase ? Array(repeating:Float(0.05),count:8000) + Array(repeating:Float(0),count:12_800) : [Float(0)]
            return (signal,[])
        }
        func setDirect(_ enabled:Bool) { lock.withLock { direct = enabled } }
        func stop() { lock.withLock { closed += 1; pending = false } }
    }
    actor Service {
        var routes = [String]()
        var prompts = [String]()
        var clips = 0
        func reply(_ request:URLRequest) throws -> Data {
            let url = try #require(request.url)
            let bytes = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
            routes.append(url.path)
            if url.path == "/api/v1/audio/transcriptions" {
                #expect(body["model"] as? String == "deepgram/nova-3")
                let input = try #require(body["input_audio"] as? [String:String])
                let base64 = try #require(input["data"])
                #expect(Data(base64Encoded:base64)?.starts(with:"RIFF".utf8) == true)
                clips += 1
                return try JSONSerialization.data(withJSONObject:["text":"Пробна фраза \(clips)"])
            }
            guard url.path == "/api/v1/chat/completions" else { throw VoiceIssue.invalidReply }
            #expect(body["model"] as? String == "openai/gpt-5-mini")
            let messages = try #require(body["messages"] as? [[String:String]])
            prompts.append(messages.first?["content"] ?? "")
            return Data(#"{"choices":[{"message":{"content":"Тестова відповідь"}}]}"#.utf8)
        }
    }
    @MainActor func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(15))
        }
        try #require(condition())
    }
    @Test @MainActor func noProjectThroughRealSegmentationSingleShotAndFollowup() async throws {
        let files = try ReleaseTests.Demo()
        defer { files.remove() }
        let source = Source(), service = Service()
        let provider = VoiceProvider(loadKey:{"test-only"},send:{ try await service.reply($0) })
        let engine = VoiceEngine(provider:provider,permission:{true},makeInput:{source})
        let app = Assistant(archive:files.archive,voiceEngine:engine)
        defer { app.stop() }
        #expect(app.listenEnabled && app.askEnabled && app.project == nil && !app.active && !app.hasSearchSources)
        app.prefs.audio.sttModel = "deepgram/nova-3"
        app.prefs.audio.analysisModel = "openai/gpt-5-mini"
        let before = try Data(contentsOf:files.archive.url)
        app.input = "Незбережене запитання"
        app.refreshCatalog { _ in try await Task.sleep(for:.seconds(1)); throw URLError(.notConnectedToInternet) }
        #expect(app.catalogLoading && app.listenEnabled && app.askEnabled)
        app.start()
        await app.startAudio?.value
        #expect(!app.catalogLoading && app.listening && !app.direct)
        source.sayPhrase()
        try await waitUntil { app.lines.count == 1 }
        #expect(app.lines.first?.text == "Пробна фраза 1")
        #expect(app.voiceContext.contains("Пробна фраза 1"))
        #expect(app.messages.isEmpty && app.hint == nil)
        app.address()
        try await waitUntil { source.asking }
        app.receive(VoiceSegment(text:"Create a task",source:.application,time:Date()))
        #expect(app.direct && !app.busy)
        source.sayPhrase()
        try await waitUntil { app.messages.last?.text == "Тестова відповідь" }
        #expect(app.listening && !app.direct)
        #expect(await service.prompts.first?.contains("Пробна фраза 1") == true)
        #expect(await service.prompts.first?.contains("Create a task") == false)
        app.stop()
        try await waitUntil { source.stops == 1 }
        #expect(!app.active && app.lines.isEmpty && app.voiceContext.isEmpty)
        app.address()
        await app.startAudio?.value
        #expect(app.single && app.direct && app.listening)
        source.sayPhrase()
        try await waitUntil { app.messages.count == 4 && !app.busy }
        try await waitUntil { source.stops == 2 }
        #expect(app.messages.last?.text == "Тестова відповідь")
        #expect(await service.prompts.last?.contains("Пробна фраза 2") == true)
        #expect(await service.prompts.last?.contains("Пробна фраза 3") == true)
        #expect(!app.active && app.input == "Незбережене запитання")
        #expect(source.requests == [false,false])
        #expect(app.access == .assistant && app.prefs.projects.isEmpty && app.project == nil)
        #expect(app.messages.allSatisfy { $0.hits.isEmpty })
        #expect(try Data(contentsOf:files.archive.url) == before)
        #expect(await service.routes == ["/api/v1/audio/transcriptions","/api/v1/audio/transcriptions",
            "/api/v1/chat/completions","/api/v1/audio/transcriptions","/api/v1/chat/completions"])
        app.clearSession()
        #expect(app.directHistory.isEmpty && app.messages.isEmpty)
    }

    @Test @MainActor func permissionKeyTimeoutAndStopBeforeStart() async throws {
        let files = try ReleaseTests.Demo()
        defer { files.remove() }
        let source = Source()
        let unavailable = VoiceEngine(provider:VoiceProvider(loadKey:{throw VoiceIssue.missingKey}),
            permission:{Issue.record("Unexpected permission request"); return false},makeInput:{source})
        let missing = Assistant(archive:files.archive,voiceEngine:unavailable)
        missing.start()
        await missing.startAudio?.value
        #expect(!missing.active && missing.notice.contains("OpenRouter"))
        let provider = VoiceProvider(loadKey:{"test-only"},send:{ _ in throw VoiceIssue.invalidReply })
        let denied = Assistant(archive:files.archive,voiceEngine:VoiceEngine(provider:provider,permission:{false},makeInput:{source}))
        denied.address()
        await denied.startAudio?.value
        #expect(!denied.active && denied.notice.contains("мікрофона"))
        let waiting = VoiceEngine(provider:provider,permission:{ try? await Task.sleep(for:.milliseconds(150)); return true },makeInput:{source})
        let slow = Assistant(archive:files.archive,voiceEngine:waiting)
        slow.startupLimit = .milliseconds(30)
        slow.start()
        #expect(slow.listenEnabled && !slow.askEnabled)
        try await waitUntil { !slow.active }
        #expect(slow.notice.contains("Запуск"))
        slow.start()
        slow.stop()
        await slow.startAudio?.value
        #expect(!slow.active && slow.askEnabled && source.requests.isEmpty)
        slow.busy = true
        #expect(!slow.askEnabled && !slow.listenEnabled && slow.voiceWait != nil)
        slow.listening = true
        #expect(slow.listenEnabled)
        slow.stop()
        slow.busy = false
        slow.setMode(.local)
        slow.prefs.audio.whisperModel = ""
        slow.start()
        await slow.startAudio?.value
        #expect(!slow.active && !slow.notice.isEmpty && source.requests.isEmpty)
    }

    @Test @MainActor func noProjectTextUsesAssistantOnlyAndLocalUsesLocal() async throws {
        let files = try ReleaseTests.Demo()
        defer { files.remove() }
        let calls = ProviderCalls(analyze:{ _,_,mode,_ in
            #expect(mode == .local)
            return "Local"
        },agent:{ _,agent,root,mode,access,confirmed in
            #expect(agent == .codex && root == nil && mode == .online && access == .assistant && !confirmed)
            return "Restricted"
        })
        let app = Assistant(archive:files.archive,calls:calls)
        app.access = .executor
        app.send("Example")
        await app.ask?.value
        #expect(app.messages.last?.text == "Restricted")
        app.setMode(.local)
        app.send("Example",byVoice:true)
        await app.ask?.value
        #expect(app.messages.last?.text == "Local")
        app.draft("Cannot run")
        #expect(app.project == nil && app.editor == nil && app.prefs.projects.isEmpty)
        app.pin(files.project)
        app.leaveProject()
        #expect(app.project == nil && app.prefs.projects.count == 1 && app.messages.isEmpty && app.access == .assistant)
    }
}
