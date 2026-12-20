import Foundation
import Testing
@testable import BackgroundContext

/// Synthetic samples and an in-memory STT transport only. No real device,
/// Keychain, OS permission dialog, provider or installed model is needed.
@MainActor @Suite("Meeting audio without a microphone")
struct AppOnlyEngineTests {
    final class Input: VoiceInput, @unchecked Sendable {
        private let lock = NSLock()
        private var history = [String]()
        private var mic = false
        private var application = [Float]()
        private var disconnected = false
        private var reads = 0
        var events: [String] { lock.withLock { history } }
        var polls: Int { lock.withLock { reads } }

        func start(settings:AudioSettings, includeSystem:Bool) throws {
            try lock.withLock {
                guard includeSystem else { throw VoiceIssue.microphoneUnavailable }
                mic = settings.microphoneOff != true
                history.append(mic ? "mixed" : "app")
            }
        }
        func read() throws -> ([Float],[Float]) {
            try lock.withLock {
                guard !disconnected else { throw VoiceIssue.applicationUnavailable }
                reads += 1
                defer { application = [] }
                return (mic ? [0] : [],application)
            }
        }
        func play() {
            lock.withLock {
                application = [Float](repeating:0.2,count:8_000) + [Float](repeating:0,count:12_800)
            }
        }
        func loseSource() { lock.withLock { disconnected = true } }
        func setMicrophoneEnabled(_ enabled:Bool, uid:String?) throws -> String? {
            try lock.withLock {
                history.append(enabled ? "enable" : "disable")
                if enabled && uid == "missing" { throw VoiceIssue.microphoneUnavailable }
                mic = enabled
                return enabled ? uid : nil
            }
        }
        func setDirect(_ enabled:Bool) { lock.withLock { history.append(enabled ? "direct" : "resume") } }
        func stop() { lock.withLock { mic=false; history.append("stop") } }
    }

