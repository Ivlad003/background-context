import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("0.12 · Context, memory and review")
struct Context12Tests {
    @Test func fusionDeduplicatesEachChannel() {
        let scores=RankFusion.scores([(["a","a","b"],1),(["b","a"],2)])
        #expect(scores["a"] == 1.0/21 + 2.0/22)
        #expect(scores["b"] == 1.0/22 + 2.0/21)
    }
    @Test func rejectUnsupportedClaims() {
        let a=SourceHit(title:"Plan",detail:"Owner: Olena. Limit 36 hours. Release on Monday.",location:"",score:1)
        let b=SourceHit(title:"Protocol",detail:"DEMO-901 was not approved.",location:"",score:1)
        func check(_ s:String)->EvidenceStatus {EvidenceStatus.inspect(s,sources:[a,b],strict:true)}
        #expect(check("Owner: Olena [1]. Limit 36 hours [1].") == .references)
        for answer in ["Owner: Pavlo [1].","Release on Friday [1].","Limit 36 days [1].","Limit 36 hours [2].",
                       "DEMO-901 was approved [2].","Limit 36 hours [1]. Ready for deployment.","Owner: Olena. Limit 36 hours [1].",
                       "Limit 36 hours [0].","Limit 36 hours [333].","Limit 36 hours [1,2].","Limit 36 hours [1][9999999999999999999999999]."] {
            #expect(check(answer) == .rejected,Comment(rawValue:answer))
        }
    }
    @Test func validateAuditScope() throws {
        let visible=SourceHit(title:"Policy",detail:"Limit 36 hours",location:"/private/never",score:1)
        let hidden=SourceHit(title:"Other",detail:"Private Orion",location:"",score:1)
        let rows=try #require(ClaimAudit.claims("Limit 36 hours [1]."))
        let payload=try #require(ClaimAudit.request(rows,sources:[visible,hidden]))
        #expect(!payload.contains("Orion") && !payload.contains("never"))
        let ok=#"[{"id":1,"supported":true,"quotes":["36 hours"]}]"#
        #expect(ClaimAudit.validate(ok,rows:rows,sources:[visible]))
        for bad in [ok.replacingOccurrences(of:"36",with:"42"),ok.replacingOccurrences(of:"true",with:"false"),"[]","Yes","{}"] {
            #expect(!ClaimAudit.validate(bad,rows:rows,sources:[visible]))
        }
        var memory=visible;memory.memoryID=UUID()
        #expect(ClaimAudit.request(rows,sources:[memory])==nil)
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_CLAIM_CHECK"]=="1"))
    func realSecondPassSyntheticOnly() async throws {
        let sources=[SourceHit(title:"Release",detail:"Olena will check the plan on Thursday.",location:"",score:1)]
        for (text,valid) in [("Olena will check the plan on Thursday [1].",true),("Olena will approve the plan on Thursday [1].",false)] {
            let rows=try #require(ClaimAudit.claims(text))
            let audit=try #require(ClaimAudit.request(rows,sources:sources))
            let reply=try await AgentService.run(audit,agent:.codex,root:nil,mode:.online,access:.assistant,confirmed:false)
            #expect(ClaimAudit.validate(reply,rows:rows,sources:sources)==valid)
        }
    }
    @Test func consentAndEvidenceAcrossTurns() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let log=GuidanceIntegrationTests.Requests()
        let app=Assistant(archive:demo.archive,calls:ProviderCalls(analyze:{_,_,_,_ in throw AgentError.offline},
            agent:{text,_,_,_,_,_ in
                _=await log.append("agent",text)
                return text.contains("Audit each claim") ? #"[{"id":1,"supported":true,"quotes":["Price 25 USD"]}]"# : "Price 25 USD [1]."
            }))
        app.pin(demo.project)
        let p=try #require(app.project)
        app.editProject{$0.sources.web=false;$0.shareSnippets=true}
        app.prefs.personal=PersonalPreferences(style:.steps,enabledProjects:[p.id],reminders:["Never send this reminder"])
        _=try demo.write("Cost.md","OrbitCost Price 25 USD")
        app.input="OrbitCost"
        app.submitText()
        var plan=try await ProjectMemoryTests().waitPlan(app)
        #expect(plan.choice.strict && !plan.choice.audit)
        #expect(plan.render(plan.choice).contains("actionable steps"))
        plan.choice.audit=true
        app.closePlan(plan.choice)
        await app.ask?.value
        let calls=await log.calls
        #expect(calls.count==2 && !calls.contains(where:{$0.1.contains("Never send this reminder")}))
        #expect(calls.last?.1.contains("Audit each claim")==true)
        #expect(app.messages.last?.validation == .reviewed && app.threadText.contains("25 USD"))
        _=try demo.write("Cost.md","OrbitCost Price 44 USD")
        app.input="OrbitCost"
        app.submitText()
        let fresh=try await ProjectMemoryTests().waitPlan(app)
        #expect(fresh.prior.isEmpty && !fresh.render(fresh.choice).contains("25 USD"))
        _=try demo.write("Cost.md","OrbitCost Price 60 USD")
        app.closePlan(fresh.choice)
        await app.ask?.value
        #expect(await log.calls.count==2)
        #expect(app.notice.contains("змінилися"))
        app.input="NoKnownIssue47123"
        app.submitText()
        // An absent exact key short-circuits even before the consent screen.
        await app.ask?.value
        #expect(app.answerPlan==nil && app.messages.last?.validation == .missing)
        app.input="Who owns SupersonicTrail?"
        app.submitText()
        let missing=try await ProjectMemoryTests().waitPlan(app)
        #expect(missing.hits.isEmpty && missing.choice.strict)
        app.closePlan(missing.choice)
        await app.ask?.value
        #expect(await log.calls.count==2)
        #expect(app.messages.last?.validation == .missing)
    }

