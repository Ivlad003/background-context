import AppKit
import Testing
import Translation
import ScreenCaptureKit
@testable import BackgroundContext

@Suite("Questions during a call")
@MainActor struct LiveContextTests {
    private func withAgent(_ demo:ReleaseTests.Demo,_ requests: GuidanceIntegrationTests.Requests) -> Assistant {
        Assistant(archive:demo.archive,calls:ProviderCalls(analyze:{ _,text,_,_ in await requests.append("voice",text) },
            agent:{ text,_,_,_,_,_ in await requests.append("chat",text) }))
    }
    @Test func typedQuestionFindsSpeakersAndBothProjectSources() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let requests = GuidanceIntegrationTests.Requests()
        let app = withAgent(demo,requests)
        for i in 0..<31 { _ = try demo.write("Plan\(i).md","# SectionLimit controls the maximum number of sections. PRIVATE_DOC") }
        _ = try demo.write("View.ts","const SectionLimit = 7 // PRIVATE_CODE")
        app.pin(demo.project)
        app.editProject { $0.sources.semantic = false; $0.sources.web = false }
        app.listening = true
        let now = Date()
        app.storeLine(.init(text:"",source:.application,time:now),normalized:"Can we change SectionLimit for this template?")
        app.storeLine(.init(text:"",source:.application,time:now.addingTimeInterval(1)),normalized:"Let's add two extra generic sections. token=example123")
        app.storeLine(.init(text:"",source:.microphone,time:now.addingTimeInterval(2)),normalized:"Добре")
        app.send("Яке питання зараз обговорють?")
        app.storeLine(.init(text:"",source:.application,time:now.addingTimeInterval(3)),normalized:"RaceMarker")
        await app.ask?.value
        let first = try #require(await requests.calls.first?.1)
        #expect(first.contains("two extra generic sections") && first.contains("Співрозмовники"))
        #expect(!first.contains("PRIVATE_DOC") && !first.contains("PRIVATE_CODE"))
        #expect(!first.contains("example123") && !first.contains("RaceMarker"))
        let hits = try #require(app.messages.last?.hits)
        #expect(hits.first?.live == .transcript)
        #expect(hits.contains { $0.title.hasSuffix(".md") })
        #expect(hits.contains { $0.title == "View.ts" })
        app.editProject { $0.shareSnippets = true }
        app.send("What are they discussing now?")
        await app.ask?.value
        let second = try #require(await requests.calls.last?.1)
        #expect(second.contains("PRIVATE_DOC") && second.contains("PRIVATE_CODE"))
        #expect(second.contains("RaceMarker"))
        app.stop()
        #expect(app.transcript.isEmpty && app.voiceContext.isEmpty)
        #expect(!app.messages.flatMap(\.hits).contains { $0.live != nil && !$0.detail.isEmpty })
        #expect(!(try String(contentsOf:demo.archive.url,encoding:.utf8)).contains("extra generic"))
    }

    @Test func olderExchangeAndNoProjectSearch() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let requests = GuidanceIntegrationTests.Requests()
        let app = withAgent(demo,requests)
        app.listening = true
        app.prefs.includeSystem = true
        let now = Date()
        for i in 0..<32 {
            app.receive(.init(text:i == 3 ? "We agreed on DeliveryWindow for Friday" : "Other topic \(i)",
                              source:.application,time:now.addingTimeInterval(Double(i))))
        }
        #expect(app.lines.count == 8 && app.hasSearchSources)
        app.send("DeliveryWindow",searchOnly:true)
        await app.ask?.value
        #expect(await requests.calls.isEmpty)
        #expect(app.messages.last?.hits.first?.detail.contains("Friday") == true)
        app.send("Яке рішення щодо DeliveryWindow?")
        await app.ask?.value
        #expect(await requests.calls.first?.1.contains("Friday") == true)
        app.send("UnrelatedSeaTurtle")
        await app.ask?.value
        #expect(await requests.calls.last?.1.contains("Friday") == false)
        app.clearSession()
        #expect(!app.hasSearchSources && app.messages.isEmpty)
    }

    @Test func fallbackUsesTheConversationAndExplainsMissingContext() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let app = Assistant(archive:demo.archive,calls:ProviderCalls(analyze:{ _,_,_,_ in throw AgentError.failed },
            agent:{ _,_,_,_,_,_ in throw AgentError.failed }))
        app.send("Яке питання зараз обговорюють?")
        await app.ask?.value
        #expect(app.messages.last?.text.contains("Слухати") == true)
        app.listening = true
        app.prefs.includeSystem = true
        app.receive(.init(text:"The limit is still open for review.",source:.application,time:Date()))
        app.send("Яке питання зараз обговорють?")
        await app.ask?.value
        #expect(app.messages.last?.text.contains("open for review") == true)
        #expect(!app.notice.isEmpty)
        app.stop()
        app.send("UnknownToken")
        await app.ask?.value
        #expect(app.messages.last?.mine == false)
        #expect(!app.messages.last!.text.contains("open for review"))
    }

    @Test func windowPrivacyIntervalAndCleanup() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let requests = GuidanceIntegrationTests.Requests()
        let app = withAgent(demo,requests)
        #expect(app.windowSession == nil && !app.shareWindowText && app.prefs.captureInterval == 1)
        app.prefs.windowSeconds = 5
        let again = Assistant(archive:demo.archive)
        #expect(again.prefs.captureInterval == 5 && again.windowSession == nil)
        for seconds in [-1,1,5,60,300] {
            let c = WindowSession.configuration(size:.init(width:1700,height:900),scale:2,seconds:seconds)
            #expect(c.minimumFrameInterval.seconds == Double(min(60,max(1,seconds))))
            #expect(!c.capturesAudio && !c.captureMicrophone && !c.includeChildWindows && c.width == 2048)
        }
        let session = WindowSession()
        app.windowSession = session
        let frame = WindowFrame(session:session.id,observation:.init(text:"BlueNavigation Heading",time:Date()),jpeg:Data())
        app.receiveFrame(frame)
        app.receiveFrame(frame)
        #expect(app.windowHistory.count == 1 && app.hasSearchSources)
        app.send("Що на екрані?")
        await app.ask?.value
        #expect(await requests.calls.isEmpty)
        #expect(app.messages.last?.hits.first?.detail.contains("BlueNavigation") == true)
        app.shareWindowText = true
        app.send("Що на екрані?")
        await app.ask?.value
        #expect(await requests.calls.last?.1.contains("BlueNavigation") == true)
        app.stopWindow()
        app.receiveFrame(frame)
        #expect(app.lastFrame == nil && app.windowHistory.isEmpty && !app.hasSearchSources)
        #expect(!app.shareWindowText && app.threadText.isEmpty)
        #expect(!(try String(contentsOf:demo.archive.url,encoding:.utf8)).contains("BlueNavigation"))
    }

    @Test func syntheticVisionOCRAndExplicitImage() async throws {
        let size = NSSize(width:960,height:230)
        let art = NSImage(size:size)
        art.lockFocus()
        NSColor.white.setFill()
        NSRect(origin:.zero,size:size).fill()
        ("The template supports seven sections" as NSString).draw(at:NSPoint(x:35,y:80),
            withAttributes:[.font:NSFont.systemFont(ofSize:40),.foregroundColor:NSColor.black])
        art.unlockFocus()
        let cg = try #require(art.cgImage(forProposedRect:nil,context:nil,hints:nil))
        let frame = try WindowFrame.preview(cg,session:UUID(),time:Date())
        let recognized = try await Task.detached { try WindowFrame.recognize(cg,level:.fast) }.value
        #expect(recognized.lowercased().contains("template"))
        #expect(NSImage(data:frame.jpeg) != nil)
        let data = frame.jpeg.base64EncodedString()
        let figmaOCR = try await Task.detached {
            try FigmaNode.recognize(["content":[["type":"image","data":data,"mimeType":"image/jpeg"]]])
        }.value
        #expect(figmaOCR.lowercased().contains("template"))
        let provider = VoiceProvider(loadKey:{"test"},send:{ request in
            let data = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
            let messages = try #require(json["messages"] as? [[String:Any]])
            let parts = try #require(messages.first?["content"] as? [[String:Any]])
            #expect((parts.last?["image_url"] as? [String:String])?["url"] == "data:image/jpeg;base64," + frame.jpeg.base64EncodedString())
            return Data(#"{"choices":[{"message":{"content":"Seven sections"}}]}"#.utf8)
        })
        let result = try await provider.analyze("Read image",mode:.online,settings:AudioSettings(),image:frame.jpeg)
        #expect(result == "Seven sections")
    }

    @Test func localHintTranslationAndOriginal() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let model = Assistant(archive:demo.archive)
        model.prefs.hintLanguage = .uk
        model.prefs.translateHints = true
        let original = "The maximum number of sections is seven. See `SectionLimit`"
        let item = Exchange(text:original,hint:true)
        let result = try await HintTranslation.translated(original) { _ in "Переклад" }
        #expect(result.contains("SectionLimit") && result.contains("Переклад"))
        model.add(item)
        await model.translationCheck?.value
        if #available(macOS 26.0,*), await LanguageAvailability().status(from:Locale.Language(identifier:"en"),to:HintLanguage.uk.language) == .installed {
            let hint = try #require(model.messages.first)
            #expect(hint.original == original && hint.text != original)
            #expect(hint.text.contains("SectionLimit") && hint.text.range(of:"[а-яА-ЯіІ]",options:.regularExpression) != nil)
            model.translateHint(hint)
            #expect(model.messages.first?.text == original)
        }
        let again = Assistant(archive:demo.archive)
        #expect(again.prefs.translateHints == true && again.prefs.hintLanguage == .uk)
    }
}

