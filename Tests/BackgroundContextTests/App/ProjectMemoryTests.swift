import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("0.11 · Project isolation, recall and answer quality")
struct ProjectMemoryTests {
    @Test func archiveRoundTrip() async throws {
        let files=try ReleaseTests.Demo()
        defer {files.remove()}
        let m=InterfaceCheck.syntheticModel(directory:files.archive.directory)
        m.pin(files.project)
        m.saveNote("HydraSprint перенесено на п’ятницю.",as:.decision,origin:"Щотижнева зустріч")
        let old=try #require(m.project?.notes.first)
        m.prepareTask("Мета: HydraSprint\nРезультат: Новий строк погоджений\nПеревірка: Отримати підтвердження",origin:"Weekly",noteID:old.id)
        let card=try #require(m.editor)
        #expect(card.expected=="Новий строк погоджений" && card.verification=="Отримати підтвердження")
        #expect(card.jiraDraft.contains("Критерії приймання") && card.jiraDraft.contains("Weekly"))
        #expect(m.storeDraft(card))
        m.clearSession()
        let app=InterfaceCheck.syntheticModel(directory:files.archive.directory)
        app.send("HydraSprint",searchOnly:true)
        await app.ask?.value
        let result=try #require(app.messages.last)
        #expect(Set(result.hits.compactMap(\.memoryID))==[card.id,old.id])
        app.openHit(try #require(result.hits.first(where:{$0.isTask==true})))
        #expect(app.editor?.noteID==old.id && app.page == .work)
        app.editor=nil
        app.replaceNote(old,with:"HydraSprint тепер у середу.")
        let project=try #require(try files.archive.read().current)
        let new=try #require(project.notes.first)
        #expect(new.supersedes==old.id)
        #expect(!ProjectMemory.find("HydraSprint",project:project).contains{$0.memoryID==old.id})
        #expect(ProjectMemory.find("Історія HydraSprint",project:project).contains{$0.memoryID==old.id})
        #expect(!app.messages.contains{$0.id==result.id})
        app.pin(files.other)
        #expect(app.messages.isEmpty && app.project?.notes.isEmpty==true)
        app.send("HydraSprint",searchOnly:true);await app.ask?.value
        #expect(app.messages.last?.hits.isEmpty==true)
        app.pin(files.project);app.deleteNote(new.id)
        #expect(!ProjectMemory.find("HydraSprint",project:try #require(app.project)).contains{$0.isTask==false})
    }
    @Test func recallDateAndExplicitUpdate() throws {
        var p=Project(path:"/tmp/sample")
        let now=Date(), yesterday=try #require(Calendar.current.date(byAdding:.day,value:-1,to:now))
        p.notes=[ProjectNote(kind:.decision,text:"PDP · Monday",date:yesterday),
                 ProjectNote(kind:.decision,text:"PDP · Tuesday",date:now),
                 ProjectNote(kind:.decision,text:"CLP · Wednesday",date:yesterday)]
        let r=ProjectMemory.find("Що ми вчора вирішили щодо PDP?",project:p,now:now)
        #expect(r.count==1 && r.first?.detail=="PDP · Monday")
        #expect(ProjectMemory.find("Що сьогодні вирішили щодо PDP?",project:p,now:now).first?.detail=="PDP · Tuesday")
        #expect(ProjectMemory.find("PDP DEMO-998",project:p).isEmpty)
    }
    @Test func compareLinkedRevisionsOnly() throws {
        let now=Date(), yesterday=try #require(Calendar.current.date(byAdding:.day,value:-1,to:now))
        var p=Project(path:"/tmp/sample")
        let old=ProjectNote(kind:.decision,text:"PDP Friday",date:yesterday,retired:true)
        let unrelated=ProjectNote(kind:.decision,text:"PDP Saturday",date:yesterday)
        let revision=ProjectNote(kind:.decision,text:"PDP Monday",date:now,supersedes:old.id)
        p.notes=[revision,unrelated,old]
        let answer=ProjectMemory.find("Що змінилося від учора щодо PDP?",project:p,now:now)
        #expect(answer.map(\.memoryID)==[old.id,revision.id])
        #expect(ProjectMemory.find("What changed since yesterday about CLP?",project:p,now:now).isEmpty)
        p.notes.removeLast()
        #expect(ProjectMemory.find("What changed since yesterday about PDP?",project:p,now:now).isEmpty)
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_READ_PROFILE"]=="1"))
    func profileCompatibilityReadOnly() throws {
        // No providers, files from the project root, resaves or console dumps.
        let archive=Archive()
        let bytes=try Data(contentsOf:archive.url)
        let prefs=try JSONDecoder().decode(Preferences.self,from:bytes)
        let roundTrip=try JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(prefs))
        #expect(prefs.projects.count==roundTrip.projects.count && prefs.selected==roundTrip.selected)
        let data=try Data(contentsOf:archive.url)
        let untouched=(bytes==data)
        #expect(untouched)
    }
    @Test func guardNoForwarding() async throws {
        let files=try ReleaseTests.Demo()
        defer {files.remove()}
        let log=GuidanceIntegrationTests.Requests()
        let app=Assistant(archive:files.archive,calls:ProviderCalls(analyze:{_,_,_,_ in throw AgentError.offline},
            agent:{ text,_,_,_,_,_ in await log.append("test",text)}))
        app.pin(files.project)
        app.editProject{$0.shareSnippets=true; $0.sources.web=false}
        app.saveNote("HydraSprint goes to LOCAL_MARKER",as:.decision)
        app.send("HydraSprint");await app.ask?.value
        let reply=try #require(app.messages.last)
        #expect(reply.text.contains("LOCAL_MARKER"))
        #expect(await log.calls.isEmpty)
        #expect(app.providerSources(reply.hits,mode:.online,share:true).isEmpty)
        #expect(app.evidence(reply.hits,speech:true,window:true).isEmpty)
        app.send("NoMatchThing");await app.ask?.value
        #expect(await log.calls.allSatisfy{!$0.1.contains("LOCAL_MARKER")})
        app.send("PDP XyzZebraNonexistent781");await app.ask?.value
        #expect(app.messages.last?.validation == .missing)
    }
    @Test func evidenceLimits() {
        let hit=SourceHit(title:"Source",detail:"The price is 25 USD. Ticket AB-111",location:"",score:1)
        let hidden=SourceHit(title:"Local reference withheld",detail:"",location:"",score:0)
        #expect(EvidenceStatus.inspect("25 USD [1]",sources:[hit],strict:true) == .references)
        #expect(EvidenceStatus.inspect("25 USD [2]",sources:[hit,hidden]) == .rejected)
        #expect(EvidenceStatus.inspect("25 USD [9]",sources:[hit]) == .rejected)
        #expect(EvidenceStatus.inspect("25 USD [0]",sources:[hit]) == .rejected)
        #expect(EvidenceStatus.inspect("53 USD [1]",sources:[hit],strict:true) == .rejected)
        #expect(EvidenceStatus.inspect("AB-11 [1]",sources:[hit]) == .rejected)
        #expect(EvidenceStatus.inspect("«unknown quote» [1]",sources:[hit],strict:true) == .rejected)
        #expect(EvidenceStatus.inspect("no references",sources:[hit],strict:true) == .rejected)
        #expect(EvidenceStatus.inspect("no references",sources:[hit]) == .uncited)
    }
    @Test func differentFactsCannotSwapCitations() {
        let a=SourceHit(title:"Policy",detail:"limit 5 AB-11",location:"",score:1)
        let b=SourceHit(title:"Service",detail:"limit 3 CD-11",location:"",score:1)
        #expect(EvidenceStatus.inspect("limit 3 [1]. limit 5 [2].",sources:[a,b],strict:true) == .rejected)
        #expect(EvidenceStatus.inspect("limit 5 [1]. limit 3 [2].",sources:[a,b],strict:true) == .references)
        #expect(EvidenceStatus.inspect("limit 5 vs 3 [1][2].",sources:[a,b],strict:true) == .references)
        #expect(EvidenceStatus.inspect("CD-11 [1]. AB-11 [2].",sources:[a,b],strict:true) == .rejected)
    }
    @Test func yesterdayIsNotLiveAndCodeIsNotANote() async throws {
        let files=try ReleaseTests.Demo();defer{files.remove()}
        let app=InterfaceCheck.syntheticModel(directory:files.archive.directory)
        app.pin(files.project)
        let yesterday=try #require(Calendar.current.date(byAdding:.day,value:-1,to:Date()))
        let group=UUID()
        let note=ProjectNote(kind:.summary,text:"[15:20] Дії · «DEMO-982 Олена перевірить ціни.»",date:yesterday,group:group)
        app.editProject{$0.notes=[note];$0.sources.web=false}
        app.listening=true
        app.storeLine(.init(text:"",source:.application,time:Date()),normalized:"Погодили DEMO-982 сьогодні вранці.")
        app.send("Що вчора вирішили про DEMO-982?");await app.ask?.value
        #expect(app.messages.last?.hits.map(\.memoryID)==[note.id])
        #expect(app.messages.last?.text.contains("сьогодні вранці")==false)
        app.send("Що вчора вирішили про DEMO-129?");await app.ask?.value
        #expect(app.messages.last?.validation == .missing)
        let question="Що залишилось незавершеним після останнього мітингу?"
        app.send(question);await app.ask?.value
        #expect(app.messages.last?.hits.first?.memoryID==note.id)
        app.editProject{$0.tasks=[WorkCard(goal:"DEMO-982",noteID:note.id,state:.done)]}
        app.send(question);await app.ask?.value
        #expect(app.messages.last?.validation == .missing)
        app.stop()
        _=try files.write("Code.swift","func renderPrice() {} // DEMO-982")
        app.input="Де в коді DEMO-982?";app.submitText()
        let plan=try await waitPlan(app)
        #expect(plan.hits.first?.title.contains("Code.swift")==true)
        app.cancelReply();await app.ask?.value
    }
    @Test func reviewedHistoryAndMeetingConsent() async throws {
        let files=try ReleaseTests.Demo();defer{files.remove()}
        let app=Assistant(archive:files.archive,calls:ProviderCalls(analyze:{_,_,_,_ in throw AgentError.offline},
            agent:{_,_,_,_,_,_ in "price 25 [1]"}))
        app.pin(files.project)
        app.editProject{$0.sources.web=false;$0.shareSnippets=true}
        _=try files.write("Quote.md","HydraSprint price 25")
        app.input="HydraSprint";app.submitText()
        let plan=try await waitPlan(app)
        app.closePlan(plan.choice);await app.ask?.value
        #expect(app.threadText.contains("price 25"))
        app.listening=true
        app.storeLine(.init(text:"",source:.application,time:Date()),normalized:"Погодили LOCAL_PHRASE на 25.")
        app.input="Що вирішили на зустрічі?";app.submitText()
        var next=try await waitPlan(app)
        let index=try #require(next.hits.firstIndex{$0.live == .transcript})
        #expect(next.render(next.choice).contains("LOCAL_PHRASE") && next.choice.history)
        next.include(index,false)
        #expect(!next.render(next.choice).contains("LOCAL_PHRASE"))
        next.includeConversation(true);next.includeConversation(false)
        #expect(!next.render(next.choice).contains("LOCAL_PHRASE"))
        next.includeConversation(true);next.choice.history=false
        app.closePlan(next.choice);await app.ask?.value
        #expect(!app.threadText.contains("HydraSprint") && app.threadText.contains("price 25"))
        app.stop()
        #expect(app.threadText.isEmpty)
    }
    func waitPlan(_ app:Assistant) async throws -> AnswerPlan {
        for _ in 0..<250 {
            if let plan=app.answerPlan {return plan}
            try await Task.sleep(for:.milliseconds(20))
        }
        throw UIError("Missing evidence review")
    }
    @Test func sendOneSnippetOnceAndCancel() async throws {
        let files=try ReleaseTests.Demo()
        defer {files.remove()}
        let log=GuidanceIntegrationTests.Requests()
        let app=Assistant(archive:files.archive,calls:ProviderCalls(analyze:{_,_,_,_ in throw AgentError.offline},
            agent:{ text,_,_,_,_,_ in _=await log.append("test",text);return "25 USD [1]"}))
        app.pin(files.project)
        _=try files.write("Quote.md","HydraSprint cost 25 USD")
        app.editProject{$0.sources.web=false}
        app.input="HydraSprint"
        app.submitText()
        let plan=try await waitPlan(app)
        #expect(await log.calls.isEmpty)
        #expect(plan.choice.indices.isEmpty && plan.selectable.contains(0))
        #expect(!plan.render(plan.choice).contains("25 USD"))
        var choice=plan.choice
        choice.indices=[0]
        app.closePlan(choice)
        await app.ask?.value
        #expect(await log.calls.count==1)
        #expect(await log.calls.first?.1==plan.render(choice))
        #expect(app.messages.last?.validation == .references && app.project?.shareSnippets==false && app.threadText.isEmpty)
        app.input="HydraSprint";app.submitText()
        let again=try await waitPlan(app)
        #expect(again.choice.indices.isEmpty)
        app.cancelReply();await app.ask?.value
        #expect(!app.busy && app.answerPlan==nil && app.messages.last?.mine==true)
        #expect(await log.calls.count==1)
        app.send("HydraSprint");await app.ask?.value
        #expect(app.messages.last?.validation == .rejected && app.threadText.isEmpty)
    }
    @Test func revokedSourceNeverLeaves() async throws {
        let files=try ReleaseTests.Demo();defer{files.remove()}
        let app=Assistant(archive:files.archive,calls:ProviderCalls(analyze:{_,_,_,_ in throw AgentError.offline},
            agent:{_,_,_,_,_,_ in Issue.record("A revoked file was sent"); return ""}))
        app.pin(files.project)
        _=try files.write("Quote.md","ZephyrLimit 37")
        app.input="ZephyrLimit";app.submitText()
        var choice=try await waitPlan(app).choice
        choice.indices=[0]
        _=try files.write(".gitignore","Quote.md\n")
        app.closePlan(choice); await app.ask?.value
        #expect(!app.busy && app.notice.contains("Доступ"))
    }
    @Test func dayAndPreparation() async throws {
        let files=try ReleaseTests.Demo();defer{files.remove()}
        let app=InterfaceCheck.syntheticModel(directory:files.archive.directory)
        app.pin(files.project);app.saveNote("MercuryLaunch scheduled",as:.decision)
        _=try files.write("Guide.md","MercuryLaunch specification")
        app.editProject{$0.tasks=[WorkCard(goal:"Report",state:.done),WorkCard(goal:"Waiting",state:.uncertain)]}
        let day=ProjectDay(try #require(app.project))
        #expect(day.done.count==1 && day.open.count==1 && day.blockers.count==1)
        #expect(day.text(english:true,evening:true).contains("Report"))
        app.prepareBriefing("MercuryLaunch")
        await app.prepTask?.value
        #expect(app.prepHits.contains{$0.memoryID != nil} && app.prepHits.contains{$0.title=="Guide.md"})
        let prs=try ResearchConnector.decodeReviews(Data(#"[{"number":52,"title":"Update form"}]"#.utf8),repository:"org/app")
        #expect(prs.first?.location=="https://github.com/org/app/pull/52")
        await #expect(throws:(any Error).self){try await ResearchConnector.reviews(repository:"org/app",mode:.local,allowed:true)}
        app.agenda=[DayEvent(name:"private event",start:Date(),end:Date(),allDay:false)]
        app.reviews=prs;app.pin(files.other)
        #expect(app.prepHits.isEmpty && app.agenda.isEmpty && app.reviews.isEmpty && app.prepTopic.isEmpty)
    }
}
