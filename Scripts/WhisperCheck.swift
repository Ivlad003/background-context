import Foundation
import AVFAudio

/// Finite PCM from the synthetic file produced by test-voice.sh, never a device.
private final class ExampleApplication: VoiceInput {
    private var samples:[Float]
    init(wav:URL) throws {
        let file=try AVAudioFile(forReading:wav)
        guard file.processingFormat.sampleRate==16_000, file.processingFormat.channelCount==1,
              (1...240_000).contains(file.length),
              let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))
        else {throw VoiceIssue.invalidReply}
        try file.read(into:buffer)
        guard let data=buffer.floatChannelData?[0] else {throw VoiceIssue.invalidReply}
        samples = Array(UnsafeBufferPointer(start:data,count:Int(buffer.frameLength))) + [Float](repeating:0,count:16_000)
    }
    func start(settings:AudioSettings,includeSystem:Bool) throws {
        guard settings.microphoneOff==true,includeSystem,settings.outputApp=="org.example.synthetic" else {throw VoiceIssue.invalidReply}
    }
    func read() throws -> ([Float],[Float]) {
        defer {samples.removeAll()}
        return ([],samples)
    }
    func setDirect(_ enabled:Bool) {precondition(!enabled)}
    func stop() {}
}

@main struct WhisperCheck {
    @MainActor static func main() async {
        do {
            var audio = AudioSettings()
            audio.whisperModel = URL(fileURLWithPath: CommandLine.arguments[1]).path
            let engine = VoiceEngine()
            try engine.checkWhisper(settings:audio)
            let wave = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2]))
            let text = try await VoiceProvider().transcribe(wave,mode:.local,settings:audio,language:.english)
            guard ["sky","blue","train","morning"].allSatisfy(text.lowercased().contains) else {
                throw VoiceIssue("Перевірте результат для синтетичного WAV.")
            }
            print("Whisper PASS · \(text)")
            let source=try ExampleApplication(wav:URL(fileURLWithPath:CommandLine.arguments[2]))
            let appAudio=VoiceEngine(provider:VoiceProvider(loadKey:{throw VoiceIssue.invalidReply},send:{_ in throw VoiceIssue.invalidReply}),
                permission:{fatalError("Unexpected mic permission request")}, makeInput:{source})
            defer {appAudio.stop()}
            audio.microphoneOff=true
            audio.outputApp="org.example.synthetic"
            var parts=[String](), failed=false
            try await appAudio.start(mode:.local,settings:audio,includeSystem:true,language:.english,
                onSegment:{precondition($0.source == .application);parts.append($0.text)},
                onActivity:{channel,_ in precondition(channel == .application)},onError:{_ in failed=true})
            let end=ContinuousClock.now.advanced(by:.seconds(35))
            while !failed && ContinuousClock.now < end && !parts.joined().lowercased().contains("morning") {
                try await Task.sleep(for:.milliseconds(100))
            }
            appAudio.stop()
            let recognized=parts.joined(separator:" ")
            guard !failed,["sky","blue","train","morning"].allSatisfy(recognized.lowercased().contains) else {
                throw VoiceIssue("Не вдалося розпізнати тестове мовлення в потоці програми.")
            }
            print("Application PCM → VAD → local Whisper PASS · \(recognized)")
            do {
                try await engine.checkOllama(settings:audio)
                print("Ollama · локальна модель \(audio.ollamaModel) доступна.")
            } catch { print("Ollama · \(error.localizedDescription)") }
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
