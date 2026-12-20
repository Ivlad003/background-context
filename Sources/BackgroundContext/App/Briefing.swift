import SwiftUI

struct MeetingBrief {
    struct Pair:Identifiable {
        let old:ProjectNote
        let new:ProjectNote
        let reason:String
        var id:UUID {old.id}
    }
    var notes=[ProjectNote]()
    var tasks=[WorkCard]()
    var changes=[Pair]()
    var keys=[String]()
    var skipped=0
    var matchedGroups=0
    static func keys(_ note:ProjectNote)->Set<String>{
        Set((note.keys ?? []) + ResearchText.exactKeys((note.origin ?? "")+" "+note.text))
    }
    static func related(_ a:ProjectNote,_ b:ProjectNote)->Bool {
        guard let group=a.group,let other=b.group,group != other else {return false}
        if !keys(a).isDisjoint(with:keys(b)) {return true}
        guard let title=a.origin, title==b.origin,!title.hasPrefix("Зустріч · ") else {return false}
        let words=Set(ResearchText.terms(a.text).filter{$0.count>4})
        return words.intersection(ResearchText.terms(b.text)).count>=2
    }
    static func reason(_ a:ProjectNote,_ b:ProjectNote)->String? {
        if let x=a.due?.trimmed,let y=b.due?.trimmed,!x.isEmpty,!y.isEmpty,x.lowercased() != y.lowercased() {return "Різні строки"}
        if let x=a.owner?.trimmed,let y=b.owner?.trimmed,!x.isEmpty,!y.isEmpty,x.lowercased() != y.lowercased() {return "Різні відповідальні"}
        guard a.kind == .decision && b.kind == .decision else {return nil}
        func body(_ n:ProjectNote)->String {String(n.text.split(separator:"]",maxSplits:1).last ?? "").trimmed.lowercased()}
        guard body(a) != body(b) else {return nil}
        func negated(_ t:String)->Bool {t.range(of:#"\b(не|заборонено|скасовуємо|not|cancelled|rejected|no)\b"#,options:.regularExpression) != nil}
        return negated(body(a)) != negated(body(b)) ? "Можлива суперечність" : "Інше формулювання рішення"
    }
    static func prepare(_ topic:String,p:Project) -> MeetingBrief {
        var result=MeetingBrief()
        let stale=MemoryFile.staleIDs(p)
        let available=p.notes.filter{$0.retired != true && $0.resolvedBy==nil && !stale.contains($0.id)}.sorted{$0.date>$1.date}
        let matches=ProjectMemory.find(topic,project:p,limit:80)
        let ids=Set(matches.compactMap(\.memoryID))
        let topics=Set(ResearchText.terms(topic))
        let keys=Set(ResearchText.exactKeys(topic))
        var relevant=available.filter{ n in
            if !keys.isEmpty {return !keys.isDisjoint(with:Self.keys(n))}
            let title=n.origin ?? ""
            return ids.contains(n.id) || (!title.isEmpty && title.localizedCaseInsensitiveContains(topic)) ||
                (!topics.isEmpty && !topics.isDisjoint(with:ResearchText.terms(title)))
        }
        let groups=Set(relevant.compactMap(\.group))
        let linked=Set(relevant.flatMap{Self.keys($0)}).union(keys)
        // A bounded one-hop join. Do not mix every issue mentioned by every adjacent note.
        let references=Set(relevant.map(\.id))
        for n in available where !references.contains(n.id) {
            if !linked.isDisjoint(with:Self.keys(n)) ||
                (keys.isEmpty && n.group.map(groups.contains)==true) { relevant.append(n) }
        }
        result.notes=Array(relevant.sorted{$0.date>$1.date}.prefix(60))
        result.matchedGroups=Set(result.notes.compactMap(\.group)).count
        let covered=Set(result.notes.map(\.id))
        let blocked=ContextPolicy.blocked(p.tasks.flatMap{$0.sourcePaths ?? []},project:p.url)
        result.tasks=p.tasks.filter{ task in
            guard task.state != .done && task.state != .failed,blocked.isDisjoint(with:task.sourcePaths ?? []) else{return false}
            if let id=task.noteID,stale.contains(id) || p.notes.contains(where:{$0.id==id && ($0.retired==true || $0.resolvedBy != nil)}) {return false}
            return ids.contains(task.id) || task.noteID.map(covered.contains)==true ||
                !linked.isDisjoint(with:ResearchText.exactKeys(task.goal+" "+task.context+" "+(task.remoteID ?? "")))
        }
        result.skipped=stale.count
        var all=Array(keys.sorted().prefix(10))
        for k in result.notes.flatMap({Self.keys($0).sorted()}) + result.tasks.flatMap({ResearchText.exactKeys($0.goal+" "+$0.context+" "+($0.remoteID ?? ""))}) where !all.contains(k) && all.count<10 {all.append(k)}
        result.keys=all
        for (i,old) in result.notes.enumerated() where old.group != nil {
            if let newer=result.notes.prefix(i).first(where:{$0.date>old.date && related(old,$0) && reason(old,$0) != nil}),
               let why=reason(old,newer){result.changes.append(Pair(old:old,new:newer,reason:why))}
        }
        return result
    }
    var agenda:[String] {
        var lines=[String]()
        if !changes.isEmpty {lines.append("Уточнити відмінності між зустрічами · \(changes.count)")}
        func summary(_ note:ProjectNote)->String {
            let first=String(note.text.split(separator:"\n").first ?? "")
            let parts=first.components(separatedBy:" · ")
            guard first.hasPrefix("["),parts.count>=3 else {return first}
            return parts.dropFirst(2).joined(separator:" · ").trimmingCharacters(in:CharacterSet(charactersIn:"«»"))
        }
        lines += notes.filter{$0.meetingKind==MeetingReview.Kind.question.rawValue}.prefix(4).map{"Уточнити · "+summary($0)}
        lines += tasks.prefix(4).map{task in
            let extra=[task.owner,task.deadline].compactMap{$0}.filter{!$0.isEmpty && !task.goal.localizedCaseInsensitiveContains($0)}
            return (["Перевірити",task.goal]+extra).joined(separator:" · ")
        }
        lines += notes.filter{ note in note.meetingKind==MeetingReview.Kind.action.rawValue && !tasks.contains(where:{$0.noteID==note.id}) }.prefix(3).map{"Дія · "+summary($0)}
        return lines
    }
    static func mixed(_ q:String)->Bool {
        let s=q.lowercased()
        return s.range(of:#"(виріш|погод|домов|зустріч|рішенн|meeting|agreed|decided|decision)"#,options:.regularExpression) != nil &&
            s.range(of:#"(реаліз|код|вимог|відповідає|implementation|implemented|code|requirement)"#,options:.regularExpression) != nil
    }
    static func comparison(_ hits:[SourceHit],language:AnswerLanguage) -> String {
        let uk=language == .ukrainian
        var lines=[uk ? "Зіставлення джерел на Mac" : "Evidence on this Mac"]
        let sections=uk ? ["Домовленості","Код","Документація","Задачі та PR"] : ["Decisions","Code","Documents","Tasks and PRs"]
        func category(_ h:SourceHit)->Int {
            if h.isTask==true || h.location.hasPrefix("https://"){return 3}
            if h.memoryID != nil || h.live == .transcript || h.imported == .plaud {return 0}
            if h.location.hasPrefix("/"),h.contextID==nil,!ResearchCorpus.isDocument(URL(fileURLWithPath:h.location)){return 1}
            return 2
        }
        for i in sections.indices {
            let matches=hits.enumerated().filter{category($0.element)==i}
            let body=matches.map{"[\($0.offset+1)] \($0.element.detail)"}.joined(separator:"\n")
            lines.append(sections[i]+"\n"+(body.isEmpty ? (uk ? "Немає підтвердження" : "No evidence") : body))
        }
        lines.append(uk ? "Відповідність потребує звірки. Номери ведуть до першоджерел." : "Check the linked evidence before concluding that the implementation matches.")
        return lines.joined(separator:"\n\n")
    }
}

extension Assistant {
    func defaultBriefing() {
        guard !preparing,prepTopic.trimmed.isEmpty,let p=project else {return}
        let next=agenda.first(where:{!$0.allDay && $0.end>Date()})?.name
        let latest=p.notes.first(where:{$0.group != nil && $0.retired != true && $0.resolvedBy==nil})
        if let title=next ?? latest?.origin ?? p.tasks.first(where:{$0.state != .done && $0.state != .failed})?.goal {
            prepareBriefing(title)
        }
    }
    func refreshLinks(fetch:@escaping ResearchEngine.Fetch = {try await ResearchConnector.fetch($0)}) {
        guard let p=project,!preparing,!isLocal,!interfaceOnly else {return}
        let requests=linkRequests(p)
        guard !requests.isEmpty else {return}
        dayRequest("Перевіряю вибрані ключі…"){[weak self] p,id in
            var rows=[SourceHit](),errors=0
            for r in requests {
                guard !Task.isCancelled,self?.prepID==id,self?.isLocal==false,self?.project?.sources==p.sources else {return}
                do {let values=try await fetch(r)
                    rows += values.filter{$0.location.hasPrefix("https://") && !$0.displayOnly}
                } catch {errors+=1}
            }
            guard let self,!Task.isCancelled,self.prepID==id,self.project?.id==p.id,self.project?.sources==p.sources else {return}
            self.prepHits=Array(self.prepHits.filter{!$0.location.hasPrefix("https://")}+rows.prefix(8))
            self.dayStatus="Зовнішніх джерел · \(rows.count). Помилок · \(errors). "+Date.now.formatted(date:.omitted,time:.shortened)
        }
    }
    func linkRequests(_ p:Project)->[ResearchRequest] {
        guard !isLocal else {return []}
        var settings=p.sources
        settings.web=false;settings.confluence=false
        return Array(prepKeys.prefix(6).flatMap{ ResearchRequest.plan($0.uppercased(),root:p.url,settings:settings,mode:.online,terms:effectiveGuidance.terms) }.prefix(6))
    }
}


extension MeetingBrief {
    static func collect(_ topic:String,p:Project,comparison:Bool=false) async -> (MeetingBrief,[SourceHit]) {
        var brief=prepare(topic,p:p)
        var stored=ProjectMemory.find(topic,project:p)
        if comparison && stored.isEmpty && ProjectMemory.historicalQuestion(topic) && ResearchText.exactKeys(topic).isEmpty {
            let cleaned=topic.replacingOccurrences(of:#"(?i)\b(чи|вже|реаліз\p{L}*|код\p{L}*|вимог\p{L}*|відповідає|implement\p{L}*|in|code|does|was|is|the|to)\b"#,with:" ",options:.regularExpression)
            stored=ProjectMemory.find(cleaned,project:p)
        }
        if comparison {
            brief.keys=ResearchText.exactKeys(([topic]+stored.map(\.detail)).joined(separator:" "))
        } else {
            let ids=Set(stored.compactMap(\.memoryID))
            for n in brief.notes.prefix(6) where !ids.contains(n.id) {
                stored.append(SourceHit(title:(n.origin ?? n.kind.rawValue)+" · "+ProjectMemory.stamp(n.date),detail:String(n.text.withoutSecrets.prefix(420)),location:"memory://"+p.id.uuidString+"/"+n.id.uuidString,score:1,memoryID:n.id,isTask:false))
            }
        }
        let engine=ResearchEngine()
        var settings=p.sources
        settings.snapshot=false;settings.web=false
        var files=[SourceHit]()
        let lookups=brief.keys.filter{!ResearchText.includesKey($0,in:topic)}.prefix(2)
        for q in [topic]+lookups.map({$0.uppercased()}) {
            guard !Task.isCancelled else {return (MeetingBrief(),[])}
            let hits=await engine.search(q,root:p.url,settings:settings,mode:.local,allowRemote:false)
            for h in hits where !files.contains(where:{$0.location==h.location && $0.line==h.line}) {
                let quoted=h.title+" "+h.detail
                if !brief.keys.isEmpty && !brief.keys.contains(where:{ResearchText.includesKey($0,in:quoted)}) {continue}
                files.append(h)
            }
        }
        for h in files.prefix(4) {
            for k in ResearchText.exactKeys(h.detail) where !brief.keys.contains(k) && brief.keys.count<10 {brief.keys.append(k)}
        }
        return (brief,MeetingSearch.select(stored+files,limit:comparison ? 6 : 10))
    }
}

struct BriefingView:View {
    @ObservedObject var model:Assistant
    let p:Project
    @PanelState private var target:MeetingBrief.Pair?
    var body:some View {
        let summary=model.briefing
        VStack(alignment:.leading,spacing:7) {
            if summary.matchedGroups>0 {
                Text("Зустрічей · \(summary.matchedGroups)    Відкритих задач · \(summary.tasks.count)").font(.caption.bold())
            }
            if !model.prepKeys.isEmpty {
                Text(model.prepKeys.map{$0.uppercased()}.joined(separator:"  ·  ")).font(.caption.monospaced()).textSelection(.enabled)
                if !model.linkRequests(p).isEmpty {
                    Button("Оновити Jira та PR за ключами"){model.refreshLinks()}.disabled(model.preparing)
                }
            }
            if !summary.agenda.isEmpty {
                Text("Що обговорити").font(.headline)
                ForEach(Array(summary.agenda.enumerated()),id:\.offset){_,line in Text("• "+line).textSelection(.enabled)}
            }
            ForEach(summary.changes.prefix(8)) {pair in
                VStack(alignment:.leading,spacing:6){
                    Label(pair.reason,systemImage:"arrow.triangle.branch").font(.caption.bold()).foregroundStyle(.orange)
                    ForEach([pair.old,pair.new]){ note in
                        Button {
                            model.selectedNote=note.id;model.page = .notes
                        } label:{
                            VStack(alignment:.leading) {
                                Text(ProjectMemory.stamp(note.utteranceDate ?? note.date)).font(.caption).foregroundStyle(.secondary)
                                Text(note.text).lineLimit(5).multilineTextAlignment(.leading)
                            }
                        }.buttonStyle(.plain).panelHover()
                    }
                    Button("Залишити актуальним новіший запис…"){target=pair}.buttonStyle(.link).disabled(model.locked || model.busy || model.preparing)
                }.padding(10).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:10))
            }
            if summary.skipped>0 {Text("Змінені або недоступні джерела у проєкті · \(summary.skipped). Перевірте записи в нотатках.").foregroundStyle(.orange).font(.caption)}
        }.font(.callout)
        .alert("Замінити попередню домовленість?",isPresented:Binding(get:{target != nil},set:{if !$0 {target=nil}}),presenting:target) {pair in
            Button("Залишити новішу"){
                let topic=model.prepTopic
                model.resolve(pair.old,with:pair.new)
                model.prepareBriefing(topic)
            }
            Button("Скасувати",role:.cancel){}
        } message:{pair in Text("Попередня версія залишиться в історії. Задачі не зміняться.\n\n"+pair.new.text)}
    }
}
