import Foundation
import CryptoKit

/// Trusted profile lives alongside the application preferences, outside the checkout.
struct TernReviewProfile: Codable, Equatable {
    let project:String
    let kit:String
    let scripts:[String:String]
    let transcription:String
    let speech:String
    let voice:String
    var directory:URL {URL(fileURLWithPath:kit,isDirectory:true)}
    static func load(from directory:URL) -> Self? {
        guard let bytes=try? Data(contentsOf:directory.appending(path:"TernReview.json")) else {return nil}
        return try? JSONDecoder().decode(Self.self,from:bytes)
    }
    func supports(_ root:URL?) -> Bool {
        root?.resolvingSymlinksInPath().path == URL(fileURLWithPath:project).resolvingSymlinksInPath().path
    }
    func validate(_ root:URL) throws {
        guard supports(root) else {throw TernProblem("Для подвійного рев’ю виберіть налаштований проєкт.")}
        guard scripts["prepare.py"] != nil else {throw TernProblem("Перевірте контрольні суми профілю.")}
        for name in scripts.keys {
            let url=directory.appending(path:name)
            guard url.resolvingSymlinksInPath().path.hasPrefix(directory.resolvingSymlinksInPath().path+"/"),
                  let data=try? Data(contentsOf:url),scripts[name]==Self.sha(data) else {
                throw TernProblem("Файли профілю рев’ю змінилися або недоступні. Перевірте налаштування.")
            }
        }
    }
    static func sha(_ data:Data) -> String {SHA256.hash(data:data).map {String(format:"%02x",$0)}.joined()}
    func audio(_ original:AudioSettings) -> AudioSettings {
        var copy=original
        copy.sttModel=transcription
        copy.ttsModel=speech
        copy.ttsVoice=voice
        return copy
    }
}

struct TernReview: Equatable, Codable {
    let slug:String
    let revision:String
    var keys:[String] {[slug+"-01",slug+"-02",slug+"-advisor"]}
    var valid:Bool {
        slug.range(of:"^voice[a-f0-9]{12}$",options:.regularExpression) != nil &&
        revision.range(of:"^[a-f0-9]{40}$",options:.regularExpression) != nil
    }
    func folder(_ profile:TernReviewProfile) -> URL {profile.directory.appending(path:"runs").appending(path:slug)}
    static func parse(_ slug:String,plan:TernPlan) throws -> Self {
        let text=String(decoding:plan.content,as:UTF8.self)
        let lines=text.components(separatedBy:"\n")
        let review=Self(slug:slug,revision:lines.count>1 ? String(lines[1].dropFirst(6)) : "")
        let standard=lines.contains("agent: bc-cursor-review")
        guard review.valid,lines.prefix(7).elementsEqual(["name: "+slug,"base: "+review.revision,"parallel: 2",
                    standard ? "agent: bc-cursor-review" : "agent: cursor-audit","finish: none","stop_on_failure: true","steps:"]),
              lines.filter({$0.hasPrefix("  - id: ")})==review.keys.map({"  - id: "+$0}),
              lines.contains(standard ? "    agent: bc-fable-review" : "    agent: advisor"),
              lines.contains("    needs: [\(slug)-01, \(slug)-02]"),
              !lines.contains("    approve: true") else {throw TernProblem("План не відповідає профілю подвійного рев’ю.")}
        return review
    }
    struct Ticket: Equatable, Codable {
        let review:TernReview
        let id:String
        let project:String
        var delivered=false
        func matches(_ run:TernRun) -> Bool {
            review.valid && !id.isEmpty && run.id==id && run.name==review.slug && run.finish=="none" &&
                Set(run.tasks.map(\.id))==Set(review.keys) && run.tasks.count==3
        }
        static func load(from url:URL) -> Self? {
            guard let data=try? Data(contentsOf:url),let item=try? JSONDecoder().decode(Self.self,from:data),
                  item.review.valid else {return nil}
            return item
        }
        func save(to url:URL) throws {try JSONEncoder().encode(self).write(to:url,options:.atomic)}
    }
    struct Receipt:Decodable {
        struct Decision:Decodable {let verdict:String; let reason:String; let next:String}
        let run:String
        let slug:String
        let revision:String
        let model:String
        let session:String
        let log_sha256:String
        let decisions:[String:Decision]
    }
    struct Summary:Equatable {
        let spoken:String
        let details:String
        let location:URL?
    }
    static func report(_ ticket:Ticket,run:TernRun,profile:TernReviewProfile) -> Summary {
        let review=ticket.review
        let unknown=Summary(spoken:"Не вдалося перевірити докази завершення рев’ю. Відкрийте запуск у Терн.",details:"Немає підтвердженого звіту.",location:nil)
        guard ticket.matches(run) else {return unknown}
        let folder=review.folder(profile)
        if run.status != "done" {
            let missing=run.tasks.first {$0.status=="failed" || $0.status=="blocked"}
            let reason=missing.map {$0.id.hasSuffix("-advisor") ? " Радник не завершив перевірку." : " Один з агентів не завершив перевірку."} ?? ""
            return Summary(spoken:run.description+reason+" Підсумкового висновку немає.",details:run.description,location:folder)
        }
        let url=folder.appending(path:"results/verified.json")
        let keys=Array(review.keys.prefix(2))
        guard run.done==3,let bytes=try? Data(contentsOf:url),bytes.count<200_000,
              let receipt=try? JSONDecoder().decode(Receipt.self,from:bytes),
              receipt.run==ticket.id,receipt.slug==review.slug,receipt.model=="claude-fable-5-2",
              receipt.revision==review.revision,!receipt.session.isEmpty,Set(receipt.decisions.keys)==Set(keys),
              let logs=try? FileManager.default.contentsOfDirectory(at:folder.appending(path:"audit"),includingPropertiesForKeys:nil),
              logs.contains(where: { $0.lastPathComponent.hasPrefix("claude-") && $0.pathExtension=="jsonl" &&
                    (try? Data(contentsOf:$0)).map(TernReviewProfile.sha)==receipt.log_sha256 }) else {return unknown}
        // Model prose stays local. Only predefined Ukrainian phrases go to OpenRouter.
        var speech=["Обидва агенти завершили рев’ю. Радник Фейбл перевірив чотири файли."]
        var detail=[String]()
        for (index,key) in keys.enumerated() {
            guard let result=receipt.decisions[key] else {return unknown}
            let topic=index==0 ? "У першій перевірці" : "У другій перевірці"
            let outcome:String
            switch result.verdict {
            case "DEFECT": outcome="радник підтвердив помилку."
            case "TEST_GAP": outcome="бракує тесту. Це не доводить помилку в роботі програми."
            case "REJECTED": outcome="радник відхилив знахідку як хибну."
            case "UNCERTAIN": outcome="даних для висновку недостатньо."
            case "CLEAR": outcome="у перевіреному сценарії проблем не виявлено."
            default:return unknown
            }
            speech.append(topic+" "+outcome)
            detail.append((index==0 ? "Перша перевірка" : "Друга перевірка")+" · "+result.verdict+"\n"+result.reason.withoutSecrets+"\n"+result.next.withoutSecrets)
        }
        return Summary(spoken:speech.joined(separator:" "),details:detail.joined(separator:"\n\n"),location:folder)
    }
}

