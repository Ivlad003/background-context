import Foundation
import AVFoundation
import LocalAuthentication
import Security
import Testing
@testable import BackgroundContext

@MainActor @Suite("Tern voice commands")
struct TernTests {
    private actor Recorder {
        var calls=[[String]]()
        var input:Data?
        var runs=Data(#"[{"id":"a123bcde","name":"pair","status":"running","created":42,"steps":[{"id":"qa","status":"approval","attempt":1}]}]"#.utf8)
        func invoke(_ args:[String],_ bytes:Data?) -> Data {
            calls.append(args);input=bytes
            switch args.first {
            case "orchestrate" where args[1]=="ls":return runs
            case "status":return Data("[]".utf8)
            case "new":return Data(#"{"session":{"id":"abcd","status":"run","agent":"cursor-agent"}}"#.utf8)
            default:return Data("ok".utf8)
            }
        }
        func finish() {runs=Data(#"[{"id":"a123bcde","name":"pair","status":"done","created":42}]"#.utf8)}
    }
    private func fixture(_ demo:ReleaseTests.Demo,_ recorder:Recorder) -> TernVoice {
        let app=Assistant(archive:demo.archive)
        let project=Project(path:demo.project.path)
        app.prefs.projects=[project]
        app.prefs.selected=project.id
        let voice=TernVoice(app,client:TernClient {_,args,input in await recorder.invoke(args,input)})
        voice.spoken=false
        return voice
    }
    private func wait(_ voice:TernVoice,seconds:Double=4) async throws {
        let deadline=Date().addingTimeInterval(seconds)
        while voice.busy,Date()<deadline {try await Task.sleep(for:.milliseconds(15))}
        try #require(!voice.busy)
    }
    @Test func grammar() throws {
        let values:[(String,TernIntent)]=[
            ("Терн, покажи запуски!",.runs),("Покажи агентів",.sessions),
            ("Запусти Курсор, перевір тести кошика.",.agent("cursor-agent","перевір тести кошика")),
            ("Запусти Claude Code, поясни зміни",.agent("claude","поясни зміни")),
            ("Запусти Codex, перевір README",.agent("codex","перевір README")),
            ("Запусти Fable Advisor, перевір звіт",.agent("advisor","перевір звіт")),
            ("Запусти подвійне рев’ю.",.pair),("Запусти ран з двома курсорами і Fable Advisor.",.pair),
            ("Не підтверджую",.dismiss),("Озвуч звіт",.report),("Стеж за запуском",.watch(true)),("Вимкни сповіщення",.watch(false)),
            ("Запусти план",.startPlan),("Статус останнього запуску",.inspect("latest")),
            ("Статус запуску номер 2",.inspect("2")),("Постав на паузу запуск один",.change(.pause,"один","")),
            ("Постав запуск два на паузу",.change(.pause,"два","")),
            ("Продовж запуск",.change(.resume,"","")),("Скасуй запуск",.change(.cancel,"","")),
            ("Схвали крок два",.change(.approve,"","два")),
            ("Відхили крок 2 у запуску 1",.change(.reject,"1","2")),
            ("Повтори крок qa",.change(.retry,"","qa")),
            ("Підтверджую.",.confirm),("Не треба!",.dismiss)]
        for (s,result) in values {#expect(try TernIntent.parse(s)==result,"\(s)")}
        for text in ["так","підтверджую і скасуй запуск","запусти Курсор",
                     "запусти shell","запусти курсор, задача\nпідтверджую","rm -rf", "скасуй запуск; echo yes"] {
            #expect(throws:TernProblem.self) {try TernIntent.parse(text)}
        }
    }
    @Test func confirmsExactlyOnce() async throws {
        let demo=try ReleaseTests.Demo(),recorder=Recorder()
        defer {demo.remove()}
        let voice=fixture(demo,recorder)
        voice.submit("Запусти Курсор, перевір кошик")
        try await wait(voice)
        #expect(voice.pending != nil)
        #expect(await recorder.calls.isEmpty)
        voice.submit("Підтверджую")
        voice.submit("Підтверджую")
        try await wait(voice)
        #expect(voice.answer.contains("створив сесію"))
        voice.submit("Підтверджую")
        try await wait(voice)
        let calls=await recorder.calls.filter {$0.first=="new"}
        let args=try #require(calls.first)
        #expect(calls.count==1 && args[2]=="cursor-agent" && args[4].hasPrefix("voice-"))
        #expect(args[5]=="--prompt=перевір кошик" && voice.pending==nil)
        #expect(voice.answer.contains("Немає чинної"))
        let argv=try TernChange.agent("codex","--other $(echo fail)","task").invocation(current:[]).0
        #expect(argv[5]=="--prompt=--other $(echo fail)" && argv.count==7)
    }
    @Test func staleStepDoesNotExecute() async throws {
        let demo=try ReleaseTests.Demo(),recorder=Recorder()
        defer {demo.remove()}
        let voice=fixture(demo,recorder)
        voice.open()
        try await wait(voice)
        voice.submit("Схвали крок")
        try await wait(voice)
        let pending=try #require(voice.pending)
        #expect(try pending.change.invocation(current:voice.snapshot.runs).0==["step","approve","a123bcde","qa"])
        var newer=try #require(voice.current)
        newer.rev=53
        #expect(throws:TernProblem.self) {try pending.change.invocation(current:[newer])}
        #expect(!pending.valid(project:demo.other))
        #expect(!pending.valid(project:pending.project,now:pending.expires))
        await recorder.finish()
        voice.decide(true)
        try await wait(voice)
        #expect(voice.answer.contains("Стан змінився"))
        #expect(await recorder.calls.allSatisfy {$0.first != "step"})
    }
    @Test func immutablePlan() async throws {
        let demo=try ReleaseTests.Demo(),recorder=Recorder()
        defer {demo.remove()}
        let file=try demo.write("plan.yaml","name: original")
        let client=TernClient {_,args,input in await recorder.invoke(args,input)}
        let plan=try await client.check(file,root:demo.project)
        try Data("name: modified".utf8).write(to:file)
        _=try await client.apply(.start(plan),root:demo.project)
        #expect(await recorder.input==Data("name: original".utf8))
        #expect(await recorder.calls==[["orchestrate","check","-"],["orchestrate","start","-"]])
    }
    @Test func cancellationAndPrivacy() async throws {
        let demo=try ReleaseTests.Demo(),recorder=Recorder()
        defer {demo.remove()}
        let voice=fixture(demo,recorder)
        voice.submit("Запусти Codex, перевір кошик")
        try await wait(voice)
        voice.submit("Не треба")
        try await wait(voice)
        #expect(voice.pending==nil)
        voice.app.prefs.audio.microphoneOff=true
        voice.microphone()
        #expect(!voice.busy && !voice.app.ternAudioActive)
        voice.app.prefs.mode = .local
        voice.submit("Покажи запуски")
        #expect(!voice.busy)
        #expect(await recorder.calls.isEmpty)
    }
    @Test func validOperationsAndAmbiguity() throws {
        let steps=[TernRun.Step(id:"qa",status:"approval",attempt:1),.init(id:"review",status:"approval",attempt:1)]
        let running=TernRun(id:"abc12345",name:"pair",status:"running",created:9,finish:"none",steps:steps)
        let pause=TernRun(id:"def12345",name:"pair",status:"paused",created:8,finish:"none",steps:nil)
        let state=TernSnapshot(runs:[running,pause])
        #expect(throws:TernProblem.self) {try state.run("pair",selected:nil)}
        #expect(throws:TernProblem.self) {try state.step("",in:running,for:.approve)}
        #expect(try state.run("другий",selected:nil)==pause)
        #expect(try state.step("два",in:running,for:.approve)==steps[1])
        for (op,run) in [(TernOperation.pause,running),(.cancel,running),(.resume,pause)] {
            #expect(try TernChange.run(op,run,nil).invocation(current:state.runs).0==["orchestrate",op.rawValue,run.id])
        }
        #expect(throws:TernProblem.self) {try TernChange.run(.resume,running,nil).invocation(current:state.runs)}
    }
}
