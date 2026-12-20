import Foundation
import Testing
@testable import BackgroundContext

@Suite("Application integration")
struct IntegrationTests {
    @Test func routesNeverCross() {
        for agent in LocalAgent.allCases {
            for byVoice in [true,false] {
                #expect(Route.answer(voice:byVoice, mode:.local,agent:agent) == .local)
            }
            #expect(Route.answer(voice:true,mode:.online,agent:agent) == .voiceCloud)
            #expect(Route.answer(voice:false,mode:.online,agent:agent) != .voiceCloud)
        }
        #expect(Route.answer(voice:false,mode:.online,agent:.cursor) == .blocked)
        #expect(Preferences().hints == .important)
        #expect(!Preferences().includeSystem)
        #expect(!Project(path:"/tmp/Example").shareSnippets)
    }
    @Test func cardPolicyAndReconciliation() {
        var task = WorkCard(goal:" Fix   title ",expected:"Correct title",verification:"Read page",worker:.cli(.codex))
        #expect(!task.canStart(.assistant,.online,confirmed:true))
        #expect(!task.canStart(.executor,.online,confirmed:false))
        #expect(!task.canStart(.executor,.local,confirmed:true))
        #expect(task.canStart(.executor,.online,confirmed:true))
        task.worker = .brief
        #expect(task.canStart(.executor,.local,confirmed:true))
        task.state = .running
        var project = Project(path:"/tmp/Example")
        project.tasks.append(task)
        #expect(project.duplicate(of:WorkCard(goal:"fix title")))
        #expect(!project.accepts(task))
        var state = Preferences()
        state.projects = [project]
        state.recover()
        #expect(state.projects[0].tasks[0].state == .uncertain)
        task.state = .sent
        task.remoteID = "TEST-1"
        task.applyStatus("in_progress")
        #expect(task.state == .sent)
        #expect(!task.canStart(.executor,.online,confirmed:true))
        task.applyStatus("completed")
        #expect(task.state == .review)
        task.applyStatus("todo")
        #expect(task.state == .review)
    }
    @Test func noCredentialsInPrompt() {
        let sample = "token=example-secret-word sk-test_abcdefghijk"
        let prompt = Instructions.question(sample,language:.english,recent:sample,hits:[])
        #expect(!prompt.contains("example-secret-word"))
        #expect(!prompt.contains("abcdefghijk"))
        #expect(prompt.contains("ASD-STE100"))
    }
    @Test @MainActor func appWorkflow() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path:UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at:dir) }
        let example = dir.appending(path:"SyntheticDemo")
        let other = dir.appending(path:"OtherProject")
        for url in [example,other] { try fm.createDirectory(at:url,withIntermediateDirectories:true) }
        try "func routeCalculation() -> Int { 42 }".write(to:example.appending(path:"Demo.swift"),atomically:true,encoding:.utf8)
        let archive = Archive(directory:dir.appending(path:"state"))
        let model = Assistant(archive:archive)
        #expect(model.access == .assistant)
        #expect(!model.active)
        model.setMode(.local)
        model.pin(example)
        let id = try #require(model.prefs.selected)
        model.editProject { $0.appID = "app.demo" }
        model.saveNote("Offline decision",as:.decision)
        model.add(Exchange(text:"do-not-persist-this-turn",mine:true))
        model.voiceContext = "ephemeral-transcript-no-save"
        model.send("routeCalculation",searchOnly:true)
        await model.ask?.value
        #expect(model.messages.last?.hits.first?.title.contains("Demo.swift") == true)
        let task = WorkCard(goal:"routeCalculation",expected:"Show definition",verification:"Check file")
        #expect(model.storeDraft(task))
        model.run(task,confirmed:true)
        #expect(model.project?.tasks.first?.state == .draft)
        model.access = .executor
        model.run(task,confirmed:false)
        #expect(model.project?.tasks.first?.state == .draft)
        model.run(task,confirmed:true)
        await model.briefTask?.value
        #expect(model.project?.tasks.first?.state == .review)
        #expect(model.project?.tasks.first?.result.contains("Demo.swift") == true)
        #expect(!model.storeDraft(task))
        let disk = try String(contentsOf:archive.url,encoding:.utf8)
        #expect(!disk.contains("ephemeral-transcript-no-save"))
        #expect(!disk.contains("do-not-persist-this-turn"))
        #expect(try archive.read().current?.notes.count == 1)
        model.pin(other)
        model.activated("app.demo")
        #expect(model.suggested == id)
        #expect(model.prefs.selected != id)
        #expect(model.messages.isEmpty)
        #expect(model.voiceContext.isEmpty)
        #expect(model.access == .assistant)
        #expect(model.project?.tasks.isEmpty == true)
        model.select(id)
        #expect(model.project?.tasks.count == 1)
        model.setMode(.online)
        #expect(!model.active)
    }
}
