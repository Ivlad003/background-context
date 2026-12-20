import Foundation
import Testing
@testable import BackgroundContext

@Suite("Live overlays")
@MainActor
struct OverlayTests {
    private func session(_ demo: ReleaseTests.Demo) -> Assistant {
        let model = Assistant(archive:demo.archive, calls:ProviderCalls(
            analyze: { _,_,_,_ in Issue.record("Unexpected voice analysis"); return "" },
            agent: { _,_,_,_,_,_ in Issue.record("Unexpected agent"); return "" }))
        model.setMode(.local)
        return model
    }
    @Test func sourceAndCaptionsAdvanceSeparately() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let model = session(demo)
        model.prefs.includeSystem = true
        model.listening = true
        model.input = "keep draft"
        model.chooseLayout(.text)
        let t = Date()
        model.receive(VoiceSegment(text:"first",source:.application,time:t))
        let note = Exchange(text:"synthetic finding",hint:true)
        model.add(note)
        model.receive(VoiceSegment(text:"last",source:.microphone,time:t.addingTimeInterval(4)))
        model.receive(VoiceSegment(text:"create a new task",source:.application,time:t.addingTimeInterval(2)))
        model.add(Exchange(text:"my question",mine:true))
        #expect(model.captions.map(\.text) == ["create a new task","last"])
        #expect(model.captions.map(\.speaker) == ["Співрозмовники","Я"])
        #expect(model.overlayContext?.id == note.id)
        #expect(model.editor == nil && !model.busy && !model.direct && model.project == nil)
        model.chooseLayout(.mini)
        model.togglePin(note.id)
        model.prefs.hints = .manual
        #expect(model.overlayContext == nil && model.overlay.pinned == nil)
        model.add(Exchange(text:"not an explicit answer",hint:true))
        #expect(model.overlayContext == nil)
        model.prefs.hints = .frequent
        #expect(model.overlayContext == nil)
        let answer = Exchange(text:"direct reply")
        model.add(answer)
        #expect(model.overlayContext?.id == answer.id && model.captions.count == 2)
        model.stop()
        #expect(model.captions.isEmpty && model.input == "keep draft")
        #expect(model.overlayContext?.id == answer.id)
        let data = try String(contentsOf:demo.archive.url,encoding:.utf8)
        #expect(!data.contains("synthetic finding") && !data.contains("create a new task") && !data.contains("direct reply"))
    }
    @Test func pinPreviewHistoryAndClear() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let model = session(demo)
        let one = SourceHit(title:"one",detail:"A",location:"https://example.org/a",score:1)
        let two = SourceHit(title:"two",detail:"B",location:"https://example.org/b",score:1)
        model.chooseLayout(.mini)
        let answer = Exchange(text:"see these",hits:[one,two])
        model.add(answer)
        model.overlay.hoveredSource = answer.id
        model.add(Exchange(text:"newer"))
        #expect(model.overlayContext?.id == answer.id)
        model.inspectSource(answer.id,index:1)
        model.inspectSource(answer.id,index:99)
        #expect(model.previewSource == two)
        #expect(model.originalAction(two) == nil)
        let expanded = model.panelSize.height
        for i in 1...50 { model.add(Exchange(text:String(i))) }
        #expect(model.messages.count == 32 && model.previewSource == two)
        model.togglePin(answer.id)
        model.closePreview()
        #expect(model.panelSize.height < expanded && model.overlayContext?.id == answer.id)
        model.chooseLayout(.text)
        for i in 51...110 { model.add(Exchange(text:String(i))) }
        #expect(model.messages.count == 32 && model.overlayContext?.id == answer.id)
        model.chooseLayout(.mini)
        model.togglePin(answer.id)
        #expect(model.overlayContext?.text == "110")
        model.clearSession()
        #expect(model.overlayContext == nil && model.overlay == OverlaySelection())
        model.setMode(.online)
        #expect(model.originalAction(two) != nil)
        #expect(model.originalAction(SourceHit(title:"bad",detail:"",location:"https://user@example.org/",score:1)) == nil)
        #expect(model.originalAction(SourceHit(title:"bad",detail:"",location:"file:///test",score:1)) == nil)
        #expect(model.originalAction(SourceHit(title:"bad",detail:"",location:"https://example.org/",score:1,contextID:UUID())) == nil)
    }
    @Test func localSearchAndChangedPolicy() async throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let doc = try demo.write("Transit.md","ArrivalLocalTime is required.")
        let model = session(demo)
        model.pin(demo.project)
        model.chooseLayout(.mini)
        model.send("ArrivalLocalTime",searchOnly:true)
        await model.ask?.value
        let answer = try #require(model.overlayContext)
        model.inspectSource(answer.id)
        let source = try #require(model.previewSource)
        #expect(URL(fileURLWithPath:source.location).standardizedFileURL.path == doc.standardizedFileURL.path)
        #expect(source.detail.contains("ArrivalLocalTime"))
        #expect(model.originalAction(source) != nil)
        model.togglePin(answer.id)
        _ = try demo.write(".gitignore","Transit.md\n")
        model.inspectSource(answer.id)
        #expect(model.previewSource == nil && model.overlayContext == nil && model.overlay.pinned == nil)
        model.add(answer)
        model.chooseLayout(.text)
        #expect(model.overlayContext == nil)
    }
    @Test func cleanupAcrossModesAndProjects() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let file = try demo.write("Spec.md","Private example")
        let model = session(demo)
        model.pin(demo.project)
        let attachment = try ContextItem.file(file)
        model.addContext(attachment)
        let hit = SourceHit(title:"private",detail:"excerpt",location:file.path,score:1,contextID:attachment.id)
        let answer = Exchange(text:"Found",hits:[hit])
        model.chooseLayout(.mini)
        model.add(answer)
        model.togglePin(answer.id)
        model.inspectSource(answer.id)
        #expect(model.originalAction(hit) != nil)
        model.removeItem(attachment)
        #expect(model.overlayContext == nil && model.overlay == OverlaySelection() && model.originalAction(hit) == nil)
        model.listening = true
        model.add(Exchange(text:"session A",hint:true))
        model.stop()
        model.listening = true
        #expect(model.overlayContext == nil)
        model.stop()
        let old = Exchange(text:"before switching")
        model.add(old)
        model.togglePin(old.id)
        model.pin(demo.other)
        #expect(model.overlayContext == nil && model.overlay == OverlaySelection())
        model.add(Exchange(text:"online switch"))
        model.setMode(.online)
        #expect(model.overlayContext == nil && model.captions.isEmpty)
    }
    @Test func pendingDirectQuestionExcludesPeerAudio() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let model = session(demo)
        model.prefs.includeSystem = true
        model.listening = true
        model.direct = true
        for layout in PanelLayout.allCases {
            model.chooseLayout(layout)
            model.receive(VoiceSegment(text:"publish",source:.application,time:Date()))
            #expect(model.direct && !model.busy && model.captions.isEmpty && model.editor == nil && model.messages.isEmpty)
        }
        model.stop()
    }
}

