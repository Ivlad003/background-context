import Foundation

enum LaunchPolicy: Equatable {
    case normal, interfaceCheck, refuse
    func blocksSecondProfile(runningPIDs:[Int32], currentPID:Int32) -> Bool {
        self == .normal && runningPIDs.contains { $0 != currentPID }
    }
    static func resolve(id:String?, executable:String, arguments:[String]) -> LaunchPolicy {
        if arguments.contains("--interface-check") { return .interfaceCheck }
        // A second launch via Launch Services can drop command-line options.
        // A test executable must never fall back to a real session.
        guard executable == "BackgroundContext",
              id == nil || id == "app.background-context.mac",
              !arguments.contains("--interactive-fixture"),
              !arguments.contains("--folders-only") else { return .refuse }
        return .normal
    }
}

private final class DisabledInput: VoiceInput {
    func start(settings:AudioSettings, includeSystem:Bool) throws { throw VoiceIssue("Тест без мікрофона") }
    func read() throws -> ([Float],[Float]) { throw VoiceIssue("Тест без мікрофона") }
    func setDirect(_ enabled:Bool) {}
    func stop() {}
}

extension InterfaceCheck {
    static func syntheticModel(directory:URL) -> Assistant {
        let provider = VoiceProvider(loadKey:{ throw VoiceIssue.missingKey },send:{ _ in throw URLError(.notConnectedToInternet) })
        let voice = VoiceEngine(provider:provider,permission:{ false },makeInput:{ DisabledInput() })
        let calls = CommandLine.arguments.contains("--answer-check") ? AnswerFixture.calls : ProviderCalls(analyze:{ _,_,_,_ in throw URLError(.notConnectedToInternet) },
                                  agent:{ _,_,_,_,_,_ in throw URLError(.notConnectedToInternet) })
        let model = Assistant(archive:Archive(directory:directory),calls:calls,voiceEngine:voice)
        model.interfaceOnly = true
        return model
    }
}
