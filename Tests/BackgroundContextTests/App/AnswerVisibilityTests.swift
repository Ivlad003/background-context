import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("Unified main chat and evidence visibility")
struct AnswerVisibilityTests {
    let question="Хто такий сеньор?"
    let fact="Сеньор у нашому подкасті — доглядач маяка Оріон."
    func configure(_ app:Assistant, _ f:ReleaseTests.Demo) throws {
        app.pin(f.project)
        app.editProject{$0.sources.web=false;$0.sources.semantic=false;$0.shareSnippets=false;$0.agent = .codex}
        _=try f.write("Schedule.md","## Хто як планує\nРозклад змінюється щосереди.")
        _=try f.write("Museum.md","Такий буває план музею.")
    }
    func listen(_ app:Assistant) {
        app.selectListeningMode(.applications)
        app.configureOutput("test.browser",include:true)
        app.listening=true
    }
    func speak(_ app:Assistant,_ text:String) {
        app.receive(.init(text:text,source:.application,time:Date()))
    }
    func model(_ f:ReleaseTests.Demo,_ log:GuidanceIntegrationTests.Requests,reply:String="Сеньор — доглядач маяка Оріон [1].")->Assistant {
        Assistant(archive:f.archive,calls:.init(analyze:{_,prompt,mode,_ in
            #expect(mode == .local)
            _=await log.append("local",prompt)
            return reply
        },agent:{prompt,_,root,mode,access,run in
            #expect(root == nil && mode == .online && access == .assistant && !run)
            _=await log.append("chat",prompt)
            return reply
        }))
    }
    func wait(_ app:Assistant) async throws->AnswerPlan {try await ProjectMemoryTests().waitPlan(app)}
    @Test func stopWordsAndGeneralQuestionAfterExplicitLookup() async throws {
        let f=try ReleaseTests.Demo()
        defer{f.remove()}
        let log=GuidanceIntegrationTests.Requests(),app=model(f,log,reply:"Загальне пояснення.")
        try configure(app,f)
        #expect(ResearchText.terms("Хто такий сеньор?")==["сеньор"])
        #expect(ResearchText.terms("Що таке термодинаміка?")==["термодинаміка"])
        app.threadText="PrivateHistory"
        app.input=question
        app.send(app.input,searchOnly:true)
        await app.ask?.value
        let result=try #require(app.messages.last)
        #expect(result.resultKind == .search && result.hits.isEmpty)
        #expect(await log.calls.isEmpty)
        app.input="Чернетка"
        app.retryAnswer(result)
        let plan=try await wait(app)
        #expect(plan.question==question && plan.hits.isEmpty && plan.choice.questionOnly)
        app.closePlan(plan.choice)
        await app.ask?.value
        let calls=await log.calls
        #expect(calls.count==1 && calls[0].1.contains(question) && !calls[0].1.contains("PrivateHistory") && !calls[0].1.contains("Museum"))
        #expect(app.messages.last?.text=="Загальне пояснення." && app.input=="Чернетка")
    }

