import Foundation
import Testing
@testable import BackgroundContext

struct VoiceTests {
    private final class Fixture {
        var requests: [URLRequest] = []
        var keyReads = 0
        var replies: [Data] = []
        func provider() -> VoiceProvider {
            VoiceProvider(loadKey: {
                self.keyReads += 1
                return "test-only"
            }, send: { request in
                self.requests.append(request)
                guard !self.replies.isEmpty else { throw VoiceIssue.invalidReply }
                return self.replies.removeFirst()
            })
        }
    }
    private let statusOK = Data(#"{"cloud":{"disabled":true}}"#.utf8)
    private let localModel = Data(#"{"details":{"format":"gguf"},"model_info":{"general.architecture":"qwen3"}}"#.utf8)

    @Test func localOnlyChecksStatusAndModelBeforeSendingText() async throws {
        let fixture = Fixture()
        fixture.replies = [statusOK, localModel, Data(#"{"message":{"content":"  Це тест. "}}"#.utf8)]
        let result = try await fixture.provider().analyze("sentinel", mode: .local, settings: AudioSettings())
        #expect(result == "Це тест.")
        #expect(fixture.keyReads == 0)
        #expect(fixture.requests.map { $0.url?.path } == ["/api/status", "/api/show", "/api/chat"])
        for (index, request) in fixture.requests.enumerated() {
            #expect(request.url?.host == "127.0.0.1")
            #expect(request.url?.port == 11434)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            #expect(body.contains("sentinel") == (index == 2))
            #expect(!body.contains("tools"))
        }
    }

    @Test func localOnlyRejectsRemoteAliasesAndMissingStatusWithoutSendingContext() async {
        let remote = Data(#"{"remote_host":"https://example.org","details":{"format":"gguf"},"model_info":{"x":1}}"#.utf8)
        for replies in [[], [Data("{}".utf8)], [Data(#"{"cloud":{"disabled":false}}"#.utf8)], [statusOK, remote], [statusOK, Data("{}".utf8)]] {
            let fixture = Fixture()
            fixture.replies = replies
            await #expect(throws: VoiceIssue.self) {
                _ = try await fixture.provider().analyze("sentinel", mode: .local, settings: AudioSettings())
            }
            for request in fixture.requests {
                #expect(request.url?.host == "127.0.0.1")
                #expect(request.url?.path != "/api/chat")
                #expect(!String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("sentinel"))
            }
            #expect(fixture.keyReads == 0)
        }
    }

    @Test func unsupportedModelsCannotSelectAnotherRoute() async {
        let fixture = Fixture()
        for model in ["", "qwen3:4b-cloud", "foo:CLOUD", "qwen3:4b/../route", "https://example.org"] {
            var settings = AudioSettings()
            settings.ollamaModel = model
            await #expect(throws: VoiceIssue.self) {
                _ = try await fixture.provider().analyze("x", mode: .local, settings: settings)
            }
        }
        var settings = AudioSettings()
        settings.sttModel = "https://example.org"
        settings.analysisModel = "x:online"
        settings.ttsVoice = "unknown"
        await #expect(throws: VoiceIssue.self) {
            _ = try await fixture.provider().transcribe(Data(), mode: .online, settings: settings, language: .ukrainian)
        }
        await #expect(throws: VoiceIssue.self) {
            _ = try await fixture.provider().analyze("x", mode: .online, settings: settings)
        }
        await #expect(throws: VoiceIssue.self) {
            _ = try await fixture.provider().synthesize("x", settings: settings)
        }
        #expect(fixture.requests.isEmpty)
        #expect(fixture.keyReads == 0)
    }

    @Test func invalidWhisperDoesNotRunCommandsOrFallBackToNetwork() async {
        let fixture = Fixture()
        for path in ["/bin/sh", "/usr/bin/env", "/tmp/whisper-cli", "/opt/homebrew/bin/whisper-cli"] {
            var settings = AudioSettings()
            settings.whisperPath = path
            settings.whisperModel = ""
            await #expect(throws: VoiceIssue.self) {
                _ = try await fixture.provider().transcribe(Data(), mode: .local, settings: settings, language: .english)
            }
        }
        #expect(fixture.requests.isEmpty)
        #expect(fixture.keyReads == 0)
    }

    @Test func openRouterContractsUseSeparateEndpoints() async throws {
        let fixture = Fixture()
        let wav = VoiceSegments.wav([0, 0.5, -0.5])
        fixture.replies = [Data(#"{"text":"привіт"}"#.utf8),
                           Data(#"{"choices":[{"message":{"content":"вітаю"}}]}"#.utf8), wav]
        let provider = fixture.provider()
        let settings = AudioSettings()
        let text = try await provider.transcribe(wav, mode: .online, settings: settings, language: .ukrainian)
        let reply = try await provider.analyze(text, mode: .online, settings: settings)
        let spoken = try await provider.synthesize(reply, settings: settings)
        #expect(text == "привіт")
        #expect(reply == "вітаю")
        #expect(spoken == wav)
        #expect(fixture.requests.map { $0.url?.path } == ["/api/v1/audio/transcriptions", "/api/v1/chat/completions", "/api/v1/audio/speech"])
        for request in fixture.requests {
            #expect(request.url?.host == "openrouter.ai")
            #expect(request.url?.scheme == "https")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only")
            let data = try #require(request.httpBody)
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(!String(decoding: data, as: UTF8.self).contains("test-only"))
            if request.url?.lastPathComponent == "transcriptions" {
                let input = try #require(object["input_audio"] as? [String: String])
                #expect(input["data"] == wav.base64EncodedString())
                #expect(input["format"] == "wav")
                #expect(object["language"] as? String == "uk")
            } else if request.url?.lastPathComponent == "speech" {
                #expect(object["response_format"] as? String == "wav")
                #expect(object["input"] as? String == reply)
            }
        }
    }

    @Test func cancellationBeforeProviderCallSendsNothing() async {
        let fixture = Fixture()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await fixture.provider().analyze("sentinel", mode: .online, settings: AudioSettings())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fixture.requests.isEmpty)
        #expect(fixture.keyReads == 0)
    }

    @Test func redirectCannotReplayAPost() throws {
        let source = try #require(URL(string: "http://127.0.0.1:11434/api/chat"))
        let target = try #require(URL(string: "https://example.org"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let response = try #require(HTTPURLResponse(url: source, statusCode: 307, httpVersion: nil, headerFields: nil))
        var rejected = false
        VoiceNetwork().urlSession(session, task: session.dataTask(with: source), willPerformHTTPRedirection: response,
                                  newRequest: URLRequest(url: target)) { rejected = $0 == nil }
        #expect(rejected)
    }

    @Test func segmentationOmitsSilenceAndClampsBoundedWAV() throws {
        var detector = VoiceSegments()
        let silence = [Float](repeating: 0, count: 16_000)
        #expect(detector.feed(silence).isEmpty)
        #expect(detector.feed([1.0] + silence).isEmpty)
        let signal: [Float] = (0..<8_000).map { 0.25 * sin(Float($0) / 6) }
        #expect(detector.feed(signal).isEmpty)
        let utterances = detector.feed(silence)
        let sample = try #require(utterances.first)
        #expect(utterances.count == 1)
        #expect(sample.starts(with: "RIFF".utf8))
        #expect(String(decoding: sample[8..<16], as: UTF8.self) == "WAVEfmt ")
        #expect(sample[24..<28] == Data([0x80, 0x3e, 0, 0]))
        #expect(sample.count < 64_000)
        let long = detector.feed([Float](repeating: 0.15, count: 180_000))
        #expect(long.first?.count == 320_044)
    }

    @Test func rateConversionPreservesTimeAcrossPacketBoundaries() {
        for rate in [8_000, 16_000, 44_100, 48_000] {
            var resampler = VoiceResampler(rate: Double(rate))
            let input = [Float](repeating: 0.125, count: rate)
            let output = resampler.convert(Array(input.prefix(127))) + resampler.convert(Array(input.dropFirst(127)))
            #expect(output.count == 16_000)
            #expect(output.allSatisfy { abs($0 - 0.125) < 0.00001 })
        }
    }

    @Test func boundedCaptureExtractsMonoAndDrains() {
        let ring = VoiceRing(rate: 16_000)
        let frames: [Float] = [0.2, 0.9, 0.3, 0.8, 0.4, 0.7]
        frames.withUnsafeBufferPointer { ptr in
            if let start = ptr.baseAddress { ring.append(start, count: 3, stride: 2) }
        }
        #expect(ring.drain() == [0.2, 0.3, 0.4])
        #expect(ring.drain().isEmpty)
        let burst = [Float](repeating: 0, count: 50_000)
        burst.withUnsafeBufferPointer { ptr in
            if let start = ptr.baseAddress { ring.append(start, count: ptr.count, stride: 1) }
        }
        #expect(ring.drain().count == 48_000)
    }

    @Test func unexpectedProviderContentDoesNotAppearInErrors() async {
        let fixture = Fixture()
        fixture.replies = [Data(#"{"error":{"message":"sensitive-example"}}"#.utf8)]
        do {
            _ = try await fixture.provider().analyze("private-example", mode: .online, settings: AudioSettings())
            Issue.record("Unexpected provider result")
        } catch {
            #expect(!error.localizedDescription.contains("sensitive-example"))
            #expect(!error.localizedDescription.contains("private-example"))
            #expect(!error.localizedDescription.contains("test-only"))
        }
    }

    @Test func audioPreferencesNeverSerializeCredentials() throws {
        let data = try JSONEncoder().encode(AudioSettings())
        let values = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(Set(values.keys) == ["sttModel", "analysisModel", "ttsModel", "ttsVoice", "whisperPath", "whisperModel", "ollamaModel"])
    }
}
