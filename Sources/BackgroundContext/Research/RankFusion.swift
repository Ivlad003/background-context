import Foundation

/// Retrieval channels vote once per file. Rank is never a proof or a hint confidence.
enum RankFusion {
    static func scores(_ lists:[([String],Double)],k:Double=20) -> [String:Double] {
        var votes=[String:Double]()
        for (paths,weight) in lists where weight>0 {
            var seen=Set<String>()
            for key in paths where seen.insert(key).inserted {
                votes[key,default:0] += weight / (k+Double(seen.count))
            }
        }
        return votes
    }

    static func rerank(_ rows:[SourceHit], lists:[([String],Double)], query:LocalQuestion, limit:Int=8) -> [SourceHit] {
        let votes=scores(lists)
        let pool=Dictionary(rows.map{($0.location,$0)},uniquingKeysWith:{a,b in a.score >= b.score ? a:b})
        var ranked=[(Double,SourceHit)]()
        for hit in pool.values {
            let literal=hit.title+" "+hit.detail
            let matched=query.keys.filter{ResearchText.includesKey($0,in:literal)}
            if !query.keys.isEmpty && matched.isEmpty {continue}
            if query.ownerRequested && !LocalQuestion.assignment(hit.detail) {continue}
            let definition=CodeWords.defined(hit.detail)
            let exact=definition.map{query.identifiers.contains($0.name.lowercased())} ?? false
            var value=hit.score
            if query.keys.isEmpty {
                // Re-score the *passage*, so a popular file cannot rescue an unrelated row.
                value += 1.35 * (votes[hit.location] ?? 0)
                if exact {value += 0.28}
                if query.code, definition?.callable == true {value += 0.025}
                if query.prose, ResearchCorpus.isDocument(URL(fileURLWithPath:hit.location)){value += 0.03}
            } else {value += Double(matched.count)*0.2}
            ranked.append((value,hit))
        }
        let sorted=ranked.sorted{ a,b in
            if a.0 != b.0 {return a.0>b.0}
            return a.1.location < b.1.location
        }.map(\.1)
        return MeetingSearch.select(sorted,limit:limit)
    }
}