    @Test func mixedSourcesPrioritizeSpeechWithoutFileDisclosure() async throws {
        let f=try ReleaseTests.Demo()
        defer{f.remove()}
        let log=GuidanceIntegrationTests.Requests(),app=model(f,log)
        try configure(app,f)
        _=try f.write("BeaconRole.md","Сеньор використовує PRIVATE_DOCUMENT.")
        _=try f.write("SecretRole.md","Сеньор PRIVATE_OMITTED")
        _=try f.write(".gitignore","Omitted.md\n")
        _=try f.write("Omitted.md","Сеньор PRIVATE_OMITTED")
        app.editProject{
            $0.notes=[.init(kind:.decision,text:"Сеньор PRIVATE_NOTE")]
            $0.tasks=[.init(goal:"Сеньор PRIVATE_TASK")]
        }
        app.addContext(try ContextItem.imported(.figma,title:"Design",text:"Сеньор PRIVATE_FRAME"))
        app.addContext(try ContextItem.text("Сеньор PRIVATE_TEXT"))
        app.add(Exchange(text:"Учора питали про компаси PRIVATE_OLD",mine:true))
        app.threadText="PRIVATE_THREAD"
        listen(app)
        defer{app.stop()}
        speak(app,fact)
        app.input=question
        for i in 0..<14 {speak(app,"Переходимо до погоди. Дубль \(i)")}
        app.submitText()
        let plan=try await wait(app)
        #expect(plan.choice.speech && plan.choice.strict && plan.hits.first?.live == .transcript)
        #expect(plan.meeting.contains("Оріон"))
        let evidence=plan.hits.map(\.detail).joined()
        for key in ["PRIVATE_DOCUMENT","PRIVATE_TEXT","PRIVATE_FRAME","PRIVATE_NOTE","PRIVATE_TASK"] { #expect(evidence.contains(key)) }
        #expect(!evidence.contains("PRIVATE_OMITTED") && !evidence.contains("Хто як планує"))
        let payload=plan.render(plan.choice)
        #expect(payload.contains(fact) && payload.contains(question) && !payload.contains("PRIVATE_"))
        #expect(!payload.contains(f.project.path) && !payload.contains("BeaconRole.md"))
        #expect(await log.calls.isEmpty)
        speak(app,"Нова репліка PRIVATE_AFTER")
        #expect(app.answerPlan?.render(plan.choice)==payload)
        app.closePlan(plan.choice)
        await app.ask?.value
        #expect(await log.calls.first?.1==payload)
        #expect(app.messages.last?.text.contains("доглядач маяка Оріон")==true)
        #expect(app.messages.last?.resultKind == .answer && app.messages.last?.validation == .references)
        #expect(!app.threadText.contains("PRIVATE_THREAD"))
        app.stop()
        #expect(app.transcript.isEmpty && app.threadText.isEmpty)
    }

    @Test func lateSpeechUpdatesWithoutRetypingOrSendingBeforeConsent() async throws {
        let f=try ReleaseTests.Demo();defer{f.remove()}
        let log=GuidanceIntegrationTests.Requests(),app=model(f,log)
        listen(app)
        app.input=question;app.submitText()
        let first=try await wait(app)
        #expect(first.heard != nil && first.meeting.isEmpty && first.choice.strict)
        speak(app,fact)
        #expect(first.heard?.revision != app.heardRevision && first.meeting.isEmpty)
        app.refreshHeard(first)
        let next=try await wait(app)
        #expect(next.question==question && next.meeting.contains(fact) && app.messages.filter(\.mine).count==1)
        #expect(await log.calls.isEmpty)
        app.closePlan(next.choice)
        await app.ask?.value
        #expect(await log.calls.count==1)
        #expect(app.project==nil && app.listening && !app.direct)
        app.input=question;app.submitText()
        _=try await wait(app)
        app.stop()
        await app.ask?.value
        #expect(app.answerPlan==nil && !app.busy && app.transcript.isEmpty)
        #expect(await log.calls.count==1)
    }

    @Test func localOnlyMissingSpeechAndRetry() async throws {
        let f=try ReleaseTests.Demo();defer{f.remove()}
        let log=GuidanceIntegrationTests.Requests(),app=model(f,log)
        app.setMode(.local)
        listen(app)
        app.input=question;app.submitText();await app.ask?.value
        let pending=try #require(app.messages.last)
        #expect(pending.resultKind == .unavailable && pending.text.contains("реплік"))
        #expect(await log.calls.isEmpty)
        speak(app,fact)
        app.retryAnswer(pending);await app.ask?.value
        #expect(await log.calls.first?.0=="local")
        #expect(await log.calls.first?.1.contains(fact)==true)
        app.clearSession()
        app.retryAnswer(pending)
        #expect(await log.calls.count==1 && app.messages.isEmpty)
    }

    @Test func codeLookupAndExplicitRefusal() async throws {
        let f=try ReleaseTests.Demo(); defer{f.remove()}
        let log=GuidanceIntegrationTests.Requests(),app=model(f,log)
        try configure(app,f)
        _=try f.write("Clock.swift","func computeOrbit() {}")
        listen(app)
        speak(app,"Не пов'язана з кодом розмова")
        app.input="Де в коді computeOrbit?";app.submitText()
        let plan=try await wait(app)
        #expect(plan.hits.first?.title=="Clock.swift" && !plan.choice.speech)
        app.closePlan()
        await app.ask?.value
        #expect(app.messages.last?.resultKind == .search)
        #expect(await log.calls.isEmpty)
        app.stop()
    }

    @Test func combinedRemoteAndHistoryWithFreshApproval() async throws {
        let f=try ReleaseTests.Demo();defer{f.remove()}
        let log=GuidanceIntegrationTests.Requests(),app=model(f,log)
        try configure(app,f)
        app.editProject{$0.sources.github=true;$0.sources.repository="example/fixture";$0.sources.confluence=true;$0.sources.jira=true}
        app.engine=ResearchEngine(fetch:{request in
            let label:String
            switch request {
            case .github:label="PR #53"
            case .jira:label="DEMO-85"
            case .confluence:label="Confluence 7200"
            default:throw AgentError.offline
            }
            return [.init(title:label,detail:label+" local fixture",location:"https://example.test/\(label)",score:1)]
        })
        app.add(Exchange(text:"Деталі DEMO-85",mine:true))
        app.input="DEMO-85 PR #53 Confluence 7200";app.submitText()
        let plan=try await wait(app)
        #expect(plan.hits.count==3 && plan.prior.contains("Деталі"))
        #expect(!plan.render(plan.choice).contains("local fixture"))
        app.cancelReply();await app.ask?.value
        #expect(await log.calls.isEmpty)
    }

    @Test func errorIsActionableAndNeverAnExcerpt() async throws {
        let f=try ReleaseTests.Demo();defer{f.remove()}
        let app=Assistant(archive:f.archive,calls:.init(analyze:{_,_,_,_ in throw AgentError.offline},agent:{_,_,_,_,_,_ in throw AgentError.unavailable}))
        try configure(app,f)
        _=try f.write("Guide.md","BeaconDoc shows the status.")
        app.input="BeaconDoc";app.submitText()
        var plan=try await wait(app)
        plan.include(0,true);app.closePlan(plan.choice);await app.ask?.value
        let failure=try #require(app.messages.last)
        #expect(failure.resultKind == .failed && failure.text.contains("Агенти") && !failure.text.contains("shows the status"))
        app.retryAnswer(failure)
        let retry=try await wait(app)
        #expect(retry.choice.indices.isEmpty && retry.question=="BeaconDoc")
        app.cancelReply();await app.ask?.value
    }

    @Test func newSessionIsScopedAndConfirmationCannotBeReplayed() throws {
        let f=try ReleaseTests.Demo();defer{f.remove()}
        let app=model(f,.init())
        try configure(app,f)
        app.editProject {
            $0.notes=[.init(kind:.decision,text:"Keep this decision")]
            $0.tasks=[.init(goal:"Keep this task")]
        }
        let project=app.project?.id
        listen(app)
        speak(app,fact)
        app.addContext(try ContextItem.text("Temporary context"))
        app.input=question
        app.add(Exchange(text:"Temporary message",mine:true))
        let old=app.session
        app.newConversation(confirming:UUID())
        #expect(app.input==question && app.listening && !app.transcript.isEmpty)
        app.newConversation(confirming:old)
        #expect(app.project?.id==project && app.project?.notes.count==1 && app.project?.tasks.count==1)
        #expect(!app.active && app.transcript.isEmpty && app.messages.isEmpty && app.input.isEmpty && app.allContext.isEmpty)
        app.input="New draft"
        app.newConversation(confirming:old)
        #expect(app.input=="New draft")
    }

    @Test func publicTopicAndLocalChatNeedSeparateConsent() async throws {
        let f=try ReleaseTests.Demo();defer{f.remove()}
        let log=GuidanceIntegrationTests.Requests(),app=model(f,log)
        try configure(app,f)
        app.editProject{$0.sources.web=true}
        app.engine=ResearchEngine(fetch:{ request in
            guard case .web(let topic)=request else {throw AgentError.offline}
            #expect(topic.rawValue == "swift structured concurrency async await")
            return [.init(title:"Developer guide",detail:"Swift concurrency documentation",location:"https://example.test/swift",score:1)]
        })
        listen(app)
        app.add(Exchange(text:"Swift concurrency PRIVATE_PRIOR",mine:true))
        speak(app,"Swift concurrency PRIVATE_SPEECH")
        app.input="Swift concurrency";app.submitText()
        let mixed=try await wait(app)
        #expect(mixed.hits.contains{$0.title=="Developer guide"} && mixed.hits.first?.live == .transcript)
        #expect(mixed.prior.contains("PRIVATE_PRIOR") && !mixed.choice.history)
        #expect(!mixed.render(mixed.choice).contains("PRIVATE_PRIOR"))
        app.closePlan()
        await app.ask?.value
        #expect(await log.calls.isEmpty && app.messages.last?.resultKind == .search)
        app.stop()
        #expect(!app.messages.contains{$0.text.contains("PRIVATE_SPEECH")})
        app.leaveProject()
        app.add(Exchange(text:"Запитання про модель Ліра",mine:true))
        app.input="Ліра";app.submitText()
        let prior=try await wait(app)
        #expect(prior.prior.contains("Ліра") && !prior.choice.history)
        app.cancelReply()
        await app.ask?.value
        #expect(await log.calls.isEmpty)
    }

    @Test func speechAndAllowedEvidenceCanBeUsedTogether() async throws {
        let f=try ReleaseTests.Demo();defer{f.remove()}
        let log=GuidanceIntegrationTests.Requests(),app=model(f,log)
        try configure(app,f)
        _=try f.write("LocalGuide.md","Сеньор · GUIDE_ALLOWED")
        app.addContext(try ContextItem.text("Сеньор PRIVATE_ATTACHMENT"))
        listen(app)
        speak(app,fact)
        app.input=question;app.submitText()
        var plan=try await wait(app)
        let document=try #require(plan.hits.firstIndex{$0.title=="LocalGuide.md"})
        plan.include(document,true)
        #expect(plan.choice.indices.contains(document))
        app.closePlan(plan.choice)
        await app.ask?.value
        let sent=try #require(await log.calls.first?.1)
        #expect(sent.contains(fact) && sent.contains("GUIDE_ALLOWED") && !sent.contains("PRIVATE_ATTACHMENT"))
        #expect(await log.calls.count==1 && app.messages.last?.resultKind == .answer)
        #expect(app.threadText.isEmpty)
        app.stop()
    }
}
