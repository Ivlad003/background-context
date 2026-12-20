import SwiftUI

extension Assistant {
    /// An attachment in the repository still requires its own explicit permission.
    func exportableProjectFile(_ path:String) -> Bool {
        guard let project, project.shareSnippets, path.hasPrefix("/") else {return false}
        let url=URL(fileURLWithPath:path)
        guard project.inside(url), ResearchCorpus.isDocument(url) ? project.sources.documents : project.sources.code else {return false}
        return !allContext.contains {
            ($0.kind == .file && $0.location == path) || ($0.kind == .folder && path.hasPrefix($0.location+"/"))
        }
    }
    /// Deliberately excludes history, image bytes, hidden references and private snapshots.
    func evidence(_ hits:[SourceHit],speech:Bool,window:Bool) -> [SourceHit] {
        guard !isLocal else {return []}
        let blocked=ContextPolicy.blocked(hits.map(\.location),project:project?.url)
        return Array(hits.filter { hit in
            guard hit.memoryID==nil,!hit.displayOnly,!blocked.contains(hit.location),!hit.detail.trimmed.isEmpty,
                  !hit.detail.contains("[приховано]"),!hit.title.contains("[приховано]"),
                  !ResearchText.sensitive(hit.detail),!ResearchText.sensitive(hit.title),
                  hit.detail==hit.detail.withoutSecrets,hit.title==hit.title.withoutSecrets else {return false}
            if hit.workTab != nil {return workDesk.canShare(hit)}
            switch hit.live {
            case .transcript:return speech && transcript.contains { hit.detail.contains(String($0.text.prefix(160))) }
            case .window:return window && shareWindowText && windowSession != nil
            case nil:break
            }
            if let id=hit.contextID {return sharedItems.contains(id) && allContext.contains{$0.id==id && $0.kind != .link}}
            if hit.location.hasPrefix("/") {return exportableProjectFile(hit.location)}
            return project?.shareSnippets == true && hit.location.hasPrefix("https://")
        }.prefix(6))
    }
    func consult(_ agent:EvidenceAgent,question:String,item:Exchange,hits:[SourceHit],speech:Bool,window:Bool,
                 run:@escaping (EvidenceAgent,String) async throws -> String = { try await $0.run($1,mode:.online) }) {
        let text=question.trimmed
        guard !isLocal,!busy,!locked,!direct,!text.isEmpty,text.count<=1200,!ResearchText.sensitive(text),text==text.withoutSecrets,!text.contains("[приховано]"),
              !hits.isEmpty,canReuse(item),evidence(hits,speech:speech,window:window)==hits else {return}
        let context=Instructions.question(text,language:prefs.language,recent:"",hits:hits,sentences:prefs.answerSentences)
          + "\nOnly use those numbered excerpts. Cite each factual claim with [n]. Report inconsistencies and missing evidence. Never call a tool or any agent."
        let token=session
        busy=true; notice=""
        pendingSources=Set(hits.compactMap(\.live))
        ask=Task { [weak self] in
            guard let self else {return}
            defer {if !Task.isCancelled {self.busy=false;self.pendingSources.removeAll()}}
            do {
                try Task.checkCancellation()
                guard self.session==token,self.evidence(hits,speech:speech,window:window)==hits else {throw AgentError.permission}
                let answer=try await run(agent,context)
                try Task.checkCancellation()
                guard self.session==token,self.canReuse(item),self.evidence(hits,speech:speech,window:window)==hits else {throw AgentError.permission}
                let clean=String(answer.trimmed.withoutSecrets.prefix(4000))
                guard !clean.isEmpty else {throw AgentError.failed}
                self.add(Exchange(text:text,mine:true))
                let status=EvidenceStatus.inspect(clean,sources:hits,strict:true)
                if status == .rejected {
                    self.add(Exchange(text:"Немає надійного посилання. Звірте наведені уривки.",hits:hits,validation:status))
                } else {
                    self.add(Exchange(text:agent.rawValue+"\n"+clean,hits:hits,validation:status,provided:Set(hits.map(\.id))))
                }
            } catch {
                guard !Task.isCancelled, self.session==token else {return}
                self.notice=error.localizedDescription
            }
        }
    }
}

