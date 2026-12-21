import Foundation

/// Snapshot the sources at submit time. Background speech and OCR never initiate a model call.
struct MeetingSearch {
    let statements: [TimedLine]
    let screen: WindowText?
    let aboutMeeting: Bool
    let aboutScreen: Bool
    let requestedSource: ImportedSource?
    let localQuery: String
    let context: String
    let citations: [SourceHit]

    private let focusedQuote: TimedLine?
    var matchID: UUID? {focusedQuote?.id}
    private let overview: Bool
    let limited: Bool
    private let missingIdentifier: Bool

    static let transcriptLimit = 600
    private static let filler = Set("""
        yes yeah okay going gonna because that's that think then after right want like have has more one two could will
        just let know they their them was were you your would now these really can some from does very than later way need well
        вже так дуже його або каже коли якщо може мене вона кажуть щось буде інші можна треба цьому зараз який яке
        """.split(whereSeparator:\.isWhitespace).map(String.init))

    private static func relevantTerms(_ text:String) -> [String] {
        ResearchText.terms(text).filter { !filler.contains($0) }
    }

    /// Prefer repeated subject words and identifiers to conversational filler.
    private static func keywords(_ fragments:[String]) -> [String] {
        var scores = [String:Int]()
        for (i,text) in fragments.reversed().enumerated() {
            for word in relevantTerms(text) where word.count >= 4 || word.contains(where:\.isNumber) {
                let identifier = word.contains(where:\.isNumber) || word.contains("_") || word.contains("-")
                scores[word,default:0] += 12 - min(8,i) + min(8,word.count) + (identifier ? 20 : 0)
            }
        }
        return scores.keys.sorted { a,b in scores[a] == scores[b] ? a < b : scores[a]! > scores[b]! }
    }

    private static let broadTerms = Set("""
        summary summarize summarise transcript conversation meeting minutes recap discussion discuss discussing
        decided decide decisions action items agree agreed asked speaker talking today yesterday current main topic
        підсумуй підсумок підсумувати зустріч зустрічі розмови розмову розмова дзвінок дзвінку репліки
        обговорюють обговорювали обговорення кажуть говорили рішення вирішили погодили домовилися
        домовились домовленості наступні кроки терміни дії хто робить відповідальні коли які щодо всі усі сьогодні вчора
        """.split(whereSeparator:\.isWhitespace).map(String.init))

    // Spread candidates across the whole discussion, including the middle. The
    // separate end-of-meeting editor always reads the full available transcript.
    private static func spread(_ indices:[Int]) -> [Int] {
        guard indices.count > 2 else {return indices}
        var order = [indices[0],indices[indices.count-1]]
        var intervals = [(0,indices.count-1)]
        var head = 0
        while head < intervals.count {
            let (lo,hi) = intervals[head]
            head += 1
            let mid = (lo+hi)/2
            order.append(indices[mid])
            if mid-lo > 1 { intervals.append((lo,mid)) }
            if hi-mid > 1 { intervals.append((mid,hi)) }
        }
        return order
    }

    private static func passages(_ transcript:[TimedLine], priority:[Int]) -> [TimedLine] {
        // Never sever a timecode, a negation or a date in the middle of a line.
        var remaining = 3500
        var result = [Int](), visited = Set<Int>()
        for index in priority where visited.insert(index).inserted {
            let size = transcript[index].context.count + (result.isEmpty ? 0 : 1)
            if size <= remaining {
                result.append(index)
                remaining -= size
            }
            if remaining < 16 { break }
        }
        return result.sorted().map { transcript[$0] }
    }