    @Test func sourceEditAndReconfirmation() async throws {
        let f=try ReleaseTests.Demo()
        defer {f.remove()}
        let app=InterfaceCheck.syntheticModel(directory:f.archive.directory)
        app.pin(f.project);app.setMode(.local)
        let file=try f.write("Proof.swift","let OrbitRetryLimit = 3")
        app.send("OrbitRetryLimit",searchOnly:true);await app.ask?.value
        let result=try #require(app.messages.last)
        let hit=try #require(result.hits.first)
        #expect(hit.revision != nil && MemoryFile.stillCurrent([hit],project:app.project))
        app.remember(result,as:.decision)
        let saved=try #require(try f.archive.read().current?.notes.first)
        #expect(saved.files?.first?.path=="Proof.swift")
        let p=try #require(app.project)
        #expect(!ProjectMemory.find("OrbitRetryLimit",project:p).isEmpty)
        _=try f.write("Proof.swift","let OrbitRetryLimit = 3 // comment")
        #expect(!MemoryFile.stillCurrent([hit],project:p))
        #expect(ProjectMemory.find("OrbitRetryLimit",project:p).isEmpty)
        #expect(MeetingBrief.prepare("OrbitRetryLimit",p:p).notes.isEmpty)
        app.verifyAgain(saved)
        let current=try #require(app.project)
        #expect(current.notes.first?.supersedes==saved.id)
        #expect(ProjectMemory.find("OrbitRetryLimit",project:current).count==1)
        try FileManager.default.removeItem(at:file)
        #expect(ProjectMemory.find("OrbitRetryLimit",project:current).isEmpty)
    }
    @Test func compareDecisionsResolveAndRecall() async throws {
        let f=try ReleaseTests.Demo()
        defer {f.remove()}
        let app=InterfaceCheck.syntheticModel(directory:f.archive.directory)
        app.pin(f.project);app.setMode(.local)
        let old=ProjectNote(kind:.decision,text:"DEMO-982 у вівторок",date:Date().addingTimeInterval(-80000),origin:"Launch",group:UUID(),due:"у вівторок")
        let new=ProjectNote(kind:.decision,text:"DEMO-982 у четвер · PR #15",origin:"Launch",group:UUID(),due:"у четвер")
        let other=ProjectNote(kind:.decision,text:"DEMO-9820 у п’ятницю",origin:"Other",group:UUID())
        app.editProject{$0.notes=[new,other,old];$0.sources.web=true;$0.sources.github=true;$0.sources.repository="test/repo";$0.sources.jira=true}
        _=try f.write("Plan.md","DEMO-982 requires 4 attempts.")
        _=try f.write("Code.swift","let limit = 3 // DEMO-982")
        app.agenda=[DayEvent(name:"DEMO-982",start:Date(),end:Date().addingTimeInterval(120),allDay:false)]
        app.defaultBriefing();await app.prepTask?.value
        #expect(app.briefing.changes.count==1 && app.briefing.changes.first?.reason=="Різні строки")
        #expect(app.briefing.notes.count==2 && app.briefing.matchedGroups==2)
        #expect(app.prepKeys.contains("pr #15"))
        #expect(app.linkRequests(try #require(app.project)).isEmpty)
        app.send("Що вирішили на зустрічі DEMO-982 і що у коді?")
        await app.ask?.value
        let answer=try #require(app.messages.last)
        #expect(answer.text.contains("4 attempts") && answer.text.contains("limit = 3") && answer.text.contains("у вівторок"))
        #expect(answer.validation == .extract)
        app.resolve(old,with:new)
        let p=try #require(try f.archive.read().current)
        #expect(!ProjectMemory.find("DEMO-982",project:p).contains{$0.memoryID==old.id})
        #expect(ProjectMemory.find("Історія DEMO-982",project:p).contains{$0.memoryID==old.id})
        #expect(MeetingBrief.prepare("DEMO-982",p:p).changes.isEmpty)
        app.setMode(.online);app.prepKeys=["pr #15","demo-982","password","confluence 12541"]
        let requests=app.linkRequests(try #require(app.project))
        #expect(requests == [.github("test/repo","15"),.jira(p.url,"DEMO-982")])
    }
    @Test func optedInProjectsOnly() throws {
        let f=try ReleaseTests.Demo()
        defer {f.remove()}
        let app=InterfaceCheck.syntheticModel(directory:f.archive.directory)
        app.pin(f.project)
        let first=try #require(app.project)
        app.saveNote("Project A only",as:.decision)
        app.prefs.personal=PersonalPreferences(style:.evidence,enabledProjects:[first.id],reminders:["Local reminder"])
        app.pin(f.other)
        let p=try #require(try f.archive.read().current)
        let prefs=try #require(try f.archive.read().personal)
        #expect(!prefs.prompt(first.id).isEmpty && !prefs.prompt(first.id).contains("reminder"))
        #expect(prefs.prompt(p.id).isEmpty && prefs.local(p.id).isEmpty && prefs.prompt(nil).isEmpty)
        app.prefs.personal?.enabledProjects.append(p.id)
        #expect(app.prefs.personal?.local(p.id)==["Local reminder"] && p.notes.isEmpty)
    }
    @Test func ukrainianReviewAndRawSpeech() throws {
        let raw="Завдання DEMO 982. Погодили перенести реліз на Татницю, Олена перевірить ціни до четверга."
        let text=SpeechCorrection.identifiers(raw)
        #expect(text.contains("DEMO-982") && SpeechCorrection.identifiers("USD 982")=="USD 982")
        let parts=MeetingReview.extract(TimedLine(text:text,source:.application,time:Date(),rawSpeech:raw))
        let task=try #require(parts.first(where:{$0.owner=="Олена"}))
        #expect(task.due=="до четверга" && task.source.rawSpeech==raw)
        let decision=try #require(parts.first(where:{$0.kind == .decision}))
        #expect(decision.due.isEmpty && SpeechCorrection.weekday(decision.text)?.corrected=="на п’ятницю")
        #expect(SpeechCorrection.weekday("на п’ятницю")==nil)
        let hypothetical=MeetingReview.extract(TimedLine(text:"Якщо погодили реліз, Олена перевірить ціни?",source:.application,time:Date()))
        #expect(hypothetical.count==1 && hypothetical.first?.kind == .question)
    }
    @Test func bundledModelChoiceAndMotion() {
        let small=URL(fileURLWithPath:"/Example/ggml-small-q5_1.bin"), tiny=URL(fileURLWithPath:"/Example/ggml-tiny.bin")
        let old="/Apps/Background Context.app/Contents/Resources/ggml-tiny.bin"
        #expect(LocalModels.effective(old,language:.ukrainian,bundled:small,currentTiny:tiny)==small.path)
        #expect(LocalModels.effective(tiny.path,language:.ukrainian,bundled:small,currentTiny:tiny)==tiny.path)
        #expect(LocalModels.effective("/Mine/ggml-tiny.bin",language:.ukrainian,bundled:small,currentTiny:tiny)=="/Mine/ggml-tiny.bin")
        #expect(HoverMotion.scale(true,reduce:true,amount:0.04)==1)
        #expect(HoverMotion.scale(true,reduce:false,amount:0.04)>1)
        #expect(HoverMotion.scale(false,reduce:false,amount:0.04)==1)
    }
}
