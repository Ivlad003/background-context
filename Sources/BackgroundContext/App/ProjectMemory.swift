import Foundation

/// Private, project-scoped evidence. A lookup never changes the archive or grants access.
enum ProjectMemory {
    static func requested(_ q: String) -> Bool {
        q.range(of:#"(?i)(вчора|учора|сьогодні|минул(ого|ій)|тижня|збережен|нотат|домовил|вирішил|пам[’ʼ']ят|залишил|незаверш|останні[йх]? (?:мітинг|зустріч)|чернет|кому доруч|після зустріч|підсум|yesterday|today|last week|last meeting|saved|notes?|decided|agreed|pending|action items?)"#,options:.regularExpression) != nil
    }
    static func changesSinceYesterday(_ q:String) -> Bool {
        let s=q.lowercased()
        return (s.contains("змінил") || s.contains("changed")) &&
            ["з учора","з вчора","від учора","від вчора","since yesterday"].contains(where:s.contains)
    }
    static func historicalQuestion(_ q:String) -> Bool {
        if changesSinceYesterday(q) {return true}
        let s=q.lowercased()
        if s.range(of:#"(збережен|нотат|пам[’ʼ']ят|історі[яю]|saved notes?|project memory|чернетк|last meeting|останн\p{L}* (?:мітинг|зустріч))"#,options:.regularExpression) != nil {return true}
        return s.range(of:#"(вчора|учора|минул|yesterday|last week)"#,options:.regularExpression) != nil &&
            s.range(of:#"(домов|виріш|обговор|погод|рішенн|залиш|зустріч|мітинг|завдан|задач|agreed|decid|discussion|meeting|action|tasks?)"#,options:.regularExpression) != nil
    }
    static func stamp(_ d:Date) -> String {
        d.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(Locale(identifier:"uk_UA")))
    }
    static func find(_ q:String, project:Project, now:Date = Date(), calendar:Calendar = .current, limit:Int = 6, allowComparison:Bool = true) -> [SourceHit] {
        let query = String(q.trimmed.prefix(1200)).lowercased()
        guard !query.isEmpty, !ResearchText.sensitive(query), !project.notes.isEmpty || !project.tasks.isEmpty else {return []}
        if allowComparison && changesSinceYesterday(query) {
            let today = calendar.startOfDay(for:now)
            let subject=query.replacingOccurrences(of:#"\b(?:що|як|змінил\p{L}*|від|учора|вчора|записі|рішенні|what|changed|since|yesterday|about|щодо)\b"#,with:" ",options:.regularExpression)
            let candidates=find("нотатки "+subject,project:project,now:now,calendar:calendar,limit:max(6,project.notes.count+project.tasks.count),allowComparison:false)
            let eligible=Set(candidates.compactMap(\.memoryID))
            var byID=[UUID:ProjectNote]()
            for note in project.notes {byID[note.id]=note}
            var pairs=[SourceHit]()
            for note in project.notes where note.date >= today && note.date<=now && note.retired != true && eligible.contains(note.id) {
                var cursor=note, seen=Set<UUID>()
                while cursor.date>=today, let previous=cursor.supersedes, seen.insert(previous).inserted, let prior=byID[previous] {cursor=prior}
                guard cursor.date<today, pairs.count+2<=limit else {continue}
                for (title,version) in [("Станом на вчора",cursor),("Актуальна версія",note)] {
                    pairs.append(SourceHit(title:title+" · "+stamp(version.date),detail:version.text.withoutSecrets,
                        location:"memory://"+project.id.uuidString+"/"+version.id.uuidString,score:1,memoryID:version.id,isTask:false))
                }
            }
            return pairs
        }
        let keys = ResearchText.exactKeys(q)
        let stale=MemoryFile.staleIDs(project)
        let wants = requested(query)
        let pending = query.range(of:#"(незаверш|залишил|pending|open tasks)"#,options:.regularExpression) != nil
        let lastMeeting = query.range(of:#"(останн\p{L}* (?:мітинг|зустріч)|last meeting)"#,options:.regularExpression) != nil
        let group=lastMeeting ? project.notes.filter{$0.group != nil && $0.retired != true && $0.resolvedBy==nil && !stale.contains($0.id)}.max(by:{$0.date<$1.date})?.group : nil
        if lastMeeting && group==nil {return []}
        let onlyTasks = pending || query.range(of:#"(задач|завдан|чернет|pending|tasks?|draft)"#,options:.regularExpression) != nil
        let dayOffset:Int? = ["вчора","учора","yesterday"].contains(where:query.contains) ? -1 :
            (["сьогодні","today"].contains(where:query.contains) ? 0 : nil)
        let lastWeek = query.contains("минулого тижня") || query.contains("last week")
        let week = calendar.date(byAdding:.weekOfYear,value:-1,to:now).flatMap { calendar.dateInterval(of:.weekOfYear,for:$0) }
        let historical = query.contains("історі") || query.contains("попередн") || query.contains("history")
        let noise = ["домов","збер","рішенн","виріш","вчора","учора","сьогод","нотат","питання","зустрі","щодо","минул","тижн","хто","коли","підсум","задач","завдан","чернет","залиш","після","треба","іще","було","останн","незаверш","мітинг","яких","погод","невикон","дій","пункт","відповідаль","пам","історі","попередн","обговор","нагад","розмов","дзвінк","сказа","what","saved","note","yesterday","today","decid","agreed","last","week","meeting","history","did","pending","tasks","draft"]
        let tokens = ResearchText.terms(query).filter { word in !noise.contains(where:word.hasPrefix) }
        let focus = tokens.filter { $0.count >= 3 && $0.allSatisfy(\.isASCII) }
        var matches = [(Double,Date,SourceHit)]()
        func collect(_ text:String, title:String, id:UUID, date:Date, task:Bool) {
            if let dayOffset, let target = calendar.date(byAdding:.day,value:dayOffset,to:now),
               !calendar.isDate(date,inSameDayAs:target) {return}
            if lastWeek, week?.contains(date) != true {return}
            let body = text.withoutSecrets
            let clean = String(title.withoutSecrets.prefix(180))
            let folded=(clean+" "+body).lowercased()
            if !keys.isEmpty && !keys.contains(where:{ ResearchText.includesKey($0,in:folded) }) {return}
            if !focus.isEmpty && keys.isEmpty && !focus.contains(where:folded.contains) {return}
            let found = tokens.filter { token in
                folded.contains(token) || (!token.allSatisfy(\.isASCII) && token.count >= 5 && folded.contains(token.prefix(5)))
            }
            guard !found.isEmpty || !keys.isEmpty || (tokens.isEmpty && (wants || onlyTasks)) else {return}
            let exact = !keys.isEmpty || folded.contains(query)
            let rank = (exact ? 0.97 : 0.46 + 0.38 * Double(found.count)/Double(max(1,tokens.count)))
                + (onlyTasks == task ? 0.05 : 0) + (wants ? 0.04 : 0)
            var start = body.startIndex
            if body.count>420, let r=(keys + found).compactMap({body.range(of:$0,options:.caseInsensitive)}).first {
                start = body.index(r.lowerBound, offsetBy:-95,limitedBy:body.startIndex) ?? body.startIndex
            }
            let passage = (start==body.startIndex ? "" : "…") + String(body[start...].prefix(420)) + (body[start...].count>420 ? "…" : "")
            let hit = SourceHit(title:clean.contains(stamp(date)) ? clean : clean+" · "+stamp(date),detail:passage,location:"memory://"+project.id.uuidString+"/"+id.uuidString,
                                score:min(1,rank),memoryID:id,isTask:task)
            matches.append((rank,date,hit))
        }
        let closed=Set(project.tasks.filter{[.done,.failed].contains($0.state)}.compactMap(\.noteID))
        for note in project.notes where note.retired != true || historical {
            if !historical && (stale.contains(note.id) || note.resolvedBy != nil) {continue}
            if let group, note.group != group {continue}
            if pending && (closed.contains(note.id) || !note.text.contains("] Дії · ")) {continue}
            let label = (stale.contains(note.id) ? "Джерело змінилось · " : "") + (note.retired == true || note.resolvedBy != nil ? "Замінено · " : "") + note.kind.rawValue + (note.origin.map{" · "+$0} ?? "") + (note.keys ?? []).map{" · "+$0}.joined()
            collect(note.text,title:label,id:note.id,date:note.date,task:false)
        }
        let blocked=ContextPolicy.blocked(project.tasks.flatMap{$0.sourcePaths ?? []},project:project.url)
        for card in project.tasks {
            if let id=card.noteID, !historical && (stale.contains(id) || project.notes.contains(where:{$0.id==id && ($0.retired==true || $0.resolvedBy != nil)})) {continue}
            if !blocked.isDisjoint(with:card.sourcePaths ?? []) {continue}
            if let group, !project.notes.contains(where:{$0.id==card.noteID && $0.group==group}) {continue}
            if pending && [.done,.failed].contains(card.state) {continue}
            if !keys.isEmpty || !wants || onlyTasks || !query.contains("виріш") {
                let fields = [card.goal,card.remoteID,card.owner,card.deadline,card.context,card.expected,card.verification,card.clarifications,card.progress]
                collect(fields.compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · "),
                        title:"Задача · "+card.state.rawValue,id:card.id,date:card.updated,task:true)
            }
        }
        return matches.sorted { $0.0 == $1.0 ? $0.1 > $1.1 : $0.0 > $1.0 }.prefix(limit).map{$0.2}
    }
    static func localAnswer(_ hits:[SourceHit]) -> String {
        hits.enumerated().filter{$0.element.memoryID != nil}.map{index,hit in
            "[\(index+1)] \(hit.title)\n\(hit.detail)"
        }.joined(separator:"\n\n")
    }
}

extension Assistant {
    func protectReview() -> Bool {
        guard meetingReview != nil else { return false }
        notice = "Спершу збережіть або видаліть огляд зустрічі."
        return true
    }
    @discardableResult func saveMeetingNotes(_ items:[MeetingReview.Item], title:String) -> Bool {
        let texts=items.map(\.entry)
        guard let p=project, !locked, !texts.isEmpty, storageOK else {notice="Для збереження потрібен доступний проєкт.";return false}
        let origin=String(title.trimmed.withoutSecrets.prefix(120))
        let batch=UUID()
        var seen=Set<String>()
        let cleaned = texts.map{$0.trimmed.withoutSecrets}.filter{!$0.isEmpty && seen.insert($0).inserted}
        guard !cleaned.isEmpty, !cleaned.contains(where:{$0.count>1200}) else {notice="Перевірте пункти огляду. До 1200 символів на пункт.";return false}
        let added=cleaned.filter{value in !p.notes.contains{$0.origin == origin && $0.text==value && $0.retired != true && Calendar.current.isDateInToday($0.date)}}
        let lookup=Dictionary(items.map{($0.entry.trimmed.withoutSecrets,$0)},uniquingKeysWith:{first,_ in first})
        let notes=added.compactMap { text -> ProjectNote? in
            guard let item=lookup[text] else {return nil}
            return ProjectNote(id:item.id,kind:item.kind == .decision ? .decision : .summary,text:text,origin:origin,group:batch,keys:ResearchText.exactKeys(origin+" "+item.text),meetingKind:item.kind.rawValue,owner:item.owner,due:item.due,utteranceDate:item.source.time)
        }
        if !notes.isEmpty {
            editProject{$0.notes.insert(contentsOf:notes,at:0)}
            if !storageOK {
                editProject { $0.notes.removeAll{$0.group==batch} }
                notice="Не вдалося зберегти огляд. Чернетка залишається відкритою."
                return false
            }
        }
        selectedNote=notes.first?.id
        return true
    }
    func invalidateMemory(_ id:UUID) {
        if busy {cancelReply()}
        answerPlan=nil
        selectedNote=nil
        messages.removeAll{$0.hits.contains{$0.memoryID==id}}
        threadText=""; directHistory=""
        resetBriefing()
    }
    func replaceNote(_ old:ProjectNote, with value:String) {
        let text=value.trimmed.withoutSecrets
        guard !text.isEmpty, text.count<=1200, !busy, !locked, text != old.text,
              project?.notes.contains(where:{$0.id==old.id && $0.retired != true && $0.resolvedBy==nil}) == true else {return}
        invalidateMemory(old.id)
        let new=ProjectNote(kind:old.kind,text:text,origin:old.origin,supersedes:old.id,group:old.group,files:old.files,keys:ResearchText.exactKeys((old.origin ?? "")+" "+text),meetingKind:old.meetingKind,utteranceDate:old.utteranceDate)
        editProject { p in
            if let index=p.notes.firstIndex(where:{$0.id==old.id}) {
                p.notes[index].retired=true
                p.notes.insert(new,at:0)
            }
        }
        selectedNote=new.id
    }
    func deleteNote(_ id:UUID) {
        guard !busy, !locked else { return }
        invalidateMemory(id)
        editProject { p in
            p.notes.removeAll{$0.id==id}
            for i in p.notes.indices where p.notes[i].resolvedBy==id {p.notes[i].resolvedBy=nil}
        }
    }
    func openMemory(_ hit:SourceHit) {
        guard let id=hit.memoryID, let p=project, hit.location=="memory://"+p.id.uuidString+"/"+id.uuidString else {return}
        if hit.isTask==true, let task=p.tasks.first(where:{$0.id==id}) {
            guard validCardSources(task) else {return}
            guard editor==nil || editor==task else {notice="Збережіть поточну чернетку."; return}
            editor=task; page = .work
        } else if p.notes.contains(where:{$0.id==id}) {
            selectedNote=id; page = .notes
        } else {notice="Запис змінено або видалено. Оновіть пошук."}
    }
}
