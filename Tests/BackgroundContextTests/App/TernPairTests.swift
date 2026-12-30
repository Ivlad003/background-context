import Foundation
import Testing
import AVFoundation
import Security
import LocalAuthentication
@testable import BackgroundContext

@MainActor @Suite("Tern double review")
struct TernPairTests {
    @Test func pairGrammar() throws {
        for command in ["Терн, запусти подвійне рев’ю!","Запусти подвійне рев'ю","Запусти Run з двома Cursor і Fable Advisor",
                        "Запусти ран з двома курсорами й Фейбл Адвайзером.", "Запусти run з двома курсорами і fable-advisor.",
                        "Запусти run з двома курсорами і fable advisor-ом.", "Запусти Run із двома Cursor-ами та Fable Advisorом"] {
            #expect(try TernIntent.parse(command) == .pair)
        }
        for command in ["не запускай подвійне рев’ю","Запусти подвійне рев’ю і підтверджую","Озвуч звіт і запусти","не підтверджую"] {
            let intent=try? TernIntent.parse(command)
            #expect(intent != .pair && intent != .confirm)
        }
    }
    @Test func taskGrammar() throws {
        for text in ["Запусти подвійне рев’ю, перевір збереження URL", "Терн, запусти Run з двома Cursor і Fable Advisor. Перевір розміри в кошику.",
                     "Запусти ран: перевір знижки на товари"] {
            guard case .taskReview(let task)=try TernIntent.parse(text) else { Issue.record("Missing task");return }
            #expect(task.lowercased().hasPrefix("перевір"))
        }
        for text in ["Не запускай подвійне рев’ю, перевір кошик","Запусти подвійне рев’ю, перевір кошик і підтверджую",
                     "Запусти подвійне рев’ю, test\nsteps:","Запусти подвійне рев’ю, "+String(repeating:"x",count:801)] {
            #expect(throws:TernProblem.self) {try TernIntent.parse(text)}
        }
        #expect(try TernIntent.parse("Запусти план") == .startPlan)
    }
    @Test func taskDigestAndPlan() throws {
        let slug="voice0123456789ab", task="перевір кошик: $HOME && echo"
        let sha=String(repeating:"a",count:40)
        let hash=TernReviewProfile.sha(Data(task.utf8))
        var lines=["name: "+slug,"base: "+sha,"parallel: 2","agent: bc-auto-cursor","finish: none","stop_on_failure: true","steps:"]
        for suffix in ["01","02","advisor"] {
            let key=slug+"-"+suffix
            lines+=["  - id: "+key,"    attempts: 1"]
            if suffix=="advisor" {lines+=["    agent: bc-auto-fable","    needs: [\(slug)-01, \(slug)-02]"]}
            lines.append("    prompt: Review \(key) \(hash)")
        }
        func make(_ list:[String],_ text:String) -> TernPlan {
            TernPlan(name:"review",content:Data((list.joined(separator:"\n")+"\n").utf8),summary:"test",task:text)
        }
        #expect(try TernReview.parse(slug,plan:make(lines,task)).taskHash==hash)
        #expect(throws:TernProblem.self) {try TernReview.parse(slug,plan:make(lines,task+"!"))}
        #expect(throws:TernProblem.self) {try TernReview.parse(slug,plan:make(lines+["    check: true"],task))}
    }
    @Test func unrelatedRunsAndTamperedProof() throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let profile=TernReviewProfile(project:demo.project.path,kit:demo.root.path,scripts:[:],transcription:"",speech:"",voice:"")
        let r=TernReview(slug:"voice0123456789ab",revision:String(repeating:"1",count:40))
        let ticket=TernReview.Ticket(review:r,id:"ae0bf012",project:demo.project.path)
        let steps=r.keys.map {TernRun.Step(id:$0,status:"done",attempt:1)}
        let run=TernRun(id:ticket.id,name:r.slug,status:"done",created:22,finish:"none",steps:steps)
        let other=TernRun(id:"de101010",name:r.slug,status:"done",created:23,finish:"none",steps:steps)
        #expect(!ticket.matches(other))
        #expect(ticket.matches(run))
        let folder=r.folder(profile)
        try FileManager.default.createDirectory(at:folder.appending(path:"results"),withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:folder.appending(path:"audit"),withIntermediateDirectories:true)
        let log=folder.appending(path:"audit/claude-example.jsonl")
        let bytes=Data("stub".utf8)
        try bytes.write(to:log)
        let record:[String:Any]=["run":run.id,"slug":r.slug,"model":"claude-fable-5-2","session":"demo","revision":r.revision,
            "log_sha256":TernReviewProfile.sha(bytes),"decisions":[
                r.keys[0]:["verdict":"REJECTED","reason":"never speak this","next":"example"],
                r.keys[1]:["verdict":"TEST_GAP","reason":"local only","next":"example"]]]
        try JSONSerialization.data(withJSONObject:record).write(to:folder.appending(path:"results/verified.json"))
        let report=TernReview.report(ticket,run:run,profile:profile)
        #expect(report.spoken.contains("хибну") && report.spoken.contains("бракує тесту"))
        #expect(!report.spoken.contains("never speak") && report.details.contains("never speak"))
        try Data("changed".utf8).write(to:log)
        #expect(TernReview.report(ticket,run:run,profile:profile).location==nil)
        #expect(TernReview.report(ticket,run:other,profile:profile).location==nil)
    }
}