extension OverlayTests {
    @Test func textLayoutLinksAndCode() throws {
        let safe = "https://example.org/guide"
        let text = "Перегляд \(safe) або http://example.org/ignored та https://user@example.org/private"
        let rows = [CaptionText.Line(prefix:"",text:text)]
        let online = CaptionText.render(rows,online:true)
        let offline = CaptionText.render(rows,online:false)
        let range = (text as NSString).range(of:safe)
        let link = try #require(online.attribute(.link,at:range.location,effectiveRange:nil) as? URL)
        #expect(link.absoluteString == safe)
        #expect(offline.attribute(.link,at:range.location,effectiveRange:nil) == nil)
        for raw in ["http://example.org/ignored","https://user@example.org/private","file:///tmp/ignored","javascript:alert(0)"] {
            #expect(!CaptionTextView.allowed(try #require(URL(string:raw))))
        }
        let view = CaptionTextView(frame:.zero)
        var opened = [URL]()
        view.follow = { opened.append($0) }
        view.clicked(onLink:link,at:range.location)
        view.clicked(onLink:URL(fileURLWithPath:"/tmp/example"),at:0)
        #expect(opened == [link])
    }
    @Test func textSourceHasPreviewAndPassThroughIsIndependent() throws {
        let demo = try ReleaseTests.Demo()
        defer { demo.remove() }
        let model = session(demo)
        let hit = SourceHit(title:"Billing.swift",detail:"return price",location:"",score:1)
        let answer = Exchange(text:"A short answer",hits:[hit])
        model.add(answer)
        model.chooseLayout(.text)
        let height = model.panelSize.height
        #expect(!model.captionPassThrough)
        model.inspectSource(answer.id)
        #expect(model.previewSource == hit && model.panelSize.height > height)
        model.captionPassThrough = true
        model.chooseLayout(.mini)
        #expect(model.previewSource == nil && model.captionPassThrough)
        model.chooseLayout(.text)
        #expect(model.captionPassThrough && model.panelSize.height == height)
    }
}
