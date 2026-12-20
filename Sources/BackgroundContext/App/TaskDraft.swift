import AppKit

extension WorkCard {
    var jiraDraft:String {
        var sections=[String(goal.prefix(240))]
        if let owner, !owner.trimmed.isEmpty {sections.append("Відповідальний · \(owner)")}
        if let deadline, !deadline.trimmed.isEmpty {sections.append("Строк · \(deadline)")}
        for (label,text) in [("Контекст",context),("Очікуваний результат",expected),("Критерії приймання",verification),("Відкриті питання",clarifications)] where !text.trimmed.isEmpty {
            sections.append(label+"\n"+text.trimmed)
        }
        return sections.joined(separator:"\n\n").withoutSecrets
    }
}
extension Assistant {
    func prepareTask(_ text:String, origin:String, noteID:UUID?=nil, sources:[SourceHit]=[], inherited:Set<String>=[]) {
        guard !locked, editor==nil else {notice="Спершу збережіть або закрийте поточну картку.";return}
        let clean=text.trimmed.withoutSecrets
        guard !clean.isEmpty else {return}
        let rows=clean.components(separatedBy:.newlines).map{$0.trimmed}.filter{!$0.isEmpty}
        func field(_ labels:[String]) -> String? {
            for row in rows {
                guard let sep=row.firstIndex(where:{":·—".contains($0)}),
                      labels.contains(String(row[..<sep]).trimmed.lowercased()) else { continue }
                let value=String(row[row.index(after:sep)...]).trimmed
                if !value.isEmpty {return value}
            }
            return nil
        }
        let headline = field(["мета","завдання","goal","task","summary"]) ?? rows.first ?? clean
        draft(String(headline.prefix(240)),sources:sources,inherited:inherited)
        guard var card=editor else {return}
        card.noteID=noteID
        let explicit=field(["результат","очікуваний результат","expected","expected result"])
        let acceptance=field(["перевірка","критерії приймання","критерій","verification","acceptance criteria","ac"])
        card.expected=explicit ?? String(headline.prefix(600))
        card.owner=field(["відповідальний","виконавець","owner","assignee"])
        card.deadline=field(["строк","термін","дедлайн","due","deadline"])
        let context=[origin.withoutSecrets, clean==card.goal ? "" : clean].filter{!$0.isEmpty}
        card.context=String(context.joined(separator:"\n").prefix(2000))
        card.clarifications=field(["уточнення","questions"]) ?? (explicit==nil ? "Уточніть очікуваний результат перед передаванням." : "")
        card.verification=acceptance ?? "Звірити результат із вимогою «\(card.expected.prefix(220))». Додати підтвердження перевірки."
        if acceptance==nil || explicit==nil {notice="Перегляньте запропонований результат і критерій. Картку ще не надіслано."}
        editor=card
    }
    func copyJira(_ card:WorkCard) {
        guard card.ready, card.details==card.details.withoutSecrets, validCardSources(card) else {
            notice="Перевірте мету, результат, критерій і приватні дані.";return
        }
        let board=NSPasteboard.general
        board.prepareForNewContents(with:.currentHostOnly)
        notice=board.setString(card.jiraDraft,forType:.string) ? "Чернетка Jira в буфері Mac. Задачу не опубліковано." : "Не вдалося скопіювати."
    }
    func draftReply(_ item:Exchange) {
        guard canReuse(item), item.validation != .rejected && item.validation != .missing else {notice="Оберіть підтверджений уривок.";return}
        let citations=item.hits.prefix(6).enumerated().map{ i,h in
            "[\(i+1)] "+h.title+(h.line.map{" · рядок \($0)"} ?? "")
        }.joined(separator:"\n")
        prepareTask(item.text,origin:citations.isEmpty ? "Відповідь у чаті" : citations,
                    noteID:item.hits.first(where:{$0.isTask==false})?.memoryID,
                    sources:item.hits,inherited:item.inheritedPaths)
    }
}
