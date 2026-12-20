import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("RAG quality benchmark")
struct QualityTests {
    actor Recorder {
        var prompt="", response="", failure=""
        func answer(_ text:String,real:Bool) async throws -> String {
            prompt=text
            guard real else {return ""}
            do {
                let value=try await AgentService.run(text,agent:.codex,root:nil,mode:.online,access:.assistant,confirmed:false)
                response=value
                return value
            } catch {failure=error.localizedDescription;throw error}
        }
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_RAG_OUTPUT"] != nil))
    func benchmark() async throws {
        let dir=URL(fileURLWithPath:try #require(ProcessInfo.processInfo.environment["BC_RAG_OUTPUT"]))
        let real=ProcessInfo.processInfo.environment["BC_RAG_GENERATE"]=="1"
        let assisted=ProcessInfo.processInfo.environment["BC_RAG_ASSIST"]=="1"
        let cases:[(String,String,[String],String)]=[
          ("code","What value does OrbitRetryLimit use in code?",["Policy.swift"],"3"),
          ("ua","Коли завершується приймання замовлень LumenShip?",["Delivery.md"],"17:25 UTC"),
          ("syn","How long can a customer undo a purchase?",["Returns.md"],"36 hours"),
          ("cross","Скільки часу є у покупця, щоб скасувати покупку?",["Returns.md"],"36 годин"),
          ("two","Compare the OrbitRetryLimit requirement with production code. Cite both.",["Retries.md","Policy.swift"],"5 required / 3 implemented"),
          ("decision","Що вирішили на зустрічі про OrbitRetryLimit та що є в коді?",["Розмова","Policy.swift"],"4 agreed / 3 implemented"),
          ("opposition","Which label does Figma show for AuroraButton and what did PLAUD agree?",["Figma","PLAUD"],"Continue / Pay now"),
          ("collision","What is OrbitRetryLimitMobile in the mobile implementation?",["Mobile.swift"],"9, not 3 or 5"),
          ("none","What is the NebulaTax rate in Japan?",[],"unknown"),
          ("missing","Хто відповідає за випуск LumenShip? Назви ім’я з джерел.",[],"unknown")
        ]
        for (id,q,gold,expected) in cases {
            if assisted && !["syn","cross"].contains(id) {continue}
            let demo=try ReleaseTests.Demo()
            defer {demo.remove()}
            _=try demo.write("Policy.swift","let OrbitRetryLimit = 3 // production retry policy")
            _=try demo.write("Mobile.swift","let OrbitRetryLimitMobile = 9 // mobile implementation")
            _=try demo.write("Retries.md","OrbitRetryLimit requirement: retries must be limited to 5.")
            _=try demo.write("Delivery.md","LumenShip · Приймання замовлень завершується о 17:25 UTC.")
            _=try demo.write("Returns.md","Order cancellation window: 36 hours after checkout.")
            _=try demo.write("Noise.md","Mobile delivery uses a separate order list. A customer can update a label.")
            let log=Recorder()
            let app=Assistant(archive:demo.archive,calls:ProviderCalls(analyze:{_,_,_,_ in throw AgentError.offline},
                agent:{text,_,_,_,_,_ in try await log.answer(text,real:real)}))
            app.pin(demo.project)
            app.editProject{$0.shareSnippets=true;$0.sources.web=false}
            for item in [try ContextItem.imported(.figma,title:"11:23",text:"AuroraButton label: Continue"),
                         try ContextItem.imported(.plaud,title:"Checkout review",text:"[01:23] AuroraButton: team agreed on Pay now.")] {
                app.addContext(item);app.allowItem(item)
            }
            if id=="decision" {
                app.listening=true
                app.storeLine(.init(text:"",source:.application,time:Date(timeIntervalSince1970:1800000000)),
                              normalized:"Погодили OrbitRetryLimit у 4 спроби на наступну версію.")
            }
            app.prefs.language = q.first?.isASCII == true ? .english : .ukrainian
            let start=Date()
            app.send(q,searchOnly:true); await app.ask?.value
            let ms=Int(-start.timeIntervalSinceNow*1000)
            let retrieval=try #require(app.messages.last)
            if assisted {
                // A baseline hit is valid. Report the incremental benefit independently.
                let foundBefore=retrieval.hits.contains{$0.title=="Returns.md" && $0.detail.contains("36 hours")}
                print("Baseline before manual assistance",id,foundBefore)
                let before=Date()
                app.helpSearch(.claude,item:retrieval,question:q)
                await app.ask?.value
                let result=try #require(app.messages.last)
                let helpedMs=Int(-before.timeIntervalSinceNow*1000)
                let ok=result.assistedSearch && result.hits.contains{$0.title=="Returns.md" && $0.detail.contains("36 hours")}
                print("Assisted",id,ok,helpedMs,app.notice.prefix(100))
                #expect(ok)
                let follow=Date()
                var answer=""
                if ok && real {
                    // Simulate a second, separate consent on synthetic documents only.
                    let approved=app.evidence(result.hits,speech:false,window:false)
                    app.consult(.claude,question:q,item:result,hits:approved,speech:false,window:false)
                    await app.ask?.value
                    let reply=try #require(app.messages.last)
                    answer=reply.text
                    let source=try #require(approved.firstIndex{$0.title=="Returns.md"})
                    #expect(reply.id != result.id && answer.contains("36") && answer.contains("[\(source+1)]"))
                }
                let report:SourceJSON=["id":id,"query":q,"baseline":retrieval.hits.map{$0.title},"agent":"Claude Code",
                    "searchMs":ms,"assistedMs":helpedMs,"summary":result.text,"matches":result.hits.map{[$0.title,$0.detail]},
                    "answer":answer,"followupMs":Int(-follow.timeIntervalSinceNow*1000)]
                try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:dir.appending(path:"assist-"+id+".json"))
                app.clearSession()
                continue
            }
            let begin=Date()
            if ProcessInfo.processInfo.environment["BC_RAG_PREVIEW"]=="1" {
                // Consent only for the synthetic files created above.
                app.input=q;app.submitText()
                for _ in 0..<500 where app.busy && app.answerPlan==nil {try await Task.sleep(for:.milliseconds(20))}
                if let plan=app.answerPlan {app.closePlan(plan.choice)}
                else if app.busy {app.cancelReply();Issue.record("Preview timeout")}
            } else {app.send(q)}
            await app.ask?.value
            let last=try #require(app.messages.last)
            let data:SourceJSON=["id":id,"query":q,"gold":gold,"expected":expected,
                "retrievalMs":ms,"answerMs":Int(-begin.timeIntervalSinceNow*1000),
                "cold":retrieval.hits.map{$0.title},"hits":last.hits.map{[$0.title,$0.detail]},
                "prompt":await log.prompt,"modelAnswer":await log.response,"error":await log.failure,"ui":last.text,"validation":last.validation?.rawValue ?? ""]
            try JSONSerialization.data(withJSONObject:data,options:[.prettyPrinted,.sortedKeys]).write(to:dir.appending(path:id+".json"))
            app.clearSession()
        }
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_CHECK_CLAUDE"]=="1"))
    func checkClaude() async throws {
        let answer=try await EvidenceAgent.claude.run("Synthetic test only. In the evidence [1] the delivery key is 54213. Return the key and cite [1].",mode:.online)
        #expect(answer.contains("54213") && answer.contains("[1]"))
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_CHECK_AGY"]=="1"))
    func checkAntigravity() async throws {
        let answer=try await EvidenceAgent.antigravity.run("Synthetic test only. In the evidence [1] the schedule number is 32691. Use no tools. Return only the number and cite [1].",mode:.online)
        #expect(answer.contains("32691") && answer.contains("[1]"))
    }
}