extension TernClient {
    func pairPlan(_ root:URL,profile:TernReviewProfile) async throws -> TernPlan {
        try profile.validate(root)
        let slug="voice"+UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"").prefix(12)
        let script=profile.directory.appending(path:"prepare.py")
        _=try await TernCLI.execute(root,["-B","-E","-s",script.path,slug,"--voice"],nil,preparing:true)
        var plan=try await check(profile.directory.appending(path:"runs/\(slug)/plan.yaml"),root:root)
        plan.review=try TernReview.parse(slug,plan:plan)
        return plan
    }
    func launchReview(_ plan:TernPlan,root:URL,profile:TernReviewProfile) async throws -> TernReview.Ticket {
        try profile.validate(root)
        guard let review=plan.review,review.valid,try TernReview.parse(review.slug,plan:plan)==review,
              try Data(contentsOf:review.folder(profile).appending(path:"plan.yaml"))==plan.content else {
            throw TernProblem("План змінився. Повторіть запит на подвійне рев’ю.")
        }
        let state=try await runs(root)
        guard !state.contains(where:{$0.name==review.slug || ($0.name.hasPrefix("voice") && $0.live)}) else {
            throw TernProblem("Подвійне рев’ю вже запущено. Перевірте стан перед повтором.")
        }
        try Task.checkCancellation()
        let bytes=try await invoke(root,["orchestrate","start","-"],plan.content)
        let words=String(decoding:bytes,as:UTF8.self).split(separator:" ")
        guard words.count>=3,words[0]=="started",words[1]=="run",words[2].range(of:"^[a-f0-9]{8,64}$",options:.regularExpression) != nil
        else {throw TernProblem("Терн прийняв запит, але номер запуску невідомий. Перевірте список перед повтором.")}
        return .init(review:review,id:String(words[2]),project:root.path)
    }
}
