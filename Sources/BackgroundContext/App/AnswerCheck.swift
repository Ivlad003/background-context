import AppKit
import SwiftUI

/// Injected only into the hardware-disabled, temporary --interface-check profile.
enum AnswerFixture {
    static let prompt="Хто такий сеньор?"
    static let fact="Сеньор у нашому подкасті — доглядач маяка Оріон."
    static let reply="Сеньор — доглядач маяка Оріон [1]."
    static let calls=ProviderCalls(analyze:{ _,_,_,_ in throw AgentError.offline },agent:{ prompt,_,root,mode,role,confirmed in
        guard mode == .online,role == .assistant,root == nil,!confirmed,
              !prompt.contains("PRIVATE"),!prompt.contains("Roles.md") else {throw UIError("Unexpected disclosure")}
        try await Task.sleep(for:.milliseconds(400))
        if prompt.contains(Self.prompt),prompt.contains(fact) {return reply}
        if prompt.contains("BeaconIndex"),prompt.contains("блакитна зала") {return "Місце зустрічі — блакитна зала [1]."}
        throw AgentError.unavailable
    })
}

extension InterfaceCheck {
    private func tips(_ view:NSView)->Set<String> {
        var result=Set<String>()
        if let text=view.toolTip {result.insert(text)}
        for child in view.subviews {result.formUnion(tips(child))}
        return result
    }
    func checkAnswers(panel:FloatingPanel,host:NSHostingView<PanelView>,model:Assistant,base:URL,
                      capture:(String) async throws -> Void) async throws {
        guard model.interfaceOnly,model.project==nil,!model.voice.hasLiveInput else {throw UIError("Isolated check required")}
        model.checkFrames=[:]
        defer{model.checkFrames=nil;model.stop()}
        func press(_ name:String)throws{try clickButton(name,panel:panel,host:host,model:model)}
        func waitForPlan(after old:UUID?=nil) async throws->AnswerPlan {
            for _ in 0..<180 {
                if let plan=model.answerPlan,plan.id != old {
                    try await Task.sleep(for:.milliseconds(230))
                    return plan
                }
                try await Task.sleep(for:.milliseconds(25))
            }
            throw UIError("No consent sheet. Busy \(model.busy), turns \(model.messages.count)")
        }
        func hover(_ key:String) async throws {
            guard let rect=model.checkFrames?[key] else {throw UIError("Hover missing \(key)")}
            let point=host.convert(NSPoint(x:rect.midX,y:rect.midY),to:nil)
            guard let event=NSEvent.mouseEvent(with:.mouseMoved,location:point,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:0,pressure:0) else {throw UIError("Hover event")}
            let focus=panel.firstResponder,token=model.session
            panel.sendEvent(event)
            try await Task.sleep(for:.milliseconds(330))
            guard panel.firstResponder === focus,model.session==token,!model.busy else {throw UIError("Hover changed the draft focus")}
        }
        model.setMode(.online)
        try "## Хто як планує\nТакий буває план музею.".write(to:base.appending(path:"Calendar.md"),atomically:true,encoding:.utf8)
        try "Сеньор PRIVATE_DOCUMENT".write(to:base.appending(path:"Roles.md"),atomically:true,encoding:.utf8)
        for i in 0..<7 {
            try ("BeaconIndex · блакитна зала. "+String(repeating:"Додатковий текст документа. ",count:25)).write(to:base.appending(path:"Guide-\(i).md"),atomically:true,encoding:.utf8)
        }
        model.pin(base)
        model.editProject{$0.sources.web=false;$0.sources.semantic=false;$0.agent = .codex;$0.shareSnippets=false}
        model.engine=ResearchEngine(fetch:{_ in throw AgentError.offline})
        model.prefs.hints = .manual
        model.selectListeningMode(.applications)
        model.configureOutput("test.browser",include:true)
        model.listening=true
        model.applicationTalking=true
        model.applicationMeter.power=0.55
        model.input=AnswerFixture.prompt
        try await Task.sleep(for:.milliseconds(380))
        try press("ask-chat")
        try await Task.sleep(for:.milliseconds(350))
        guard panel.firstResponder is NSTextView,model.listening,model.microphoneOff else {throw UIError("Question did not focus chat")}
        for key in ["submit-answer","source-search","chat-tools","listen-or-stop"] {try await hover(key)}
        let help=tips(host)
        guard [ChatHelp.submit,ChatHelp.search,ChatHelp.tools,AudioControlHelp.stop].allSatisfy(help.contains) else {throw UIError("Tooltip mismatch \(help)")}
        print("Hover PASS: native tooltip text for arrow, search, stop, tools with unchanged focus")
        guard let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36) else {throw UIError("Return key")}
        panel.sendEvent(event)
        let pending=try await waitForPlan()
        guard pending.meeting.isEmpty,pending.choice.noSources,pending.choice.strict else {throw UIError("Unexpected pending evidence")}
        model.receive(.init(text:AnswerFixture.fact,source:.application,time:Date()))
        try await capture("answer-late")
        try press("refresh-heard")
        let approval=try await waitForPlan(after:pending.id)
        guard approval.choice.speech,approval.meeting.contains(AnswerFixture.fact),approval.hits.count==2,
              !approval.render(approval.choice).contains("PRIVATE") else {throw UIError("Wrong selection \(approval.hits.map(\.title))")}
        try await capture("answer-consent")
        try press("confirm-answer")
        try await Task.sleep(for:.milliseconds(150))
        await model.ask?.value
        try await capture("answer-podcast")
        guard let result=model.messages.last,result.text==AnswerFixture.reply,result.resultKind == .answer,model.listening,
              !model.voice.hasLiveInput,let body=model.checkFrames?["body-"+result.id.uuidString],
              (50...370).contains(body.minY) else {throw UIError("Response hidden \(String(describing:model.messages.last?.resultKind))")}
        print("Podcast PASS: text focus, hover, Return, delayed speech, refresh, confirmation, isolated prompt, answer at",body)
        try press("listen-or-stop")
        try await Task.sleep(for:.milliseconds(320))
        guard model.transcript.isEmpty,!model.active else {throw UIError("Speech retained after stop")}
        guard !tips(host).contains(AudioControlHelp.stop),tips(host).contains(where:{$0.contains("почати слухання")}) else {throw UIError("Stale tooltip after stop")}
        model.input="BeaconIndex"
        try await Task.sleep(for:.milliseconds(240))
        try press("source-search")
        await model.ask?.value
        try await capture("answer-search")
        guard let found=model.messages.last,found.resultKind == .search,found.hits.count>=3 else {throw UIError("No explicit search result")}
        try press("get-answer-"+found.id.uuidString)
        var doc=try await waitForPlan()
        doc.include(0,true)
        model.answerPlan=doc
        try await Task.sleep(for:.milliseconds(230))
        try press("confirm-answer")
        try await Task.sleep(for:.milliseconds(150))
        await model.ask?.value
        try await capture("answer-document")
        guard let docAnswer=model.messages.last,docAnswer.resultKind == .answer,docAnswer.text.contains("блакитна зала"),
              let frame=model.checkFrames?["body-"+docAnswer.id.uuidString],(60...370).contains(frame.minY) else {throw UIError("Document answer not visible")}
        model.input="НевідомийМаркер"
        try await Task.sleep(for:.milliseconds(250))
        try press("submit-answer")
        let failed=try await waitForPlan()
        guard failed.choice.questionOnly else {throw UIError("General answer not available")}
        try press("confirm-answer")
        try await Task.sleep(for:.milliseconds(150))
        await model.ask?.value
        try await capture("answer-error")
        guard let error=model.messages.last,error.resultKind == .failed else {throw UIError("Missing error action")}
        try press("get-answer-"+error.id.uuidString)
        let retry=try await waitForPlan()
        guard retry.question==failed.question else {throw UIError("Retry lost question")}
        try press("cancel-answer")
        try await Task.sleep(for:.milliseconds(240))
        guard model.input==retry.question,!model.busy else {throw UIError("Draft not restored")}
        model.configuration = .project
        try await Task.sleep(for:.milliseconds(370))
        try await hover("settings-Голос")
        guard tips(host).contains("Відкрити налаштування «Голос».") else {throw UIError("Settings tooltip")}
        model.configuration=nil
        try await Task.sleep(for:.milliseconds(300))
        let before=Set(NSApp.windows.map(\.windowNumber))
        try press("chat-tools")
        try await Task.sleep(for:.milliseconds(450))
        guard let menu=NSApp.windows.first(where:{$0.isVisible && !before.contains($0.windowNumber) && $0.frame.width>300}),
              let view=menu.contentView,tips(view).contains(ChatHelp.reset),model.checkFrames?["new-session"] != nil else {throw UIError("Missing session action")}
        guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else {throw UIError("Tools render failed")}
        view.cacheDisplay(in:view.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])?.write(to:directory.appending(path:"answer-tools.png"))
        let previous=model.session
        func pressMenu(_ key:String,window:NSWindow,view:NSView) throws {
            guard let base=model.checkFrames?["tools-base"],let rect=model.checkFrames?[key] else {throw UIError("Menu action missing")}
            let dx=(view.bounds.width-base.width)/2-base.minX,dy=(view.bounds.height-base.height)/2-base.minY
            model.checkFrames?[key]=rect.offsetBy(dx:dx,dy:dy)
            try clickButton(key,panel:window,host:view,model:model)
        }
        try pressMenu("new-session",window:menu,view:view)
        try await Task.sleep(for:.milliseconds(420))
        guard model.session==previous,model.input==retry.question else {throw UIError("Early reset")}
        try press("cancel-session")
        try await Task.sleep(for:.milliseconds(410))
        guard !menu.isVisible,model.session==previous,model.input==retry.question else {throw UIError("Cancellation lost input")}
        try press("chat-tools")
        try await Task.sleep(for:.milliseconds(390))
        guard let again=NSApp.windows.first(where:{$0.isVisible && !before.contains($0.windowNumber) && $0.frame.width>300}),
              let next=again.contentView else {throw UIError("Menu did not reopen")}
        try pressMenu("new-session",window:again,view:next)
        try await Task.sleep(for:.milliseconds(420))
        try await capture("answer-confirm")
        try press("confirm-session")
        try await Task.sleep(for:.milliseconds(480))
        guard model.session != previous,model.input.isEmpty,model.messages.isEmpty,model.project?.name==base.lastPathComponent,
              !model.voice.hasLiveInput else {throw UIError("New session mismatch: changed \(model.session != previous), empty \(model.input.isEmpty), messages \(model.messages.count), project \(model.project?.name==base.lastPathComponent), visible \(again.isVisible), blocked \(model.resetBlocked != nil)")}
        print("Settings and session PASS: settings hover, native tooltip, menu, cancellation, explicit reset while retaining project")
        print("Main chat PASS: explicit lookup, long documents, response at",frame,"arrow, general question, agent failure and retry")
    }
}
