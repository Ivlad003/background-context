import Foundation

/// Opt-in release maintenance. Exactly three anonymous GETs, no inference endpoints or keys.
@main struct CatalogCheck {
    static func main() async throws {
        let output = URL(fileURLWithPath:CommandLine.arguments[1])
        let catalog = try await VoiceCatalog.download(mode:.online)
        let settings = AudioSettings()
        for role in CatalogRole.allCases { _ = try catalog.require(role,settings) }
        try catalog.save(output)
        guard catalog == VoiceCatalog.load(output) else { throw VoiceIssue.invalidReply }
        print("STT \(catalog.transcription.count), analysis \(catalog.analysis.count), TTS \(catalog.speech.count)")
        print("Voices \(Set(catalog.speech.flatMap(\.voices)).count), pairs \(catalog.speech.flatMap(\.voices).count)")
        print("Formats \(Dictionary(grouping:catalog.speech,by:\.format).mapValues(\.count))")
        print("Token keys \(Dictionary(grouping:catalog.analysis,by:\.tokenLimit).mapValues(\.count))")
    }
}
