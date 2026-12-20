import Foundation
import CryptoKit
import SwiftUI

/// Store the relative locator and fingerprint, never an extra copy of the source file.
struct MemoryFile:Codable,Hashable {
    let path:String
    let line:Int?
    let fingerprint:String
    static func digest(_ data:Data)->String { Data(SHA256.hash(data:data)).base64EncodedString() }
    static func capture(_ hit:SourceHit,project:Project)->MemoryFile? {
        guard let fingerprint=hit.revision,hit.contextID==nil,!hit.displayOnly,hit.workTab==nil,
              let root=ResearchEngine.physicalRoot(project.url),hit.location.hasPrefix(root.path+"/"),
              project.inside(URL(fileURLWithPath:hit.location)) else {return nil}
        let relative=String(hit.location.dropFirst(root.path.count+1))
        return MemoryFile(path:relative,line:hit.line,fingerprint:fingerprint)
    }
    func url(in p:Project)->URL? {
        guard !path.isEmpty,!path.hasPrefix("/"),!path.split(separator:"/").contains("..") else {return nil}
        guard let root=ResearchEngine.physicalRoot(p.url) else {return nil}
        let url=root.appending(path:path)
        guard p.inside(url),let raw=realpath(url.path,nil) else {return nil}
        defer {free(raw)}
        guard String(cString:raw)==url.path,
              ResearchCorpus.isDocument(url) ? p.sources.documents : p.sources.code else {return nil}
        return url
    }
    static func staleIDs(_ p:Project)->Set<UUID> {
        let anchored=p.notes.filter{!($0.files ?? []).isEmpty}
        guard !anchored.isEmpty else {return []}
        let links=Set(anchored.flatMap{$0.files ?? []})
        let urls=links.compactMap{$0.url(in:p)}
        let blocked=ContextPolicy.blocked(urls.map(\.path),project:ResearchEngine.physicalRoot(p.url))
        var digests=[String:String]()
        for u in Set(urls) where !blocked.contains(u.path) {
            if let bytes=ResearchCorpus.read(u) {digests[u.path]=digest(bytes)}
        }
        return Set(anchored.compactMap{ note in
            let bad=(note.files ?? []).contains{link in
                guard let u=link.url(in:p) else {return true}
                return digests[u.path] != link.fingerprint
            }
            return bad ? note.id : nil
        })
    }
    static func inherited(_ hits:[SourceHit],project:Project)->[MemoryFile] {
        var ids=Set(hits.compactMap(\.memoryID))
        for task in project.tasks where ids.contains(task.id) {
            if let id=task.noteID {ids.insert(id)}
        }
        return project.notes.filter{ids.contains($0.id)}.flatMap{$0.files ?? []}
    }
    static func stillCurrent(_ hits:[SourceHit],project:Project?) -> Bool {
        for hit in hits {
            guard let fingerprint=hit.revision else {continue}
            let url=URL(fileURLWithPath:hit.location)
            guard let project, project.inside(url), let bytes=ResearchCorpus.read(url),digest(bytes)==fingerprint else {return false}
        }
        return true
    }
}

