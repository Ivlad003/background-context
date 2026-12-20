import Foundation

enum SpeechCorrection {
    // Preserve the digits. A standalone acronym and a number are not necessarily an issue.
    static func identifiers(_ raw:String)->String {
        raw.replacingOccurrences(of:#"(?i:\b(задач[аіуею]|завдання|тікет\p{L}*|issue|ticket|jira|таск\p{L}*))([ \t]+)([A-Z][A-Z0-9]{1,9})[ \t]+([1-9][0-9]{0,8})\b(?![.,][0-9])"#,
                                 with:"$1$2$3-$4",options:.regularExpression)
    }
    static func weekday(_ raw:String)->(spoken:String,corrected:String)? {
        let pattern=#"(?i)\b(до|на|у|в)\s+([а-яґєії’'ʼ]{6,12})\b"#
        guard let regex=try? NSRegularExpression(pattern:pattern) else {return nil}
        var suggestions=[(String,String)]()
        for m in regex.matches(in:raw,range:NSRange(raw.startIndex...,in:raw)) {
            let pre=(raw as NSString).substring(with:m.range(at:1))
            let word=(raw as NSString).substring(with:m.range(at:2))
            let days=pre.lowercased()=="до" ? ["понеділка","вівторка","четверга","п’ятниці","суботи","неділі"] : ["понеділок","вівторок","четвер","п’ятницю","суботу","неділю"]
            func letters(_ s:String)->String{s.lowercased().filter(\.isLetter)}
            let x=letters(word)
            for day in days {
                let y=letters(day)
                guard x != y,x.suffix(4)==y.suffix(4),abs(x.count-y.count)<=1 else {continue}
                var costs=Array(0...y.count)
                for a in x {
                    var row=[costs[0]+1]
                    for (i,b) in y.enumerated(){row.append(min(row[i]+1,costs[i+1]+1,costs[i]+(a==b ? 0 : 1)))}
                    costs=row
                }
                if costs[y.count]<=2 {suggestions.append(((raw as NSString).substring(with:m.range),pre+" "+day))}
            }
        }
        return suggestions.count==1 ? suggestions[0] : nil
    }
}
