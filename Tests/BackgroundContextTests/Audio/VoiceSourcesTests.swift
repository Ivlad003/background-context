import Foundation
import Testing
@testable import BackgroundContext

/// All devices, processes and audio in this suite are fabricated. No hardware is opened.
struct VoiceSourcesTests {
    private typealias App = VoiceDevices.Application
    private typealias Client = VoiceDevices.AudioClient
    private let app = App(pid: 301, bundle: "org.example.browser", path: "/Example.app", name: "Example")
    private let helper = Client(id: 19, pid: 304, executable: "/Example.app/Contents/Helpers/Audio",
                                ancestors: [303, 301], active: true)

    @Test func defaultAndExplicitMicrophoneHaveDistinctFailureModes() throws {
        let laptop = VoiceDevices.Microphone(id: 1, uid: "Laptop", name: "Built-in")
        let headset = VoiceDevices.Microphone(id: 2, uid: "USB", name: "USB mic")
        #expect(try VoiceDevices.selectMicrophone(uid: nil, defaultID: 1, from: [laptop, headset]) == laptop)
        #expect(try VoiceDevices.selectMicrophone(uid: "USB", defaultID: 1, from: [laptop, headset]) == headset)
        #expect(throws: VoiceIssue.self) { try VoiceDevices.selectMicrophone(uid: "USB", defaultID: 1, from: [laptop]) }
        #expect(throws: VoiceIssue.self) { try VoiceDevices.selectMicrophone(uid: nil, defaultID: 99, from: [laptop]) }
        #expect(throws: VoiceIssue.self) { try VoiceDevices.selectMicrophone(uid: "", defaultID: 1, from: [laptop]) }
    }