    private func waitFor(_ condition:() -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(9)
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for:.milliseconds(15)) }
        try #require(condition())
    }
    private func makeEngine(_ source:Input, permission:@escaping () async -> Bool) -> VoiceEngine {
        let mock = VoiceProvider(loadKey:{"test-only"},send:{ request in
            #expect(request.url?.path == "/api/v1/audio/transcriptions")
            return Data(#"{"text":"synthetic playback"}"#.utf8)
        })
        return VoiceEngine(provider:mock, permission:permission, makeInput:{source})
    }

    @Test func noDeviceNoPermissionPauseResumeAndLoss() async throws {
        let source = Input()
        var permissions = 0
        let voice = makeEngine(source) { permissions += 1; return false }
        defer { voice.stop() }
        var settings = AudioSettings()
        settings.micUID = "missing"
        settings.microphoneOff = true
        settings.outputApp = "org.example.browser"
        var lines = [VoiceSegment](), errors = [String]()
        var appSignal = false
        voice.onApplicationLevel = { if $0 > 0 { appSignal = true } }
        voice.onInputLevel = { _ in Issue.record("Unexpected mic level") }
        let restored = try JSONDecoder().decode(AudioSettings.self,from:JSONEncoder().encode(settings))
        try await voice.start(mode:.online,settings:restored,includeSystem:true,language:.ukrainian,
            onSegment:{ lines.append($0) },onActivity:{ channel,_ in #expect(channel == .application) },
            onError:{ errors.append($0) })
        voice.setDirect(true)
        voice.setDirect(false)
        await #expect(throws: CancellationError.self) { _ = try await voice.changeMicrophone(to:"other") }
        source.play()
        try await waitFor { lines.count == 1 }
        let first = source.polls
        // Exceed the old empty-buffer watchdog with no mic AND no app packets.
        try await waitFor { source.polls > first + 61 || !errors.isEmpty }
        #expect(errors.isEmpty && permissions == 0 && source.events == ["app"])
        #expect(voice.hasLiveInput && !voice.microphoneEnabled && appSignal)
        await #expect(throws: VoiceIssue.self) { _ = try await voice.setMicrophoneEnabled(true,uid:"missing") }
        #expect(permissions == 1 && source.events == ["app"])
        source.play()
        try await waitFor { lines.count == 2 }
        #expect(lines.allSatisfy { $0.text == "synthetic playback" && $0.source == .application })
        source.loseSource()
        try await waitFor { !errors.isEmpty && source.events.last == "stop" }
        #expect(errors == [VoiceIssue.applicationUnavailable.localizedDescription])
        #expect(!voice.hasLiveInput && source.events == ["app","stop"])
    }

    @Test func disableAndReenableWithoutTapReplacement() async throws {
        let source = Input()
        var permissions = 0, turns = 0
        let voice = makeEngine(source) { permissions += 1; return true }
        defer { voice.stop() }
        let legacy = try JSONDecoder().decode(AudioSettings.self,from:JSONEncoder().encode(AudioSettings()))
        #expect(legacy.microphoneOff == nil)
        try await voice.start(mode:.online,settings:legacy,includeSystem:true,language:.ukrainian,
            onSegment:{ line in #expect(line.source == .application); turns += 1 },
            onActivity:{ _,_ in }, onError:{ _ in Issue.record("Source unexpectedly stopped") })
        #expect(permissions == 1 && voice.microphoneEnabled)
        voice.setDirect(true)
        _ = try await voice.setMicrophoneEnabled(false,uid:nil)
        #expect(!voice.microphoneEnabled)
        voice.setDirect(true)
        await #expect(throws: VoiceIssue.self) { _ = try await voice.setMicrophoneEnabled(true,uid:"missing") }
        #expect(!voice.microphoneEnabled && voice.hasLiveInput)
        source.play()
        try await waitFor { turns == 1 }
        let result = try await voice.setMicrophoneEnabled(true,uid:"connected")
        #expect(result == "connected" && voice.microphoneEnabled && permissions == 3)
        source.play()
        try await waitFor { turns == 2 }
        #expect(source.events == ["mixed","direct","resume","disable","enable","enable"])
    }

    @Test func disableWhilePermissionPendingPreventsLateOpen() async throws {
        let source = Input()
        var entered = false, release = false
        let voice = makeEngine(source) {
            entered = true
            while !release { try? await Task.sleep(for:.milliseconds(10)) }
            return true
        }
        defer { release = true; voice.stop() }
        var settings = AudioSettings()
        settings.microphoneOff = true
        try await voice.start(mode:.online,settings:settings,includeSystem:true,language:.ukrainian,
            onSegment:{ _ in }, onActivity:{ _,_ in }, onError:{ _ in Issue.record("Unexpected error") })
        let enabling = Task { try await voice.setMicrophoneEnabled(true,uid:"example") }
        try await waitFor { entered }
        _ = try await voice.setMicrophoneEnabled(false,uid:nil)
        release = true
        await #expect(throws:CancellationError.self) { _ = try await enabling.value }
        #expect(source.events == ["app"] && voice.hasLiveInput && !voice.microphoneEnabled)
    }

    @Test func invalidRoutesFailBeforePermissionOrOpening() async throws {
        let source = Input()
        let voice = VoiceEngine(provider:.init(loadKey:{ Issue.record("Unexpected key"); return "" },
                send:{ _ in Issue.record("Unexpected network request"); return Data() }),
                permission:{ Issue.record("Unexpected mic permission"); return false },makeInput:{source})
        defer { voice.stop() }
        var settings = AudioSettings()
        settings.microphoneOff = true
        settings.whisperPath = "missing"
        for mode in [ProcessingMode.online,.local] {
            for (system,room) in [(false,false),(false,true),(true,true)] {
                await #expect(throws:VoiceIssue.self) {
                    try await voice.start(mode:mode,settings:settings,includeSystem:system,language:.english,
                        room:room,onSegment:{ _ in },onActivity:{ _,_ in },onError:{ _ in })
                }
            }
        }
        await #expect(throws:VoiceIssue.self) {
            try await voice.start(mode:.local,settings:settings,includeSystem:true,language:.english,
                onSegment:{ _ in },onActivity:{ _,_ in },onError:{ _ in })
        }
        #expect(!voice.hasLiveInput && source.events.isEmpty)
    }

    @Test func discardOnlyMicrophoneJobsAndFinishApplicationPhraseDuringPause() async throws {
        var started = false, finished = false
        var results = [VoiceSegment]()
        let recognition = VoiceRecognition(includeSystem:true,transcribe:{ wav in
            if wav[45] < 128 {
                started = true
                try? await Task.sleep(for:.seconds(20))
                finished = true
                return "late microphone result"
            }
            return "application"
        },onSegment:{ results.append($0) },onActivity:{ _,_ in },onError:{ _ in Issue.record("Unexpected error") })
        defer { recognition.stop() }
        let t = Date()
        let phrase = [Float](repeating:0.25,count:8_000) + [Float](repeating:0,count:12_800)
        try recognition.feed(phrase,source:.microphone,at:t)
        try recognition.feed(phrase,source:.microphone,at:t)
        try recognition.feed([Float](repeating:-0.25,count:8_000),source:.application,at:t)
        try await waitFor { started }
        recognition.setMicrophoneEnabled(false)
        recognition.setDirect(true)
        try recognition.feed(phrase,source:.microphone,at:t)
        try recognition.feed([],source:.application,at:t.addingTimeInterval(1))
        recognition.setMicrophoneEnabled(true)
        try await waitFor { finished && !results.isEmpty }
        #expect(results.map(\.source) == [.application])
        #expect(results.map(\.text) == ["application"])
    }
}