extension LiveContextTests {
    @Test func staleWindowResultCannotReplaceNewFrame() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let app = Assistant(archive:demo.archive)
        let session = WindowSession()
        app.windowSession = session
        let date = Date()
        func send(_ text:String,_ offset:Double) {
            app.receiveFrame(WindowFrame(session:session.id,observation:.init(text:text,time:date.addingTimeInterval(offset)),jpeg:Data()))
        }
        send("First slide",0)
        send("",1)
        send("Updated first slide",0)
        #expect(app.searchableFrames.last?.text == "")
        #expect(app.lastFrame?.observation.time == date.addingTimeInterval(1))
        send("Second slide",1)
        #expect(app.searchableFrames.last?.text == "Second slide")
        app.stopWindow()
        #expect(app.searchableFrames.isEmpty)
    }

    /// Opt-in smoke test. Only the literal synthetic examples below reach the configured CLI.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BC_SYNTHETIC_CHAT"] == "1"))
    func syntheticCLI() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let app = Assistant(archive:demo.archive)
        app.pin(demo.project)
        app.editProject { $0.sources.web = false; $0.shareSnippets = true; $0.agent = .codex }
        _ = try demo.write("Example.md","PanelLimit starts at 3.")
        _ = try demo.write("Panel.swift","let PanelLimit = 3")
        app.listening = true
        app.storeLine(.init(text:"",source:.application,time:Date()),normalized:"Should we change PanelLimit from 3 to 8 for the template? No final decision yet.")
        app.send("Яке питання зараз обговорють? Вкажи числа цифрами.")
        await app.ask?.value
        let answer = try #require(app.messages.last)
        #expect(!answer.mine && app.notice.isEmpty && answer.text.contains("8") && answer.text.contains("3"))
        #expect(answer.hits.count == 3)
        print("Synthetic chat · " + answer.text)
    }
}
