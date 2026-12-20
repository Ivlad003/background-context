import Foundation
import Testing
@testable import BackgroundContext

@Suite("Profile routing")
struct GuidanceIntegrationTests {
    @Test func backwardCompatible() throws {
        let initial = Preferences()
        let data = try JSONEncoder().encode(initial)
        #expect(!String(decoding:data, as:UTF8.self).contains("globalGuidance"))
        let initialRead = try JSONDecoder().decode(Preferences.self, from:data)
        #expect(initialRead.guidance.terms.contains { $0.name == "MCP" })
        let old = try JSONEncoder().encode(Project(path:"/tmp/example"))
        let p = try JSONDecoder().decode(Project.self, from:old)
        #expect(p.guidance.skills.isEmpty)
        let disabled = GuidanceProfile(terms:[TermEntry(enabled:false,name:"mcp")])
        let current = GuidanceProfile.combined(global:initialRead.guidance,project:disabled)
        #expect(Terminology.normalize("ем сі пі",terms:current.terms) == "ем сі пі")
        #expect(Terminology.normalize("таб хелм",terms:current.terms) == "TabHelm")
    }

    actor Requests {
        var calls: [(String,String)] = []
        func append(_ route:String,_ text:String) -> String {
            calls.append((route,text))
            return "Only synthetic data"
        }
    }

    @Test @MainActor func endToEndProfileSwitch() async throws {
        let requests = Requests()
        let calls = ProviderCalls(
            analyze:{ _,prompt,mode,_ in await requests.append(mode == .local ? "ollama" : "voice",prompt) },
            agent:{ text,_,_,mode,access,confirmed in
                #expect(mode == .online)
                #expect(confirmed == (access == .executor))
                return await requests.append(access == .assistant ? "text" : "task",text)
            })
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path:UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at:root) }
        let a = root.appending(path:"First"), b = root.appending(path:"Second")
        for dir in [a,b] { try fm.createDirectory(at:dir,withIntermediateDirectories:true) }
        try "func ExampleTrain() {}".write(to:a.appending(path:"Driver.swift"),atomically:true,encoding:.utf8)
        let archive = Archive(directory:root.appending(path:"database"))
        let model = Assistant(archive:archive, calls:calls)
        model.pin(a)
        let firstID = try #require(model.prefs.selected)
        let unused = SkillEntry(enabled:true,name:"Unselected",steps:"UNRELATED_STEP")
        var global = GuidanceProfile(skills:[unused],rules:[
            RuleEntry(enabled:true,name:"Format",text:"GLOBAL_RULE"),
            RuleEntry(enabled:true,name:"Language",text:"ALL_PROFILES")
        ])
        global.terms = [TermEntry(enabled:true,name:"OtherWord",explanation:"UNMATCHED_TERM")]
        #expect(model.saveGuidance(global,project:false))
        var selected = try Guidance.parseSkill("---\nname: Check source\ndescription: Check code\n---\nSELECTED_STEP")
        #expect(!selected.enabled)
        selected.enabled = true
        var project = GuidanceProfile(skills:[selected],
            rules:[RuleEntry(enabled:true,name:"Format",text:"ONLY_FIRST_PROFILE")],
            terms:[TermEntry(enabled:true,name:"ExampleTrain",ukrainian:"тест потяг",explanation:"PRIVATE_GLOSS")])
        #expect(model.saveGuidance(project,project:true))
        model.skillID = selected.id
        let preview = model.effectiveGuidance.context(for:"тест потяг",skill:selected.id)
        #expect(preview.contains("SELECTED_STEP"))
        #expect(await requests.calls.isEmpty)
        model.send("тест потяг",searchOnly:true)
        await model.ask?.value
        #expect(await requests.calls.isEmpty)
        #expect(model.messages.last?.hits.first?.location.hasSuffix("Driver.swift") == true)
        model.send("тест потяг")
        await model.ask?.value
        model.send("тест потяг",byVoice:true)
        await model.ask?.value
        let outgoing = await requests.calls
        #expect(outgoing.map(\.0) == ["text","voice"])
        for (_,text) in outgoing {
            for needed in ["ALL_PROFILES","ONLY_FIRST_PROFILE","SELECTED_STEP","PRIVATE_GLOSS"] {
                #expect(text.contains(needed))
            }
            for omitted in ["GLOBAL_RULE","UNRELATED_STEP","UNMATCHED_TERM","func ExampleTrain()"] {
                #expect(!text.contains(omitted))
            }
        }
        #expect(outgoing[0].1.contains("Question: тест потяг"))
        #expect(outgoing[1].1.contains("Question: ExampleTrain"))
        var task = WorkCard(goal:"ExampleTrain",expected:"Result",verification:"Verify",worker:.cli(.codex),skillID:selected.id)
        #expect(model.effectiveGuidance.taskBody(task).contains("ONLY_FIRST_PROFILE"))
        #expect(!task.canStart(.assistant,.online,confirmed:true))
        if LocalAgent.codex.isInstalled {
            model.access = .executor
            model.run(task,confirmed:true)
            await model.briefTask?.value
            #expect(await requests.calls.last?.0 == "task")
            #expect(await requests.calls.last?.1.contains("SELECTED_STEP") == true)
        }
        task.worker = .mcp(UUID(),"demo","Demo")
        let remote = model.effectiveGuidance.taskBody(task)
        #expect(remote.contains("SELECTED_STEP"))
        #expect(!remote.contains("PRIVATE_GLOSS") && !remote.contains("ONLY_FIRST_PROFILE"))
        task.worker = .harness(UUID(),"review")
        #expect(model.effectiveGuidance.taskBody(task)==remote)
        model.setMode(.local)
        model.skillID = selected.id
        model.send("тест потяг")
        await model.ask?.value
        #expect(await requests.calls.last?.0 == "ollama")
        #expect(await requests.calls.last?.1.contains("ONLY_FIRST_PROFILE") == true)
        model.pin(b)
        #expect(model.skillID == nil)
        #expect(model.messages.isEmpty)
        model.send("тест потяг")
        await model.ask?.value
        let last = try #require(await requests.calls.last?.1)
        #expect(!last.contains("SELECTED_STEP") && !last.contains("ONLY_FIRST_PROFILE") && !last.contains("PRIVATE_GLOSS"))
        #expect(last.contains("GLOBAL_RULE"))
        model.select(firstID)
        model.skillID = selected.id
        project.skills[0].enabled = false
        project.rules[0].enabled = false
        project.terms[0].enabled = false
        #expect(model.saveGuidance(project,project:true))
        #expect(model.skillID == nil)
        model.send("тест потяг")
        await model.ask?.value
        let after = try #require(await requests.calls.last?.1)
        #expect(!after.contains("SELECTED_STEP") && !after.contains("ONLY_FIRST_PROFILE") && !after.contains("GLOBAL_RULE"))
        #expect(!after.contains("PRIVATE_GLOSS"))
        let restored = Assistant(archive:archive,calls:calls)
        #expect(restored.project?.guidance == project)
        #expect(restored.prefs.guidance == global)
        #expect(restored.access == .assistant)
        #expect(!restored.active)
        project.rules.append(RuleEntry(enabled:true,name:"Bad",text:"token=example-secret-value"))
        #expect(!restored.saveGuidance(project,project:true))
    }
}
