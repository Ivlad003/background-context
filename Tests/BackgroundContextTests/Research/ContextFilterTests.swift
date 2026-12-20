import Foundation
import Testing
@testable import BackgroundContext

private struct FilterFixture {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("filter-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
    @discardableResult func file(_ name: String, _ text: String = "fixture") throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
    func git(_ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
                         "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0"]
        p.currentDirectoryURL = root
        p.arguments = ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"] + arguments
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }
}

@Suite("Project context policy")
struct ContextFilterTests {
    @Test func nestedRulesWithoutRepositoryAndFreshUpdates() throws {
        let f = try FilterFixture()
        defer { f.clean() }
        try f.file(".gitignore", "*.md\n!keep.md\n/private-docs/\n/src/*.txt\n")
        try f.file("src/.gitignore", "!published.md\nkeep.md\n")
        let ignored = try f.file("src/note.md"), negated = try f.file("src/published.md")
        let nested = try f.file("src/keep.md"), anchored = try f.file("src/root.txt")
        let deep = try f.file("src/lib/deep.txt"), top = try f.file("keep.md")
        let folder = f.root.appendingPathComponent("src")
        let candidates = [ignored, negated, nested, anchored, deep, top, folder]
        #expect(ContextFilter.allowed(candidates, root: f.root) == Set([top.path, negated.path, deep.path, folder.path]))
        #expect(ContextFilter.allowed(candidates, root: folder) == Set([negated.path, deep.path, folder.path]))
        try f.file("src/.gitignore", "published.md\n")
        #expect(ContextFilter.allowed([negated], root: folder).isEmpty)
        try f.file(".gitignore", "/private-docs/\n")
        #expect(ContextFilter.allowed([ignored], root: folder) == [ignored.path])
        let denied = try f.file("private-docs/expose.md")
        try f.file("private-docs/.gitignore", "!expose.md\n")
        let directory = denied.deletingLastPathComponent()
        #expect(ContextFilter.allowed([directory, denied], root: directory).isEmpty)
    }

    @Test func noRepositoryConfigAndTrackedFilesStillExcluded() throws {
        let f = try FilterFixture()
        defer { f.clean() }
        try f.git(["init", "--quiet", "--template="])
        let kept = try f.file("doc/public.md"), tracked = try f.file("doc/tracked.md")
        try f.git(["add", "--", "doc/tracked.md"])
        let index = f.root.appendingPathComponent(".git/index")
        let before = try Data(contentsOf: index)
        try f.file(".gitignore", "/doc/tracked.md\n")
        // The malformed fixture config would be fatal to an ordinary in-repo Git command.
        try f.file(".git/config", "[invalid\n")
        #expect(ContextFilter.allowed([kept, tracked], root: kept.deletingLastPathComponent()) == [kept.path])
        let after = try Data(contentsOf: index)
        #expect(before == after)
    }

    @Test func dependenciesEvenInSeparatelySelectedNestedRepository() throws {
        let f = try FilterFixture()
        defer { f.clean() }
        let good = try [f.file("src/lib/tool.swift"), f.file("package.json"), f.file("docs/intro.md")]
        let dependencies = ["node_modules", ".pnpm", ".yarn/cache", "vendor", ".venv", "site-packages",
                            "Pods", ".build", "target", "dist", "build", "cache", "DerivedData", "__pycache__"]
        for dependency in dependencies {
            let nested = try f.file("src/\(dependency)/sub/lib/index.js")
            try f.file("src/\(dependency)/sub/.git", "gitdir: not-used")
            let selected = nested.deletingLastPathComponent()
            #expect(ContextFilter.allowed([nested, selected], root: selected).isEmpty)
        }
        #expect(ContextFilter.allowed(good, root: f.root) == Set(good.map(\.path)))
    }

    @Test func hardExclusionsWinOverNegationsAndAliasEscapes() throws {
        let f = try FilterFixture()
        defer { f.clean() }
        try f.file(".gitignore", "!*\n")
        let fm = FileManager.default
        let sample = try f.file("sample.txt"), link = f.root.appendingPathComponent("link.txt")
        let hard = f.root.appendingPathComponent("hard.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: sample)
        try fm.linkItem(at: sample, to: hard)
        let doc = try f.file("data/README.md")
        let dirLink = f.root.appendingPathComponent("folder")
        try fm.createSymbolicLink(at: dirLink, withDestinationURL: doc.deletingLastPathComponent())
        let names = [".env", "my-password.txt", "id_rsa", "cert.pem", "credentials.json", "keys/a.md"]
        var denied = try names.map { try f.file($0) }
        denied += [link, hard, sample, dirLink, dirLink.appendingPathComponent("README.md")]
        #expect(ContextFilter.allowed(denied, root: f.root).isEmpty)
        try fm.createSymbolicLink(at: f.root.appendingPathComponent("data/.gitignore"), withDestinationURL: sample)
        #expect(ContextFilter.allowed([doc], root: f.root).isEmpty)
    }

    @Test func literalNamesWithWhitespaceNewlinesAndMagicCharacters() throws {
        let f = try FilterFixture()
        defer { f.clean() }
        try f.file(".gitignore", "skip*.txt\n:colon.txt\n\\!bang.md\n")
        let kept = try [f.file("team notes.md"), f.file("рядок\nдва.md"), f.file("name with trailing space ")]
        let hidden = try [f.file("skip\nnotes.txt"), f.file(":colon.txt"), f.file("!bang.md")]
        #expect(ContextFilter.allowed(kept + hidden, root: f.root) == Set(kept.map(\.path)))
    }
}
