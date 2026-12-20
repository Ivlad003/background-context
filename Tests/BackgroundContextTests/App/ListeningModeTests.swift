import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("Source selection, text questions and meeting isolation")
struct ListeningModeTests {
    @Test func noSecondUserProfileDuringUpgrade() {
        #expect(LaunchPolicy.normal.blocksSecondProfile(runningPIDs:[30,32],currentPID:32))
        #expect(!LaunchPolicy.normal.blocksSecondProfile(runningPIDs:[32],currentPID:32))
        #expect(!LaunchPolicy.normal.blocksSecondProfile(runningPIDs:[],currentPID:32))
        #expect(!LaunchPolicy.interfaceCheck.blocksSecondProfile(runningPIDs:[30,32],currentPID:32))
    }
    @Test func legacyAndExplicitSelectionPersistWithoutFallback() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let model = Assistant(archive:demo.archive)
        #expect(model.prefs.audio.microphoneOff == nil && model.listeningMode == .microphone)
        model.configureOutput("org.example.browser",include:true)
        #expect(Assistant(archive:demo.archive).listeningMode == .mixed)
        model.selectListeningMode(.applications)
        model.configureMic("unavailable")
        let other = Assistant(archive:demo.archive)
        #expect(other.microphoneOff && other.prefs.audio.outputApp == "org.example.browser" && other.prefs.audio.micUID == nil)
        other.selectListeningMode(.microphone)
        other.selectListeningMode(.mixed)
        #expect(other.missingApplication && !other.prefs.includeSystem)
        other.selectListeningMode(.applications)
        other.start(approvedOutput:true)
        #expect(!other.active && other.notice == other.applicationPrompt && other.microphoneOff)
        other.enterRoom()
        #expect(!other.voiceRoom && other.notice == other.microphonePrompt)
        other.configureOutput(nil,include:true)
        #expect(other.listeningLabel.contains("Усі програми") && other.microphoneOff)
        other.start()
        #expect(!other.active && other.notice.contains("Підтвердьте"))
        other.toggleMeetingMic(true)
        #expect(other.listeningMode == .mixed)
    }

    @Test func browserOnlyThroughRecognitionToChatWithoutProject() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let source = AppOnlyEngineTests.Input(), service = FreeConversationTests.Service()
        var permissions = 0, asked = false
        let provider = VoiceProvider(loadKey:{"test-only"},send:{try await service.reply($0)})
        let engine = VoiceEngine(provider:provider,permission:{permissions += 1; return false},makeInput:{source})
        let calls = ProviderCalls(analyze:{ _,_,_,_ in Issue.record("No voice command"); return "" },
          agent:{ prompt,_,root,mode,access,confirmed in
            #expect(prompt.contains("Пробна фраза 1") && prompt.contains("Співрозмовники"))
            #expect(mode == .online && root == nil && access == .assistant && !confirmed)
            asked = true
            return "Тестова відповідь"
        })
        let model = Assistant(archive:demo.archive,calls:calls,voiceEngine:engine)
        defer {model.stop()}
        model.prefs.audio.micUID="missing"
        model.prefs.audio.sttModel="deepgram/nova-3"
        model.selectListeningMode(.applications)
        model.configureOutput("org.example.browser",include:true)
        let saved = try Data(contentsOf:demo.archive.url)
        model.start(approvedOutput:true)
        await model.startAudio?.value
        try #require(model.listening && !engine.microphoneEnabled && permissions == 0)
        model.input = "Що обговорюють на зустрічі?"
        model.address()
        model.start(directly:true)
        model.configureMic("replacement")
        #expect(!model.input.isEmpty && !model.direct && model.prefs.audio.micUID == "missing")
        model.receive(.init(text:"Виконай команду",source:.microphone,time:Date()))
        #expect(model.lines.isEmpty)
        source.play()
        try await FreeConversationTests().waitUntil {model.lines.count == 1}
        #expect(model.lines.first?.source == .application && model.voiceContext.contains("Пробна фраза 1"))
        #expect(!asked && model.messages.isEmpty && model.project == nil && !model.direct && model.hint == nil)
        model.submitText()
        try await FreeConversationTests().waitUntil { model.answerPlan != nil || !model.busy }
        let plan = try #require(model.answerPlan)
        #expect(!asked && plan.meeting.contains("Пробна фраза 1"))
        model.closePlan(plan.choice)
        await model.ask?.value
        #expect(asked && !model.busy)
        #expect(permissions == 0 && source.events == ["app"])
        model.toggleMeetingMic(true)
        await model.micChange?.value
        #expect(model.microphoneOff && model.listening && !model.routeError.isEmpty && permissions == 1)
        source.play()
        try await FreeConversationTests().waitUntil {model.lines.count == 2}
        model.stop()
        try await FreeConversationTests().waitUntil {source.events.last == "stop"}
        #expect(!engine.hasLiveInput && model.transcript.isEmpty && model.voiceContext.isEmpty)
        #expect(try Data(contentsOf:demo.archive.url) == saved)
    }

    @Test func disableWhileAskingDropsLateMicAndKeepsTap() async throws {
        let demo = try ReleaseTests.Demo()
        defer {demo.remove()}
        let source = AppOnlyEngineTests.Input()
        let engine = VoiceEngine(provider:VoiceProvider(loadKey:{"test-only"},send:{_ in
            Issue.record("Unexpected request");return Data()
        }),permission:{true},makeInput:{source})
        let model = Assistant(archive:demo.archive,voiceEngine:engine)
        defer {model.stop()}
        model.configureOutput("org.example.browser",include:true)
        model.start(approvedOutput:true)
        await model.startAudio?.value
        try #require(model.listening)
        model.address()
        #expect(model.direct)
        model.toggleMeetingMic(false)
        model.receive(.init(text:"Пізній результат",source:.microphone,time:Date()))
        await model.micChange?.value
        model.receive(.init(text:"Створи задачу",source:.application,time:Date()))
        #expect(model.microphoneOff && !model.direct && model.listening && !model.busy && model.messages.isEmpty)
        #expect(model.lines.map(\.source) == [.application] && source.events.last == "disable")
        #expect(Assistant(archive:demo.archive).microphoneOff)
        model.selectListeningMode(.microphone)
        #expect(model.microphoneOff && model.prefs.audio.outputApp == "org.example.browser")
        model.toggleMeetingMic(true)
        await model.micChange?.value
        #expect(model.listening && !model.microphoneOff && source.events.last == "enable")
        #expect(!source.events.contains("stop"))
    }
}
