import Foundation

@main struct WhisperCheck {
    static func main() async {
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