    @Test func selectedApplicationNeverDegradesToGlobalCapture() throws {
        #expect(try VoiceDevices.selectOutput(includeSystem: false, bundle: app.bundle, apps: [], audio: []) == .off)
        #expect(try VoiceDevices.selectOutput(includeSystem: true, bundle: nil, apps: [], audio: []) == .all)
        #expect(throws: VoiceIssue.self) {
            try VoiceDevices.selectOutput(includeSystem: true, bundle: app.bundle, apps: [], audio: [helper])
        }
        #expect(throws: VoiceIssue.self) {
            try VoiceDevices.selectOutput(includeSystem: true, bundle: app.bundle, apps: [app], audio: [])
        }
        #expect(throws: VoiceIssue.self) {
            try VoiceDevices.selectOutput(includeSystem: true, bundle: app.bundle, apps: [app, app], audio: [helper])
        }
        #expect(throws: VoiceIssue.self) {
            try VoiceDevices.selectOutput(includeSystem: true, bundle: "", apps: [app], audio: [helper])
        }
    }

    @Test func verifyProcessAncestryAndRejectDisconnectedOrReplacedOutputs() throws {
        let outsider = Client(id: 20, pid: 400, executable: "/Example.app/Contents/Helpers/Audio",
                              ancestors: [123], active: true)
        let tool = Client(id: 21, pid: 401, executable: "/Example.app.other/Contents/Audio",
                          ancestors: [301], active: true)
        let inactive = Client(id: 22, pid: 301, executable: "/Example.app/Contents/MacOS/Example",
                              ancestors: [], active: false)
        let replacedPID = Client(id: 23, pid: 301, executable: "/Foreign.app/Contents/MacOS/Other",
                                 ancestors: [], active: true)
        #expect(!replacedPID.belongs(to: app))
        let all = [helper, outsider, tool, inactive, replacedPID]
        let output = try VoiceDevices.selectOutput(includeSystem: true, bundle: app.bundle, apps: [app], audio: all)
        guard case let .specific(target) = output else {
            Issue.record("Expected specific process capture")
            return
        }
        #expect(target.clients == [19: 304])
        #expect(target.check(running: [app], audio: all))
        #expect(!target.check(running: [], audio: all))
        #expect(!target.check(running: [app], audio: [outsider, tool]))
        let reused = Client(id: 19, pid: 801, executable: helper.executable, ancestors: [app.pid], active: true)
        #expect(!target.check(running: [app], audio: [reused]))
        let added = Client(id: 22, pid: 301, executable: inactive.executable, ancestors: [], active: true)
        #expect(!target.check(running: [app], audio: [helper, added]))
    }

    @Test func appRingDiscardsSamplesAcrossDirectRequests() {
        let ring = VoiceRing(rate: 16_000)
        let signal = [Float](repeating: 0.5, count: 32)
        signal.withUnsafeBufferPointer { pointer in
            if let start = pointer.baseAddress {
                ring.append(start, count: pointer.count, stride: 1)
                ring.reset(enabled: false)
                ring.append(start, count: pointer.count, stride: 1)
                #expect(ring.drain().isEmpty)
                ring.reset(enabled: true)
                #expect(ring.drain().isEmpty)
                ring.append(start, count: pointer.count, stride: 1)
                #expect(ring.drain() == signal)
            }
        }
    }

    @Test func sourcePreferencesRoundTripAndOlderProfilesKeepDefaults() throws {
        let data = try JSONEncoder().encode(AudioSettings())
        var old = try JSONDecoder().decode(AudioSettings.self, from: data)
        #expect(old.micUID == nil)
        #expect(old.outputApp == nil)
        old.micUID = "USB"
        old.outputApp = app.bundle
        let saved = try JSONEncoder().encode(old)
        #expect(try JSONDecoder().decode(AudioSettings.self, from: saved) == old)
    }

    @MainActor private func waitFor(_ ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(2)
        while !ready() && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        try #require(ready())
    }

    @MainActor private func phrase(_ stream: VoiceRecognition, source: VoiceSource, time: Date) throws {
        let value: Float = source == .microphone ? 0.25 : -0.5
        try stream.feed(Array(repeating: value, count: 8_000), source: source, at: time)
        try stream.feed(Array(repeating: 0, count: 12_800), source: source, at: time.addingTimeInterval(0.8))
    }

    @MainActor @Test func concurrentTranscriptsPreserveSourceAndCaptureTime() async throws {
        var lines = [VoiceSegment]()
        var started = Set<VoiceSource>()
        var ended = Set<VoiceSource>()
        var micWaiting = false
        var releaseMic = false
        let stream = VoiceRecognition(includeSystem: true, transcribe: { wav in
            // Positive and negative synthetic samples identify independent payloads.
            if wav[45] < 128 {
                micWaiting = true
                while !releaseMic { try await Task.sleep(for: .milliseconds(5)) }
                return "mic"
            }
            return "application"
        }, onSegment: { lines.append($0) }, onActivity: { source, active in
            if active { started.insert(source) } else { ended.insert(source) }
        }, onError: { _ in Issue.record("Unexpected channel failure") })
        defer { stream.stop() }
        let now = Date()
        try phrase(stream, source: .microphone, time: now)
        try phrase(stream, source: .application, time: now.addingTimeInterval(0.2))
        try await waitFor { micWaiting && lines.count == 1 }
        #expect(lines[0].source == .application)
        #expect(lines[0].text == "application")
        releaseMic = true
        try await waitFor { lines.count == 2 }
        #expect(lines[1].source == .microphone)
        #expect(lines[1].text == "mic")
        #expect(lines[1].time < lines[0].time)
        #expect(started == [.microphone, .application])
        #expect(ended == started)
    }

    @MainActor @Test func directVoiceCancelsOldWorkAndExcludesParticipantAudio() async throws {
        var seen = [VoiceSegment]()
        var attempts = 0
        let stream = VoiceRecognition(includeSystem: true, transcribe: { wav in
            attempts += 1
            if attempts == 1 {
                try? await Task.sleep(for: .seconds(30))
                return "stale"
            }
            return wav[45] < 128 ? "question" : "peer"
        }, onSegment: { seen.append($0) }, onActivity: { _, _ in }, onError: { _ in Issue.record("Unexpected error") })
        defer { stream.stop() }
        try phrase(stream, source: .application, time: Date())
        try await waitFor { attempts == 1 }
        stream.setDirect(true)
        try phrase(stream, source: .application, time: Date())
        try phrase(stream, source: .microphone, time: Date())
        try await waitFor { !seen.isEmpty }
        #expect(attempts == 2)
        #expect(seen.map(\.text) == ["question"])
        #expect(seen.first?.source == .microphone)
        stream.setDirect(false)
        try phrase(stream, source: .application, time: Date())
        try await waitFor { seen.count == 2 }
        #expect(seen.map(\.text) == ["question", "peer"])
        stream.stop()
        try phrase(stream, source: .microphone, time: Date())
        #expect(attempts == 3)
    }
}
