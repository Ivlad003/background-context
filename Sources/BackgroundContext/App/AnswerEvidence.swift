import SwiftUI

enum EvidenceStatus: String {
    case reviewed = "Агент звірив твердження з цитатами"
    case references = "Номери посилань звірено"
    case uncited = "Без перевірених посилань"
    case rejected = "Відповідь не пройшла перевірку джерел"
    case extract = "Уривки джерел"
    case missing = "Недостатньо підтверджень"

    /// Structural and literal checks, not an entailment classifier. Never treat an index as proof.
    static func inspect(_ answer:String, sources:[SourceHit], strict:Bool=false) -> EvidenceStatus {
        guard !answer.isEmpty else {return .missing}
        let parsed=answer as NSString
        let matches=refs.matches(in:answer,range:NSRange(location:0,length:parsed.length))
        if matches.isEmpty { return strict ? .rejected : .uncited }
        var evidence=[String]()
        for match in matches {
            let token=parsed.substring(with:match.range(at:1))
            guard let number=Int(token),number>0,number<=sources.count,number<=6 else {return .rejected}
            let hit=sources[number-1]
            guard !hit.detail.trimmed.isEmpty, !hit.displayOnly, hit.title != "Local reference withheld" else {return .rejected}
            evidence.append(hit.title+" "+String(hit.detail.prefix(450)))
        }
        let text=refs.stringByReplacingMatches(in:answer,range:NSRange(location:0,length:parsed.length),withTemplate:"")
        let cited=evidence.joined(separator:"\n")
        for key in ResearchText.exactKeys(text) where !ResearchText.includesKey(key,in:cited) { return .rejected }
        if strict {
            guard let claims=ClaimAudit.claims(answer), claims.allSatisfy({row in
                row.refs.allSatisfy({$0>0 && $0<=min(6,sources.count)}) && ClaimAudit.local(row.text,row.refs.map{sources[$0-1].title+" "+String(sources[$0-1].detail.prefix(450))})
            }) else {return .rejected}
            // Each claim must match its own citation group. A number from another
            // source elsewhere in the answer cannot support a swapped attribution.
            var start=0
            var group=[String]()
            for (i,match) in matches.enumerated() {
                group.append(evidence[i])
                let end=NSMaxRange(match.range)
                if i+1<matches.count, parsed.substring(with:NSRange(location:end,length:matches[i+1].range.location-end)).trimmed.isEmpty {continue}
                let raw=parsed.substring(with:NSRange(location:start,length:end-start))
                let claim=refs.stringByReplacingMatches(in:raw,range:NSRange(raw.startIndex...,in:raw),withTemplate:"")
                if !supported(claim,by:group) {return .rejected}
                start=end
                group.removeAll()
            }
            if !supported(parsed.substring(from:start),by:[]) {return .rejected}
        }
        return .references
    }
    private static func supported(_ text:String,by evidence:[String]) -> Bool {
            let cited=evidence.joined(separator:"\n")
            for key in ResearchText.exactKeys(text) where !ResearchText.includesKey(key,in:cited) {return false}
            let facts=Set(numbers.matches(in:cited,range:NSRange(cited.startIndex...,in:cited)).map{(cited as NSString).substring(with:$0.range)})
            for number in numbers.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
                if !facts.contains((text as NSString).substring(with:number.range)) {return false}
            }
            for quote in quotations.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
                let words=(text as NSString).substring(with:quote.range(at:1))
                if !evidence.contains(where:{$0.localizedCaseInsensitiveContains(words)}) {return false}
            }
            return true
    }
    private static let refs=try! NSRegularExpression(pattern:#"\[\s*([0-9]+(?:\s*[,–-]\s*[0-9]+)*)\s*\]"#)
    private static let numbers=try! NSRegularExpression(pattern:#"(?<![\p{L}\d])\d+(?:[:.,]\d+)*(?![\p{L}\d])"#)
    private static let quotations=try! NSRegularExpression(pattern:#"[«“"]([^»”"\n]{5,})[»”"]"#)
    static func absentKeys(_ q:String, hits:[SourceHit]) -> [String] {
        ResearchText.exactKeys(q).filter { key in
            !hits.contains{ResearchText.includesKey(key,in:$0.title+" "+String($0.detail.prefix(450)))}
        }
    }
}

struct AnswerChoice {
    var indices:Set<Int>
    var speech:Bool
    var history:Bool
    var strict:Bool
    var audit=false
}
struct AnswerPlan:Identifiable {
    let id=UUID()
    let question:String
    let agent:String
    let hits:[SourceHit]
    let meeting:String
    let prior:String
    let selectable:Set<Int>
    var choice:AnswerChoice
    let render:(AnswerChoice)->String
    let finish:(AnswerChoice?)->Void
    mutating func include(_ index:Int, _ on:Bool) {
        guard selectable.contains(index) else {return}
        if on {choice.indices.insert(index)}
        else {
            choice.indices.remove(index)
            if hits[index].live == .transcript {choice.speech=false}
        }
    }
    mutating func includeConversation(_ on:Bool) {
        choice.speech=on && !meeting.isEmpty
        for i in selectable where hits[i].live == .transcript {include(i,choice.speech)}
    }
    var chosen:[SourceHit] { Self.mask(hits,choice.indices) }
    static func mask(_ hits:[SourceHit], _ allowed:Set<Int>) -> [SourceHit] {
        guard !allowed.isEmpty else {return []}
        return hits.enumerated().map{index,hit in
            allowed.contains(index) ? hit : SourceHit(title:"Local reference withheld",detail:"",location:"",score:0)
        }
    }
}
extension Assistant {
    func canOfferOnce(_ hit:SourceHit) -> Bool {
        guard let p=project, !isLocal, !hit.displayOnly, hit.contextID==nil, hit.workTab==nil,
              hit.live==nil, hit.memoryID==nil, hit.location.hasPrefix("/"), p.inside(URL(fileURLWithPath:hit.location)),
              !hit.detail.isEmpty, hit.detail==hit.detail.withoutSecrets,
              !hit.detail.contains("[приховано]"), !ResearchText.sensitive(hit.title), !ResearchText.sensitive(hit.detail),
              !allContext.contains(where:{($0.kind == .file && $0.location==hit.location) ||
                  ($0.kind == .folder && hit.location.hasPrefix($0.location+"/"))}) else {return false}
        let url=URL(fileURLWithPath:hit.location)
        return (ResearchCorpus.isDocument(url) ? p.sources.documents : p.sources.code) &&
            ContextPolicy.blocked([hit.location],project:p.url).isEmpty
    }
    func closePlan(_ choice:AnswerChoice?=nil) {
        guard let plan=answerPlan else {return}
        answerPlan=nil
        plan.finish(choice)
    }
    func reviewSources(question:String, hits:[SourceHit], safe:[SourceHit], meeting:String, prior:String,
                       render:@escaping(AnswerChoice)->String) async -> AnswerChoice? {
        let defaults=Set(safe.indices.filter{!safe[$0].detail.isEmpty})
        let selectable=defaults.union(hits.indices.filter{canOfferOnce(hits[$0])})
        let selection=AnswerChoice(indices:defaults,speech:!meeting.isEmpty,history:!prior.isEmpty,strict:true)
        let token=session
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, token==session, answerPlan==nil else {continuation.resume(returning:nil);return}
                answerPlan=AnswerPlan(question:question,agent:project?.agent.title ?? "Codex",hits:hits,meeting:meeting,prior:prior,
                                      selectable:selectable,choice:selection,render:render,finish:{continuation.resume(returning:$0)})
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.session==token, self?.ask?.isCancelled==true else {return}
                self?.closePlan()
            }
        }
    }
}

