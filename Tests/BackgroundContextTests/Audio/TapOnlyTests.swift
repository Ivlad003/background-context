import Foundation
import Testing
@testable import BackgroundContext

/// Exercise the production stream owner using memory-only substitutes for both
/// devices. No process enumeration, tap construction, or permission requests.
@Suite("Program sound independently of microphone hardware")
struct TapOnlyTests {
    private final class TestTap: VoiceApplicationStream {
        var starts = [String?]()
        var stopCount = 0
        var alive = true
        var direct = [Bool]()
        var samples = [Float]()
        func start(bundle: String?, presenceOnly: Bool) throws {
            starts.append(bundle)
            if !alive { throw VoiceIssue.applicationUnavailable }
        }
        func read() throws -> [Float] {
            guard alive else { throw VoiceIssue.applicationUnavailable }
            defer { samples = [] }
            return samples
        }
        func setDirect(_ enabled: Bool) { direct.append(enabled) }
        func stop() { stopCount += 1 }
    }

    private final class TestMic: VoiceInput {
        var uid: String?
        var stopCount = 0
        var readCount = 0
        func start(settings: AudioSettings, includeSystem: Bool) throws {
            #expect(!includeSystem)
            #expect(settings.microphoneOff != true)
            uid = settings.micUID
            if uid == "unavailable" { throw VoiceIssue.microphoneUnavailable }
        }
        func read() throws -> ([Float], [Float]) {
            readCount += 1
            return ([0.25], [])
        }
        func setDirect(_ enabled: Bool) {}
        func stop() { stopCount += 1 }
    }