    init(query:String, transcript:[TimedLine], frames:[WindowText], voice:Bool, liveSession:Bool=false, anchor:UUID?=nil) {
        let lower = query.lowercased()
        let figma = lower.contains("figma"), plaud = lower.contains("plaud")
        requestedSource = figma == plaud ? nil : (plaud ? .plaud : .figma)
        let topicQuestion = lower.range(of:#"(обговор|говорять|говорили|кажуть|сказа|розмов|зустріч|співрозмов|на дзвінку|на колі|зараз.*питан|питан.*зараз|яка тема|про що (вони|йде мова)|що виріш|домовил|транскри|discuss|meeting|talking|conversation|did (they|we|he|she) (say|decide)|current (topic|question)|transcript)"#,options:.regularExpression) != nil
        let visual = !frames.isEmpty && lower.range(of:#"(екран|вікн|макет|дизайн|на слайді|на кадрі|скр[іи]н|бачиш|показують|ось тут|\b(screen|window|mockup|design)\b|on this slide|what.*see)"#,options:.regularExpression) != nil
        let summary = lower.range(of:#"(підсум|домовленост|що (?:ми )?вирішили|до чого дійшли|про що домовил|хто що робить|які наступні кроки|summari[sz]e|recap|action items|meeting minutes|what did we (agree|decide)|meeting summary)"#,options:.regularExpression) != nil
        let meeting = topicQuestion || ((summary || lower.contains("про що")) && !transcript.isEmpty)
        aboutMeeting = meeting
        aboutScreen = visual
        let words = Self.relevantTerms(query).filter { !Self.broadTerms.contains($0) }
        let ids = ResearchText.exactKeys(query)
        func rank(_ text:String) -> Int {
            let folded = text.lowercased()
            let tokens = Set(folded.split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" }.map(String.init))
            let exactCount = ids.filter { ResearchText.includesKey($0,in:folded) }.count
            if !ids.isEmpty && exactCount == 0 {return 0}
            return words.reduce(100 * exactCount) { score, word in
                if tokens.contains(word) {return score + 2*word.count}
                if ids.contains(word) {return score}
                if folded.contains(word) {return score+word.count}
                if word.count >= 6, word.contains(where:{!$0.isASCII}),
                   tokens.contains(where:{$0.hasPrefix(word.dropLast(1))}) {return score+word.count-2}
                return score
            }
        }
        let candidates = transcript.enumerated().reversed().compactMap { i,line -> (Int,Int)? in
            let score = rank(line.text)
            return score > 0 ? (i,score) : nil
        }.sorted { $0.1 > $1.1 }
        let follow = ResearchText.isFollowUp(query)
        let target = candidates.first.map { transcript[$0.0] }
        var priority = candidates.prefix(3).map { $0.0 }
        let exactMissing = !ids.isEmpty && candidates.isEmpty
        var highlights = [Int]()
        if summary && !exactMissing && target == nil {
            highlights = transcript.indices.filter { MeetingReview.extract(transcript[$0]).contains(where:\.included) }
            priority += Self.spread(highlights)
            if highlights.isEmpty {priority += Self.spread(Array(transcript.indices))}
        }
        for (i,_) in candidates.prefix(3) {
            priority += Array(max(0,i-1)...min(transcript.count-1,i+1))
        }
        if liveSession && !exactMissing && !summary {
            // Use a fresh line as well as older literal matches. A code-specific
            // question without a speech match must not acquire unrelated audio.
            let useTail = target == nil && (meeting || !AnswerScope.requiresEvidence(query))
            if target != nil,let i=transcript.indices.last,rank(transcript[i].text)>0 {priority.insert(i,at:min(1,priority.count))}
            // Keep matching passages even after later, unrelated remarks. For a
            // deictic question include the turn that was audible when typing began.
            if useTail,let anchor,let i=transcript.firstIndex(where:{$0.id == anchor}) {
                priority += Array(max(0,i-1)...min(transcript.count-1,i+1))
            }
            if useTail {priority += transcript.indices.suffix(4).reversed()}
        } else if !exactMissing && (meeting || follow || voice || visual) && !summary {
            priority += transcript.indices.suffix(10).reversed()
        }
        if liveSession {
            var seen=Set<Int>()
            priority=Array(priority.filter{seen.insert($0).inserted}.prefix(6))
        }
        let lines = Self.passages(transcript,priority:priority)
        let best = target ?? (summary ? lines.first : nil)
        let screenMatch = frames.reversed().map { ($0,rank($0.text)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.first?.0
        let frame = visual ? frames.last : (screenMatch ?? (meeting || follow ? frames.last : nil))
        screen = frame
        statements = lines
        context = lines.map(\.context).joined(separator:"\n")
        focusedQuote = target
        overview = summary && target == nil
        limited = summary && (highlights.isEmpty ? transcript.count : highlights.count) > lines.count
        missingIdentifier = exactMissing && !transcript.isEmpty
        func excerpt(_ text:String) -> String {
            guard text.count > 420 else {return text}
            let phrase = (ids + words).compactMap { text.range(of:$0,options:.caseInsensitive) }.first
            let start = phrase.flatMap { text.index($0.lowerBound,offsetBy:-110,limitedBy:text.startIndex) } ?? text.startIndex
            let segment = text[start...]
            return (start == text.startIndex ? "" : "…") + String(segment.prefix(418)) + (segment.count > 418 ? "…" : "")
        }
        var refs = [SourceHit]()
        if let frame, !frame.text.isEmpty {
            let rows = frame.text.components(separatedBy:"\n")
            let relevant = rows.filter { rank($0) > 0 }
            let detail = String((relevant.isEmpty ? rows : relevant).joined(separator:" · ").prefix(430))
            refs.append(SourceHit(title:"Вікно · " + frame.stamp,detail:detail,location:"",score:1,live:.window))
        }
        let focusedTranscript = meeting || follow || best != nil || liveSession
        if focusedTranscript, let quote = best ?? lines.last(where:{ $0.source == .application }) ?? lines.last {
            let hit = SourceHit(title:"Розмова · \(quote.stamp) · \(quote.speaker)",detail:excerpt(quote.text),location:"",score:1,live:.transcript)
            refs.insert(hit,at:visual ? refs.count : 0)
        }
        if liveSession && !summary,let target {
            for line in lines where line.id != target.id && refs.count<3 {
                let title="Розмова · "+line.stamp+" · "+line.speaker
                if !refs.contains(where:{$0.title==title}) {
                    refs.append(SourceHit(title:title,detail:excerpt(line.text),location:"",score:1,live:.transcript))
                }
            }
        }
        if summary && target == nil {
            for quote in lines where refs.count < 4 && quote.id != best?.id {
                let title = "Розмова · \(quote.stamp) · \(quote.speaker)"
                if !refs.contains(where:{$0.title == title}) {
                    refs.append(SourceHit(title:title,detail:excerpt(quote.text),location:"",score:1,live:.transcript))
                }
            }
        }
        citations = refs
        if meeting || follow || visual {
            let others = lines.filter { $0.source == .application }
            let spoken = Self.keywords((others.isEmpty ? lines : others).map(\.text))
            let visible = Self.keywords(Array((frame?.text ?? "").components(separatedBy:"\n").prefix(14)))
            let primary = visual ? visible : spoken
            let secondary = visual ? spoken : visible
            let top = primary.prefix(secondary.isEmpty ? 6 : 4) + secondary.prefix(primary.isEmpty ? 6 : 2)
            let names = words.filter { word in
                let related = lines.contains { $0.text.localizedCaseInsensitiveContains(word) } || frame?.text.localizedCaseInsensitiveContains(word) == true
                return related || word.contains(where:\.isNumber) || word.contains("_") || word.contains("-")
            }
            let terms = (names.prefix(3) + top).joined(separator:" ")
            localQuery = terms.isEmpty ? query : terms
        } else { localQuery = query }
    }

    /// Keep one result per available source type before filling remaining slots.
    static func select(_ hits:[SourceHit], limit:Int = 6) -> [SourceHit] {
        var kinds = Set<String>(), priority = [SourceHit](), rest = [SourceHit]()
        for hit in hits {
            let kind: String
            if let live = hit.live { kind = live.rawValue }
            else if hit.memoryID != nil { kind = hit.isTask == true ? "task" : "note" }
            else if let source = hit.imported { kind = source.rawValue }
            else if hit.contextID != nil { kind = "attachment" }
            else if hit.location.hasPrefix("/") {
                kind = ResearchCorpus.isDocument(URL(fileURLWithPath:hit.location)) ? "doc" : "code"
            } else { kind = "remote" }
            if kinds.insert(kind).inserted { priority.append(hit) } else { rest.append(hit) }
        }
        return Array((priority + rest).prefix(limit))
    }

    func fallback(hits:[SourceHit], searchOnly:Bool, language:AnswerLanguage) -> String {
        let uk = language == .ukrainian
        if let requestedSource {
            let excerpts = hits.filter { $0.imported == requestedSource }.prefix(3)
            if !excerpts.isEmpty { return excerpts.map { $0.title + "\n" + $0.detail }.joined(separator:"\n") }
        }
        if aboutMeeting && statements.isEmpty {
            let quotes = hits.filter { $0.imported == .plaud }.prefix(3)
            if !quotes.isEmpty { return quotes.map { $0.title + "\n" + $0.detail }.joined(separator:"\n") }
            if missingIdentifier { return uk ? "У репліках немає згадки про цей ідентифікатор." : "No matching identifier in the conversation." }
            return uk ? "Ще немає реплік для визначення теми. Увімкніть «Слухати» та перевірте джерело звуку." : "No speech is available yet. Start listening and check the audio source."
        }
        if !aboutMeeting, let quote = hits.first, quote.live == .transcript {
            return quote.title + "\n" + quote.detail
        }
        if aboutMeeting {
            let others = statements.filter { $0.source == .application }
            let displayed:[TimedLine]
            if let focusedQuote { displayed = [focusedQuote] }
            else if overview {displayed = statements}
            else { displayed = Array((others.isEmpty ? statements : others).suffix(4)) }
            let quotes = displayed.map { "[\($0.stamp) · \($0.speaker)] \($0.text)" }.joined(separator:"\n")
            if !quotes.isEmpty {
                let extra = limited ? (uk ? "\nВибрані репліки. Повний огляд доступний через «Завершити й підсумувати»." :
                                          "\nSelected passages. Use Finish and summarize for a full review.") : ""
                return (uk ? "З розмови\n" : "From the conversation\n") + quotes + extra
            }
        }
        if let hit = hits.first {
            if searchOnly { return hit.detail }
            return (uk ? "Модель не відповіла. Знайдений уривок [1]\n" : "No model reply. Matching excerpt [1]\n") + hit.detail
        }
        return uk ? "Не знайшов підтвердження в доступних джерелах." : "I found no supporting evidence in the available sources."
    }
}
