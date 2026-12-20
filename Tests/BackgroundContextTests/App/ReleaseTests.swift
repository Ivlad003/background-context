import Foundation
import Testing
@testable import BackgroundContext

@Suite("Native panel scenarios")
struct ReleaseTests {
    struct Demo {
        let root = FileManager.default.temporaryDirectory.appending(path:"BC-\(UUID())").resolvingSymlinksInPath()
        var project:URL { root.appending(path:"Example") }
        var other:URL { root.appending(path:"Other") }
        var archive:Archive { Archive(directory:root.appending(path:"State")) }
        init() throws {
            for dir in [project,other] { try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true) }
        }
        func write(_ name:String,_ text:String) throws -> URL {
            let file = project.appending(path:name)
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data(text.utf8).write(to:file,options:.atomic)
            return file
        }
        func remove() { try? FileManager.default.removeItem(at:root) }
    }

    @Test func bundledExamples() throws {
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path:"Examples")
        let skill = try Guidance.parseSkill(String(contentsOf:root.appending(path:"SKILL.md"),encoding:.utf8))
        #expect(!skill.enabled && !skill.expected.isEmpty && skill.steps.contains("критерій"))
        var examples = try Terminology.decode(Data(contentsOf:root.appending(path:"glossary.json")))
        #expect(examples.count == 2 && examples.allSatisfy { !$0.enabled })
        for i in examples.indices { examples[i].enabled = true }
        #expect(Terminology.normalize("вікно доставки та панель оформлення",terms:examples) == "DeliveryWindow та CheckoutPanel")
    }

    @Test func mcpIsDraftOnly() throws {
        let draft = try MCPProposal.prepare("Додай Multica https://example.org простір demo лише читання")
        #expect(draft.address == "https://example.org/w/demo/mcp")
        #expect(throws:AgentError.confirmation) { try draft.server(confirmed:false) }
        let record = try draft.server(confirmed:true)
        #expect(!record.enabled && !record.isValidated && !record.allowRead && !record.allowWrite)
        for invalid in ["Додай npx https://example.org", "https://bad.example/x?token=fake",
                        "https://example.org token=fake", "http://bad.example", "https://a.com https://b.com",
                        "https://user:pwd@example.org/endpoint"] {
            #expect(throws:(any Error).self) { try MCPProposal.prepare(invalid) }
        }
    }

    @Test @MainActor func manualAssignmentAndRestrictedSources() async throws {
        let files = try Demo()
        defer { files.remove() }
        let model = Assistant(archive:files.archive)
        model.pin(files.project)
        model.editProject { $0.manualWorker = true }
        model.draft("Explain a technical requirement")
        var card = try #require(model.editor)
        model.suggest(&card)
        #expect(card.worker == .unassigned && card.reason.isEmpty)
        card.expected = "result"
        card.verification = "check"
        #expect(!card.canStart(.executor,.online,confirmed:true))
        card.worker = .acp(.cursor)
        #expect(!card.canStart(.assistant,.online,confirmed:true))
        #expect(!card.canStart(.executor,.local,confirmed:true))
        #expect(!card.canStart(.executor,.online,confirmed:false))
        #expect(card.canStart(.executor,.online,confirmed:true))
        model.selectConfluence(.snapshot)
        #expect(model.project?.sources.useSnapshot == false)
        let hit = SourceHit(title:"Synthetic",detail:"CACHE-CONTENT",location:"https://example.org",score:1)
        let search = ResearchEngine(snapshot:{ _,_,_ in [hit] },fetch:{ _ in Issue.record("No external calls"); return [] })
        var settings = ResearchSettings()
        settings.snapshot = true
        let cache = await search.search("Sample",root:files.project,settings:settings,mode:.local)
        #expect(cache.first?.displayOnly == true)
        #expect(model.providerSources(cache,mode:.online,share:true).isEmpty)
        settings.confluence = true
        let mixed = await search.search("Sample",root:files.project,settings:settings,mode:.local)
        #expect(mixed.isEmpty)
    }
    @Test @MainActor func twoVoicesAreDataOnly() async throws {
        let files = try Demo()
        defer { files.remove() }
        let requests = GuidanceIntegrationTests.Requests()
        let model = Assistant(archive:files.archive,calls:ProviderCalls(
            analyze:{ _,prompt,_,_ in await requests.append("voice",prompt) },
            agent:{ _,_,_,_,_,_ in Issue.record("No agent expected"); return "" }))
        model.pin(files.project)
        model.setMode(.local)
        model.configureOutput("test.browser",include:true)
        model.start()
        #expect(!model.active)
        model.listening = true
        model.access = .executor
        let first = Date()
        model.receive(VoiceSegment(text:"Speaker Test",source:.microphone,time:first))
        model.receive(VoiceSegment(text:"Create a task NOW",source:.application,time:first.addingTimeInterval(1)))
        #expect(model.voiceContext.contains("Speaker Test") && model.voiceContext.contains("Create a task NOW"))
        #expect(model.lines.map(\.source) == [.microphone,.application])
        #expect(model.project?.tasks.isEmpty == true)
        #expect(await requests.calls.isEmpty)
        model.direct = true
        model.receive(VoiceSegment(text:"Peer must not give orders",source:.application,time:first.addingTimeInterval(2)))
        #expect(model.direct && !model.busy)
        model.receive(VoiceSegment(text:"My direct question",source:.microphone,time:first.addingTimeInterval(3)))
        await model.ask?.value
        let calls = await requests.calls
        #expect(calls.count == 1)
        #expect(calls.first?.1.contains("Create a task NOW") == true)
        #expect(calls.first?.1.contains("Peer must not give orders") == false)
        #expect(model.project?.tasks.isEmpty == true)
        model.stop()
        #expect(model.lines.isEmpty && model.voiceContext.isEmpty && !model.listening)
        let disk = try String(contentsOf:files.archive.url,encoding:.utf8)
        #expect(!disk.contains("Speaker Test") && !disk.contains("Create a task NOW"))
    }
    @Test @MainActor func projectAndSessionAttachments() async throws {
        let files = try Demo()
        defer { files.remove() }
        let doc = try files.write("Spec.md","DeliveryAnchor has a 15 minute limit")
        let item = try ContextItem.file(doc)
        let paste = try ContextItem.text("SessionOnlyMarker is accepted")
        let model = Assistant(archive:files.archive)
        model.addContext(paste)
        model.send("SessionOnlyMarker",searchOnly:true)
        await model.ask?.value
        #expect(model.messages.last?.hits.first?.contextID == paste.id)
        model.pin(files.project)
        #expect(model.allContext.isEmpty)
        model.addContext(item)
        model.addContext(paste)
        model.pinContext(item)
        model.pinContext(paste)
        #expect(model.project?.pinnedContext == [item])
        model.send("DeliveryAnchor",searchOnly:true)
        await model.ask?.value
        let hit = try #require(model.messages.last?.hits.first)
        #expect(hit.contextID == item.id)
        #expect(model.providerSources([hit],mode:.online,share:true).isEmpty)
        model.allowItem(item)
        #expect(model.providerSources([hit],mode:.online,share:false) == [hit])
        #expect(model.providerSources([hit],mode:.local,share:false) == [hit])
        let disk = try String(contentsOf:files.archive.url,encoding:.utf8)
        #expect(!disk.contains("SessionOnlyMarker") && !disk.contains("DeliveryAnchor"))
        let id = try #require(model.prefs.selected)
        model.pin(files.other)
        #expect(model.allContext.isEmpty && model.sharedItems.isEmpty)
        model.select(id)
        #expect(model.allContext == [item])
        model.removeItem(item)
        #expect(model.allContext.isEmpty)
    }

    @Test @MainActor func followupRespectsNewExclusion() async throws {
        let files = try Demo()
        defer { files.remove() }
        let requests = GuidanceIntegrationTests.Requests()
        let app = Assistant(archive:files.archive,calls:ProviderCalls(
            analyze:{ _,prompt,_,_ in await requests.append("local",prompt) },
            agent:{ _,_,_,_,_,_ in Issue.record("Unexpected agent"); return "" }))
        app.pin(files.project)
        app.setMode(.local)
        app.editProject { $0.sources.semantic = false }
        let source = try files.write("doc/Demo.md","InitialIdentifier should be available")
        app.send("InitialIdentifier")
        await app.ask?.value
        app.send("UnrelatedNewWord")
        await app.ask?.value
        let reply = try #require(app.messages.last)
        let physical = try ContextItem.file(source).location
        #expect(reply.inheritedPaths == Set([physical]))
        #expect(app.canReuse(reply))
        _ = try files.write(".gitignore","/doc/\n")
        app.draft(reply.text,sources:reply.hits,inherited:reply.inheritedPaths)
        #expect(app.editor == nil)
        #expect(!app.canReuse(reply))
        #expect(app.threadText.isEmpty)
        #expect(!app.messages.contains { $0.id == reply.id })
        app.send("AnotherNewWord")
        await app.ask?.value
        let last = try #require(await requests.calls.last)
        #expect(!last.1.contains("Only synthetic data"))
        #expect(!last.1.contains("InitialIdentifier"))
    }

    @Test @MainActor func changedIgnoreRulesRemoveContentAndDraftAccess() async throws {
        let files = try Demo()
        defer { files.remove() }
        let app = Assistant(archive:files.archive)
        app.pin(files.project)
        app.setMode(.local)
        _ = try files.write("src/lib/first.swift","func StoredLookup() {}")
        _ = try files.write("src/lib/second.swift","func StoredLookup() {}")
        _ = try files.write("src/lib/node_modules/demo/extra.js","const StoredLookup = false")
        _ = try files.write("package.json","{\"name\":\"LocalManifestExample\"}")
        _ = try files.write(".gitignore","**/second.swift\n")
        app.send("StoredLookup",searchOnly:true)
        await app.ask?.value
        let original = try #require(app.messages.last?.hits.first)
        #expect(original.title.hasSuffix("first.swift"))
        #expect(app.messages.last?.hits.count == 1)
        app.draft(original.detail,sources:[original])
        let before = try #require(app.editor)
        _ = try files.write("src/.gitignore","lib/*.swift\n!lib/second.swift\n")
        app.send("StoredLookup",searchOnly:true)
        await app.ask?.value
        #expect(app.messages.last?.hits.first?.title.hasSuffix("second.swift") == true)
        #expect(!app.messages.contains { $0.hits.contains(original) })
        #expect(!app.storeDraft(before))
        app.send("LocalManifestExample",searchOnly:true)
        await app.ask?.value
        #expect(app.messages.last?.hits.first?.title == "package.json")
        _ = try files.write(".gitignore","*.json\n")
        app.send("LocalManifestExample",searchOnly:true)
        await app.ask?.value
        #expect(app.messages.last?.hits.isEmpty == true)
    }
}
