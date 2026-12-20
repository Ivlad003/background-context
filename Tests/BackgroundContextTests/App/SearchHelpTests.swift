import Foundation
import Darwin
import Testing
@testable import BackgroundContext

@MainActor @Suite("Assisted local retrieval")
struct SearchHelpTests {
    @Test func strictPhrases() throws {
        #expect(try SearchVariants.parse(#"["Blue train","blue train","кошик покупця"]"#,limit:3)==["Blue train","кошик покупця"])
        for invalid in [#"["run; rm -rf /"]"#,#"["file:///etc/passwd"]"#,#"["https://example.com"]"#,
                        #"["$(exit)"]"#,#"["token=foo"]"#,#"["a word","other word"]"#,
                        #"{"command":"do something"}"#,"not JSON","[]"] {
            #expect(throws:UIError.self){try SearchVariants.parse(invalid,limit:1)}
        }
        for secret in ["Authorization: Bearer sample","/Users/example/memo","[приховано] sample"," ","https://example.com"] {
            #expect(!SearchVariants.acceptable(secret))
        }
    }

    @Test func noMatchesAndPrivateDocuments() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.pin(demo.project)
        app.editProject{$0.sources.web=false;$0.sources.semantic=false;$0.sources.rewriteLimit=2}
        let file=try demo.write("Delivery.md","Schedule departure time 11:45. Unshared sample.")
        _=try demo.write("Times.swift","let departureTime = 1155")
        let item=try ContextItem.text("Schedule departure from platform 6.")
        app.addContext(item)
        app.threadText="unrelated history"
        app.send("How far is the GlacialLagoon?",searchOnly:true)
        await app.ask?.value
        let base=try #require(app.messages.last)
        #expect(base.hits.isEmpty && base.searchQuestion != nil)
        var calls=0
        app.helpSearch(.claude,item:base,question:"Which timetable?") { _,prompt in
            calls+=1
            #expect(prompt.contains("Which timetable?") && prompt.contains("up to 2"))
            for value in ["GlacialLagoon","platform 6","11:45","unrelated history",demo.project.path] {
                #expect(!prompt.contains(value))
            }
            return #"["schedule departure","departure time"]"#
        }
        await app.ask?.value
        let result=try #require(app.messages.last)
        #expect(calls==1 && result.assistedSearch && result.searchQuestion=="Which timetable?")
        // Darwin enumerates /private/var while Foundation may preserve the /var spelling.
        let canonical=try #require(realpath(file.path,nil))
        defer { free(canonical) }
        #expect(result.hits.map(\.location).contains(String(cString:canonical)))
        #expect(result.hits.compactMap(\.contextID).contains(item.id))
        #expect(result.hits.contains{$0.title=="Times.swift"})
        #expect(result.hits.count<=6 && Set(result.hits.map(\.detail)).count==result.hits.count)
        #expect(app.evidence(result.hits,speech:false,window:false).isEmpty)
        #expect(app.threadText=="unrelated history")
        app.helpSearch(.claude,item:result,question:"Again") { _,_ in calls+=1; return "[]" }
        await app.ask?.value
        #expect(calls==1 && !app.busy)
        app.editProject{$0.sources.code=false}
        app.helpSearch(.claude,item:base,question:"Which timetable?") { _,_ in #"["schedule departure"]"# }
        await app.ask?.value
        #expect(app.messages.last?.hits.contains{$0.title=="Times.swift"}==false)
        app.setMode(.local)
        #expect(!app.canHelpSearch)
    }

    @Test func abortAndRevoke() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.pin(demo.project)
        _=try demo.write("Memo.md","Frostwater direction west")
        let item=Exchange(text:"No matches",searchQuestion:"Unknown")
        app.add(item)
        app.helpSearch(.codex,item:item,question:"Unknown") { _,_ in
            try? await Task.sleep(for:.seconds(8))
            return #"["Frostwater direction"]"#
        }
        app.cancelReply()
        await app.ask?.value
        #expect(app.messages.count==1 && !app.busy)
        app.helpSearch(.codex,item:item,question:"Unknown") { _,_ in
            app.editProject{$0.sources.documents=false}
            return #"["Frostwater direction"]"#
        }
        await app.ask?.value
        #expect(app.messages.count==1 && !app.busy)
        app.helpSearch(.codex,item:item,question:"Unknown") { _,_ in
            app.clearSession()
            return #"["Frostwater direction"]"#
        }
        await app.ask?.value
        #expect(app.messages.isEmpty && !app.busy)
    }

    @Test func glossaryLocalOnly() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        _=try demo.write("Route.md","FrozenPort is a new terminal.")
        let terms=[TermEntry(enabled:true,name:"OrionLine",related:"FrozenPort")]
        var settings=ResearchSettings()
        settings.semantic=false
        let engine=ResearchEngine()
        let match=await engine.search("OrionLine",root:demo.project,settings:settings,mode:.local,terms:terms)
        #expect(match.first?.title=="Route.md")
        settings.relatedGlossary=false
        let unexpanded=await engine.search("OrionLine",root:demo.project,settings:settings,mode:.local,terms:terms)
        #expect(unexpanded.isEmpty)
        #expect(Terminology.analyze("OrionLine",terms:terms).privateMatch)
        #expect(Instructions.question("Test",language:.english,recent:"",hits:[],sentences:5).contains("at most 5"))
    }
}