struct EvidenceReviewView:View {
    @ObservedObject var model:Assistant
    let plan:AnswerPlan
    private func flag(_ path: WritableKeyPath<AnswerChoice,Bool>) -> Binding<Bool> {
        Binding(get:{plan.choice[keyPath:path]},set:{ value in
            guard model.answerPlan?.id==plan.id else {return}
            model.answerPlan?.choice[keyPath:path]=value
        })
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("Перед запитом").font(.headline)
                Spacer()
                Label(plan.agent,systemImage:"network").font(.caption)
            }
            Text(plan.question).lineLimit(3).textSelection(.enabled)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    Text("Позначені уривки отримає агент. Вибір діє один раз. Нотатки й задачі залишаються на Mac.").font(.callout).foregroundStyle(.secondary)
                    if plan.hits.isEmpty {
                        Text("Джерел не знайдено. Щоб дозволити загальну відповідь без доказів, вимкніть «Лише за джерелами».").font(.callout).foregroundStyle(.orange)
                    } else if plan.choice.indices.isEmpty && !plan.choice.speech {
                        Text("Оберіть уривок або натисніть «Лише уривки» для перегляду без агента.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(Array(plan.hits.enumerated()),id:\.offset) { i,h in
                        VStack(alignment:.leading,spacing:4) {
                            Toggle("[\(i+1)] "+h.title,isOn:Binding(get:{plan.choice.indices.contains(i)},set:{ on in
                                guard plan.selectable.contains(i),var next=model.answerPlan,next.id==plan.id else {return}
                                next.include(i,on)
                                model.answerPlan=next
                            })).disabled(!plan.selectable.contains(i)).font(.callout.bold())
                            if !plan.selectable.contains(i) {Text("Лише на Mac").foregroundStyle(.secondary).font(.caption)}
                            Text(String(h.detail.prefix(450))).font(.callout).textSelection(.enabled)
                        }.padding(9).frame(maxWidth:.infinity,alignment:.leading).background(Color.tintPanel,in:RoundedRectangle(cornerRadius:10)).panelHover()
                    }
                    if !plan.meeting.isEmpty {Toggle("Додати весь відібраний контекст розмови",isOn:Binding(get:{plan.choice.speech},set:{ value in
                        guard var next=model.answerPlan,next.id==plan.id else {return}
                        next.includeConversation(value);model.answerPlan=next
                    }))}
                    if !plan.prior.isEmpty {Toggle("Додати історію чату",isOn:flag(\.history))}
                    Toggle("Лише за джерелами",isOn:flag(\.strict))
                    if plan.choice.strict && !plan.choice.indices.isEmpty {
                        Toggle("Додатково звірити кожне твердження",isOn:flag(\.audit))
                        Text("Другий запит до того самого агента містить твердження відповіді й процитовані уривки. Можлива додаткова оплата провайдера.").font(.caption).foregroundStyle(.secondary)
                    }
                    DisclosureGroup("Переглянути весь запит") {
                        Text(plan.render(plan.choice)).textSelection(.enabled).font(.caption).fixedSize(horizontal:false,vertical:true)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,4)
            }
            Divider()
            HStack {
                Button("Назад") {model.input=plan.question; model.cancelReply()}
                Spacer()
                Button("Лише уривки") {model.closePlan()}
                Button(plan.choice.audit && plan.choice.strict && !plan.choice.indices.isEmpty ? "Два запити" : "Надіслати раз") {model.closePlan(plan.choice)}.buttonStyle(.borderedProminent)
                    .disabled(plan.choice.strict && plan.choice.indices.isEmpty && !plan.choice.speech)
            }
        }.padding(15)
    }
}