struct EvidenceControls:View {
    @ObservedObject var app:Assistant
    let item:Exchange
    @PanelState private var opened=false
    @PanelState private var agent=EvidenceAgent.claude
    @PanelState private var question=""
    @PanelState private var speech=false
    @PanelState private var window=false
    @PanelState private var extras=[SourceHit]()
    @PanelState private var searching=false
    @PanelState private var info=""
    @PanelState private var lookup:Task<Void,Never>?
    var body:some View {
        Button { opened=true } label: {Label("Уточнити з агентом",systemImage:"bubble.left.and.bubble.right")}
            .font(.caption).buttonStyle(.link).disabled(app.busy || app.locked || app.direct)
            .popover(isPresented:$opened) { editor }
    }
    @ViewBuilder var editor:some View {
        let hits=app.evidence(Array(extras.prefix(2))+item.hits+Array(extras.dropFirst(2)),speech:speech,window:window)
        VStack(alignment:.leading,spacing:10) {
            Picker("Агент",selection:$agent) {
                ForEach(EvidenceAgent.allCases) { a in Text(a.rawValue).tag(a).disabled(!a.available) }
            }
            TextField("Запитання для уточнення",text:$question,axis:.vertical).lineLimit(2...4)
            Button("Додатковий пошук на Mac") { search() }.disabled(searching || question.trimmed.isEmpty)
            if !info.isEmpty {Text(info).font(.caption)}
            if item.hits.contains(where:{$0.live == .transcript}) {
                Toggle("Додати цитату розмови",isOn:$speech)
            }
            if app.shareWindowText && item.hits.contains(where:{$0.live == .window}) {
                Toggle("Додати розпізнаний текст вікна",isOn:$window)
            }
            Text("Агент отримає запитання й наведені уривки. Знімки, історія чату та інші джерела залишаться на Mac.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if hits.isEmpty {
                Text("Немає дозволених уривків. Перевірте дозволи проєкту або вкладень.").font(.callout).fixedSize(horizontal:false,vertical:true)
            } else {
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        ForEach(Array(hits.enumerated()),id:\.offset) { i,h in
                            Text("[\(i+1)] "+h.title).font(.callout.bold())
                            Text(String(h.detail.prefix(450))).textSelection(.enabled).font(.callout)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(height:157)
            }
            if !valid {Text("Скоротіть запит або приберіть приватні дані.").font(.caption)}
            HStack {
                Button("Скасувати"){opened=false}
                Spacer()
                Button("Надіслати один раз") {
                    app.consult(agent,question:question,item:item,hits:hits,speech:speech,window:window)
                    opened=false
                }.disabled(!agent.available || hits.isEmpty || question.trimmed.isEmpty || searching || question.count>1200 ||
                    !valid || app.busy || app.locked || app.isLocal)
            }
        }.padding(14).frame(width:350).onAppear{
            if !agent.available {agent=EvidenceAgent.allCases.first(where:{$0.available}) ?? .claude}
            if let query=item.searchQuestion {question=query}
            else if let i=app.messages.firstIndex(where:{$0.id==item.id}) {
                question=app.messages[..<i].last(where:{$0.mine})?.text ?? ""
            }
        }.onDisappear{ lookup?.cancel(); extras=[]; info=""; speech=false; window=false;searching=false }
    }
    private var valid:Bool {
        !ResearchText.sensitive(question) && question==question.withoutSecrets && !question.contains("[приховано]") && question.count<=1200
    }
    private func search() {
        let query=question.trimmed, p=app.project, token=app.session
        let items=app.allContext.filter{app.sharedItems.contains($0.id) && $0.kind != .link}
        searching=true;info="Шукаю…"
        lookup=Task {
            var results=await AttachmentReader().search(query,items:items)
            if let p,p.shareSnippets {
                var settings=p.sources
                settings.snapshot=false; settings.web=false; settings.github=false; settings.jira=false; settings.confluence=false
                results += await ResearchEngine().search(query,root:p.url,settings:settings,mode:.local,allowRemote:false)
            }
            guard !Task.isCancelled, app.session==token else {return}
            let existing=Set(item.hits.map(\.detail))
            extras=app.evidence(results.filter{!existing.contains($0.detail)},speech:false,window:false)
            info=extras.isEmpty ? "Нових збігів немає." : "Доступно до 6 уривків. Перевірте їх перед надсиланням."
            searching=false
        }
    }
}