extension Assistant {
    func remember(_ item:Exchange,as type:NoteType) {
        guard let p=project, canReuse(item),item.validation != .rejected,item.validation != .missing else {
            notice="Для збереження оберіть підтверджену відповідь.";return
        }
        let cited=Set((ClaimAudit.claims(item.text) ?? []).flatMap(\.refs))
        let selected=item.hits.enumerated().filter{cited.isEmpty || cited.contains($0.offset+1)}.map(\.element)
        let direct=selected.compactMap{MemoryFile.capture($0,project:p)}
        let dependencies=MemoryFile.inherited(selected,project:p)
        var unique=Set<MemoryFile>()
        let anchors=(direct+dependencies).filter{unique.insert($0).inserted}
        if !dependencies.isEmpty {
            var checks=p
            checks.notes=[ProjectNote(kind:.summary,text:"",files:dependencies)]
            guard MemoryFile.staleIDs(checks).isEmpty else {notice="Спершу звірте джерела нотатки.";return}
        }
        guard MemoryFile.stillCurrent(selected,project:p) else {notice="Файл уже змінився. Повторіть пошук.";return}
        let keys=ResearchText.exactKeys(([item.searchQuestion ?? "",item.text]+selected.map{$0.title+" "+$0.detail}).joined(separator:" "))
        guard !selected.contains(where:{$0.revision != nil && MemoryFile.capture($0,project:p)==nil}) else {
            notice="Не вдається перевірити шлях до джерела.";return
        }
        let label=selected.prefix(3).map{$0.title+($0.line.map{" · \($0)"} ?? "")}.joined(separator:" · ")
        saveNote(item.text,as:type,origin:label.isEmpty ? nil : label,files:anchors.isEmpty ? nil : anchors,keys:keys)
        if storageOK {selectedNote=nil;page = .notes}
    }
    func resolve(_ previous:ProjectNote,with next:ProjectNote) {
        guard let p=project,!busy,!locked, previous.id != next.id,
              p.notes.contains(where:{$0.id==previous.id && $0.resolvedBy==nil && $0.retired != true}),
              p.notes.contains(where:{$0.id==next.id && $0.resolvedBy==nil && $0.retired != true}),
              next.date>previous.date, MeetingBrief.related(previous,next) else {return}
        invalidateMemory(previous.id)
        editProject{ project in
            if let i=project.notes.firstIndex(where:{$0.id==previous.id}) {project.notes[i].resolvedBy=next.id}
        }
    }
    func verifyAgain(_ note:ProjectNote) {
        guard let p=project,!busy,!locked,let old=note.files,!old.isEmpty,
              p.notes.contains(where:{$0.id==note.id && $0.resolvedBy==nil && $0.retired != true}) else {return}
        var replacements=[MemoryFile]()
        for item in old {
            guard let url=item.url(in:p),ContextPolicy.blocked([url.path],project:ResearchEngine.physicalRoot(p.url)).isEmpty,
                  let bytes=ResearchCorpus.read(url) else {notice="Первинний файл недоступний.";return}
            replacements.append(MemoryFile(path:item.path,line:item.line,fingerprint:MemoryFile.digest(bytes)))
        }
        let updated=ProjectNote(kind:note.kind,text:note.text,origin:note.origin,supersedes:note.id,group:note.group,
                                files:replacements,keys:note.keys,meetingKind:note.meetingKind,owner:note.owner,due:note.due,utteranceDate:note.utteranceDate)
        invalidateMemory(note.id)
        editProject{p in
            guard let index=p.notes.firstIndex(where:{$0.id==note.id}) else {return}
            p.notes[index].retired=true;p.notes.insert(updated,at:0)
        }
        selectedNote=updated.id
    }
}

struct NoteEvidenceView:View {
    @ObservedObject var model:Assistant
    let note:ProjectNote
    let project:Project
    @PanelState private var stale:Bool?
    @PanelState private var confirm=false
    var body:some View {
        if let files=note.files,!files.isEmpty {
            VStack(alignment:.leading,spacing:4) {
                Text(stale==nil ? "Перевіряю версії файлів…" : stale==true ? "Файл змінено або недоступний. Запис виключено з відповідей." : "Вміст файлів збігається зі збереженою версією.")
                    .font(.caption).foregroundStyle(stale==true ? Color.orange : Color.secondary)
                ForEach(files,id:\.self){file in
                    Button(file.path+(file.line.map{" · \($0)"} ?? "")) {
                        guard let url=file.url(in:project) else {return}
                        model.openHit(SourceHit(title:file.path,detail:"",location:url.path,score:1,line:file.line))
                    }.buttonStyle(.link).lineLimit(2)
                }
                if stale==true && note.retired != true && note.resolvedBy==nil {
                    Button("Я звірив запис з файлами…"){confirm=true}
                }
            }.task(id:note.id){
                var subset=project
                subset.notes=[note]
                let single=subset
                let current=await Task.detached{MemoryFile.staleIDs(single)}.value
                if !Task.isCancelled {stale=current.contains(note.id)}
            }.alert("Підтвердити актуальність запису?",isPresented:$confirm){
                Button("Створити підтверджену версію"){model.verifyAgain(note)}
                Button("Скасувати",role:.cancel){}
            } message:{Text("Перевірте вміст кожного файла й номер рядка. Попередня версія збережеться в історії.")}
        }
    }
}
