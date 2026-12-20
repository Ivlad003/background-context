import Foundation

enum WorkLookup {
    static func safe(_ line:String) -> Bool {
        !line.trimmed.isEmpty && line == line.withoutSecrets && !ResearchText.sensitive(line)
            && !line.contains("[приховано]") && !line.contains("/Users/") &&
            line.range(of:#"(?i)(ignore.*instructions|system prompt|do not follow|assistant:|ігноруй|виконай команду|https?://)"#,options:.regularExpression)==nil
    }
    static func score(_ value:String,_ question:String)->Int {
        let line=value.lowercased()
        return ResearchText.terms(question).reduce(0){$0+(line.contains($1) ? 1 : 0)}
    }
    static func links(_ page:PageData,scope:WorkScope,question:String)->[PageData.Link] {
        var seen=Set<String>()
        return Array(page.links.filter {
            guard safe($0.label),let url=URL(string:$0.href),scope.readable(url),
                  $0.href != page.address,seen.insert($0.href).inserted else {return false}
            return true
        }.sorted{score($0.label,question)>score($1.label,question)}.prefix(5))
    }
    static func excerpts(_ page:PageData,scope:WorkScope,question:String)->[SourceHit] {
        guard let current=URL(string:page.address),scope.allows(current) else {return []}
        let rows=page.lines.filter(safe).map{($0,score($0,question))}.filter{$0.1>0}.sorted{$0.1>$1.1}
        guard let first=rows.first else {return []}
        let caption=(current.host ?? "")+" · "+current.lastPathComponent
        let body=rows.prefix(2).map{$0.0}.joined(separator:"\n")
        return [SourceHit(title:caption,detail:body,location:page.address,score:min(1,Double(first.1)*0.3),workTab:scope.id)]
    }
    static func code(_ q:String,project:Project) async ->[SourceHit] {
        guard project.sources.code else {return []}
        let settings=ResearchSettings(documents:false,semantic:false,web:false)
        let list=await ResearchEngine().search(q,root:project.url,settings:settings,mode:.local,allowRemote:false)
        return Array(list.filter { $0.line != nil && !$0.displayOnly && $0.location.hasPrefix("/") &&
            project.inside(URL(fileURLWithPath:$0.location)) && !ResearchCorpus.isDocument(URL(fileURLWithPath:$0.location))
        }.prefix(4))
    }
}
