import Foundation
import Testing
import CoreGraphics
import CoreText
@testable import BackgroundContext

struct ContextFilesTests {
    private struct Fixture {
        let root: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
        @discardableResult func write(_ name: String, _ value: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url)
            return url
        }
        func pdf(_ name: String, text: String?) throws -> URL {
            let url = root.appendingPathComponent(name)
            var bounds = CGRect(x: 0, y: 0, width: 400, height: 250)
            let context = try #require(CGContext(url as CFURL, mediaBox: &bounds, nil))
            context.beginPDFPage(nil)
            if let text {
                let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
                let string = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
                context.textPosition = CGPoint(x: 25, y: 100)
                CTLineDraw(CTLineCreateWithAttributedString(string), context)
            }
            context.endPDFPage()
            context.closePDF()
            return url
        }
    }

    @Test func fileReferencesAreContentFreeAndRefreshAfterReplacement() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let url = try f.write("Spec.md", "# Pricing\nNewCheckoutEngine uses deferred billing.")
        let item = try ContextItem.file(url)
        let data = try JSONEncoder().encode(item)
        #expect(!String(decoding: data, as: UTF8.self).contains("NewCheckoutEngine"))
        let pinned = try JSONDecoder().decode(ContextItem.self, from: data)
        #expect(item == pinned)
        #expect(pinned.kind == .file)
        let reader = AttachmentReader()
        let first = await reader.search("NewCheckoutEngine", items: [pinned])
        #expect(first.first?.contextID == item.id)
        #expect(first.first?.line == 2)
        #expect(first.first?.detail.contains("deferred billing") == true)
        try Data("ReplacementWorkflow now controls billing.".utf8).write(to: url, options: .atomic)
        #expect(await reader.search("NewCheckoutEngine", items: [pinned]).isEmpty)
        #expect(await reader.search("ReplacementWorkflow", items: [pinned]).count == 1)
        try FileManager.default.removeItem(at: url)
        #expect(await reader.search("ReplacementWorkflow", items: [pinned]).isEmpty)
        #expect(await !reader.notices.isEmpty)
        await reader.reset()
        #expect(await reader.notices.isEmpty)
    }

    @Test func folderIsBoundedAndRejectsSymlinksHardLinksAndSensitiveFiles() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let fm = FileManager.default
        let outside = try f.write("outside.txt", "HiddenMarker")
        let inside = try f.write("docs/nested/guide.markdown", "UsefulMarker complete summary.")
        let folder = f.root.appendingPathComponent("docs", isDirectory: true)
        let symbolic = folder.appendingPathComponent("sym.md"), hard = folder.appendingPathComponent("hard.txt")
        try fm.createSymbolicLink(at: symbolic, withDestinationURL: outside)
        try fm.linkItem(at: outside, to: hard)
        try f.write("docs/.hidden.md", "HiddenMarker")
        try f.write("docs/node_modules/Wrong.md", "HiddenMarker")
        try f.write("docs/unsafe.txt", "password: HiddenMarker")
        try f.write("docs/no.json", "HiddenMarker")
        for url in [symbolic, hard, outside, f.root.appendingPathComponent("docs/unsafe.txt")] {
            #expect(throws: (any Error).self) { try ContextItem.file(url) }
        }
        let item = try ContextItem.file(folder)
        #expect(item.kind == .folder)
        let reader = AttachmentReader()
        #expect(await reader.search("HiddenMarker", items: [item]).isEmpty)
        let hits = await reader.search("UsefulMarker", items: [item])
        #expect(hits.count == 1)
        #expect(hits.first?.contextID == item.id)
        #expect(hits.first?.location.hasSuffix("nested/guide.markdown") == true)
        try fm.removeItem(at: inside)
        try fm.createSymbolicLink(at: inside, withDestinationURL: outside)
        #expect(await reader.search("UsefulMarker", items: [item]).isEmpty)
    }

    @Test func updatedIgnoreRulesExcludePinnedFilesAndSubfoldersBeforeCacheReads() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try FileManager.default.createDirectory(at: f.root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let inside = try f.write("docs/nested/summary.md", "OnlyInProject published.")
        try f.write("docs/package.json", #"{"name":"ManifestExample"}"#)
        let nested = inside.deletingLastPathComponent()
        let pinnedFile = try ContextItem.file(inside)
        let pinnedFolder = try ContextItem.file(nested)
        let docs = try ContextItem.file(nested.deletingLastPathComponent())
        let reader = AttachmentReader()
        #expect(await reader.search("OnlyInProject", items: [pinnedFile]).count == 1)
        #expect(await reader.search("OnlyInProject", items: [pinnedFolder]).count == 1)
        #expect(await reader.search("ManifestExample", items: [docs]).count == 1)
        try f.write(".gitignore", "docs/nested/\n")
        for item in [pinnedFile, pinnedFolder, docs] {
            #expect(await reader.search("OnlyInProject", items: [item]).isEmpty)
        }
        #expect(throws: (any Error).self) { try ContextItem.file(inside) }
        #expect(throws: (any Error).self) { try ContextItem.file(nested) }
        try f.write(".gitignore", "docs/package.json\n")
        #expect(await reader.search("ManifestExample", items: [docs]).isEmpty)
        #expect(await reader.search("OnlyInProject", items: [pinnedFile]).count == 1)
    }

    @Test func linksAreOfflineReferencesOnlyAndPastedTextStaysInMemory() async throws {
        let link = try ContextItem.link("https://example.invalid/reference")
        let text = try ContextItem.text("Внутрішній план запуску на завтра.")
        let reader = AttachmentReader()
        let hits = await reader.search("Підсумуй вкладення", items: [link, text])
        #expect(hits.contains { $0.location == link.location && $0.contextID == link.id && $0.detail.contains("не завантажувався") })
        #expect(hits.contains { $0.location.isEmpty && $0.contextID == text.id && $0.detail.contains("план запуску") })
        let encoded = try JSONEncoder().encode(text)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("план запуску"))
        let restored = try JSONDecoder().decode(ContextItem.self, from: encoded)
        #expect(await reader.search("план запуску", items: [restored]).isEmpty)
        #expect(await reader.search("план запуску", items: []).isEmpty)
        for url in ["file:///etc/passwd","http://example.invalid","https://127.0.0.1/x", "https://x:y@example.invalid",
                    "https://example.invalid/?token=abc","https://example.invalid/%3Fpassword"] {
            #expect(throws: (any Error).self) { try ContextItem.link(url) }
        }
    }

    @Test func extractsRealPDFTextLayerAndRejectsBlankPages() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let pdf = try f.pdf("Example.pdf", text: "SyntheticInvoice applies at checkout")
        let item = try ContextItem.file(pdf)
        let reader = AttachmentReader()
        let hits = await reader.search("SyntheticInvoice", items: [item])
        #expect(hits.first?.detail.contains("SyntheticInvoice") == true)
        #expect(hits.first?.title.contains("с. 1") == true)
        #expect(hits.first?.contextID == item.id)
        let blank = try f.pdf("Blank.pdf", text: nil)
        #expect(throws: (any Error).self) { try ContextItem.file(blank) }
    }

    @Test func emptyLargeBinaryAndCredentialInputsAreRejectedAtAttachTime() throws {
        let f = try Fixture()
        defer { f.remove() }
        #expect(throws: (any Error).self) { try ContextItem.file(f.root) }
        for text in [" ", "password: example", "first\0second", String(repeating: "a", count: 65537)] {
            #expect(throws: (any Error).self) { try ContextItem.text(text) }
        }
        let huge = String(repeating: "abc ", count: 140_000)
        for (name, body) in [("blank.txt", "\n  "), ("binary.md", "\0null"), ("large.md", huge), ("data.js", "code")] {
            let url = try f.write(name, body)
            #expect(throws: (any Error).self) { try ContextItem.file(url) }
        }
    }
}