    @Test func selectedAppStaysPinnedDuringSilenceAndAfterLoss() throws {
        let tap = TestTap()
        let capture = VoiceCapture(makeMicrophone: {
            Issue.record("Should not construct a microphone input")
            return TestMic()
        }, makeTap: { tap })
        var settings = AudioSettings()
        settings.micUID = "unavailable"
        settings.microphoneOff = true
        settings.outputApp = "test.browser"
        try capture.start(settings: settings, includeSystem: true)
        tap.samples = [0.82]
        capture.setDirect(true)
        let first = try capture.read()
        #expect(first.0.isEmpty && first.1 == [0.82] && tap.direct.isEmpty)
        for _ in 0..<100 { #expect(try capture.read().1.isEmpty) }
        tap.samples = [0.53]
        #expect(try capture.read().1 == [0.53])
        tap.alive = false
        #expect(throws: VoiceIssue.self) { _ = try capture.read() }
        #expect(tap.starts == ["test.browser"])
        capture.stop()
        #expect(tap.stopCount == 1)
    }

    @Test func failedSelectionDoesNotStartMicrophoneOrRetryAllApps() throws {
        let tap = TestTap()
        tap.alive = false
        let capture = VoiceCapture(makeMicrophone: {
            Issue.record("A failed app selection cannot open the microphone")
            return TestMic()
        }, makeTap: { tap })
        var settings = AudioSettings()
        settings.outputApp = "test.missing"
        #expect(throws: VoiceIssue.self) { try capture.start(settings: settings, includeSystem: true) }
        #expect(tap.starts == ["test.missing"] && tap.stopCount == 1)
        settings.microphoneOff = true
        #expect(throws: VoiceIssue.self) { try capture.start(settings: settings, includeSystem: false) }
        #expect(tap.starts.count == 1)
    }

    @Test func hotMuteReleasesHardwareAndOnlyExplicitEnableMayReopen() async throws {
        let tap = TestTap()
        var mics = [TestMic]()
        let queue = DispatchQueue(label:"test.tap.capture")
        let session = VoiceInputSession(queue:queue, makeInput: {
            VoiceCapture(makeMicrophone: {
                let mic = TestMic()
                mics.append(mic)
                return mic
            }, makeTap: { tap })
        })
        var settings = AudioSettings()
        settings.outputApp = "test.meeting"
        try await session.start(settings: settings, includeSystem: true)
        #expect(try await session.read().0 == [0.25])
        tap.samples = [0.21, 0.42]
        _ = try await session.setMicrophoneEnabled(false, uid:nil)
        #expect(mics.count == 1 && mics.first?.stopCount == 1)
        session.setDirect(true)
        await #expect(throws: VoiceIssue.self) { _ = try await session.changeMicrophone(to:"USB") }
        #expect(mics.count == 1 && tap.direct.isEmpty)
        let first = try await session.read()
        #expect(first.0.isEmpty && first.1 == [0.21, 0.42])
        #expect(mics.first?.readCount == 1)
        tap.samples = [0.56]
        await #expect(throws: VoiceIssue.self) {
            _ = try await session.setMicrophoneEnabled(true, uid:"unavailable")
        }
        let second = try await session.read()
        #expect(second.0.isEmpty && second.1 == [0.56])
        #expect(mics.count == 2 && mics.last?.stopCount == 1)
        #expect(tap.starts == ["test.meeting"] && tap.stopCount == 0)
        _ = try await session.setMicrophoneEnabled(true, uid:"USB")
        _ = try await session.setMicrophoneEnabled(true, uid:"USB")
        #expect(mics.count == 3 && mics.last?.uid == "USB")
        #expect(try await session.read().0 == [0.25])
        session.stop()
        await #expect(throws: CancellationError.self) {
            _ = try await session.setMicrophoneEnabled(true, uid:nil)
        }
        #expect(tap.stopCount == 1 && mics.count == 3)
        #expect(mics.allSatisfy { $0.stopCount == 1 })
    }

    @Test func noSourceRejectedBeforeFactoryAndDisabledLaneDropsStaleBuffers() async throws {
        let settings: AudioSettings = {
            var s = AudioSettings()
            s.microphoneOff = true
            return s
        }()
        var constructions = 0
        let session = VoiceInputSession(queue:.init(label:"test.disabled.input")) {
            constructions += 1
            // A synthetic source that emits a mic sample regardless of mode.
            return StaleInput()
        }
        await #expect(throws: VoiceIssue.self) { try await session.start(settings:settings, includeSystem:false) }
        #expect(constructions == 0)
        try await session.start(settings:settings, includeSystem:true)
        defer { session.stop() }
        session.setDirect(true)
        let sample = try await session.read()
        #expect(sample.0.isEmpty && sample.1 == [0.51])
        #expect(constructions == 1)
    }

    private final class StaleInput: VoiceInput {
        func start(settings: AudioSettings, includeSystem: Bool) throws {}
        func read() throws -> ([Float], [Float]) { ([0.45], [0.51]) }
        func setDirect(_ enabled: Bool) { Issue.record("Direct when muted") }
        func stop() {}
    }

    @Test func pausedBrowserHelperKeepsIdentityButNewPIDRequiresSelection() throws {
        let browser = VoiceDevices.Application(pid:301,bundle:"test.browser",path:"/Test.app",name:"Test")
        let path = "/Test.app/Contents/Helpers/Audio"
        let active = VoiceDevices.AudioClient(id:71,pid:310,executable:path,ancestors:[302,301],active:true)
        let selected = try VoiceDevices.selectOutput(includeSystem:true,bundle:browser.bundle,apps:[browser],audio:[active])
        guard case let .specific(binding) = selected else { Issue.record("Expected a specific app"); return }
        let paused = VoiceDevices.AudioClient(id:71,pid:310,executable:path,ancestors:[302,301],active:false)
        let replacement = VoiceDevices.AudioClient(id:71,pid:311,executable:path,ancestors:[302,301],active:true)
        #expect(binding.check(running:[browser],audio:[paused]))
        #expect(binding.check(running:[browser],audio:[active]))
        #expect(!binding.check(running:[browser],audio:[replacement]))
        #expect(!binding.check(running:[browser],audio:[]))
    }
}
