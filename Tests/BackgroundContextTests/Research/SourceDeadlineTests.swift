import Foundation
import Testing
@testable import BackgroundContext

/// Simulate a third-party reader which ignores cancellation. The fallback only
/// prevents a regression from hanging the test suite indefinitely.
private actor BlockedSources {
    private var seen = Set<String>()
    private var waiters = [CheckedContinuation<Void, Never>]()
    private(set) var startedAt: ContinuousClock.Instant?
    private(set) var finished = 0
    var waiting: Int { waiters.count }

    func firstCall(_ name: String) async -> Bool {
        guard seen.insert(name).inserted else { return false }
        if startedAt == nil { startedAt = .now }
        let fallback = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            release()
        }
        await withCheckedContinuation { waiters.append($0) }
        fallback.cancel()
        finished += 1
        return true
    }

    func release() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

struct SourceDeadlineTests {
    @Test func oneDeadlineKeepsLocalAndFastResultsAndDiscardsLateReplies() async throws {
        let files = try ReleaseTests.Demo()
        defer { files.remove() }
        _ = try files.write("Release.md", "PR #742 fixes TEST-567 in the demo.")
        let blocked = BlockedSources()
        let engine = ResearchEngine(snapshot: { _, _, _ in
            let old = await blocked.firstCall("snapshot")
            return [SourceHit(title: old ? "Late snapshot" : "Fresh snapshot", detail: "TEST-567",
                              location: "https://example.invalid/wiki", score: 0.99)]
        }, fetch: { request in
            switch request {
            case .github:
                return [SourceHit(title: "Fast GitHub", detail: "PR #742",
                                  location: "https://example.invalid/pr", score: 0.99)]
            case .jira:
                let old = await blocked.firstCall("jira")
                return [SourceHit(title: old ? "Late Jira" : "Fresh Jira", detail: "TEST-567",
                                  location: "https://example.invalid/jira", score: 0.99)]
            default:
                Issue.record("Unexpected source")
                return []
            }
        })
        var settings = ResearchSettings()
        settings.semantic = false
        settings.web = false
        settings.github = true
        settings.repository = "example/demo"
        settings.jira = true
        settings.snapshot = true
        let question = "PR #742 TEST-567"
        let first = await engine.search(question, root: files.project, settings: settings, mode: .online)
        let end = ContinuousClock.now
        let start = try #require(await blocked.startedAt)
        #expect(start.duration(to: end) < .seconds(3))
        #expect(await blocked.waiting == 2)
        #expect(Set(first.map(\.title)) == ["Release.md", "Fast GitHub"])
        let notices = await engine.notices
        #expect(notices.contains { $0.contains("час очікування") && $0.contains("Jira") })
        #expect(notices.contains { $0.contains("час очікування") && $0.contains("Confluence") })

        await blocked.release()
        for _ in 0..<100 where await blocked.finished != 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await blocked.finished == 2)
        let retry = await engine.search(question, root: files.project, settings: settings, mode: .online)
        #expect(Set(retry.map(\.title)) == ["Release.md", "Fast GitHub", "Fresh snapshot", "Fresh Jira"])
        #expect(retry.first { $0.title == "Fresh snapshot" }?.displayOnly == true)
        #expect(await !engine.notices.contains { $0.contains("час очікування") })
    }

    @Test func switchingToOfflineDiscardsAnUncooperativeWebResponse() async throws {
        let files = try ReleaseTests.Demo()
        defer { files.remove() }
        let blocked = BlockedSources()
        let engine = ResearchEngine { request in
            #expect(request == .web(.cors))
            let old = await blocked.firstCall("web")
            return [SourceHit(title: old ? "Old session" : "New session", detail: "CORS",
                              location: "https://example.invalid/docs", score: 0.95)]
        }
        let settings = ResearchSettings(code: false, documents: false)
        let first = Task { await engine.search("CORS", root: files.project, settings: settings, mode: .online) }
        for _ in 0..<100 where await blocked.waiting == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await blocked.waiting == 1)
        let local = await engine.search("CORS", root: files.other, settings: settings, mode: .local)
        #expect(local.isEmpty)
        #expect(await first.value.isEmpty)
        #expect(await blocked.waiting == 1)
        #expect(await engine.notices.isEmpty)
        await blocked.release()
        for _ in 0..<100 where await blocked.finished == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await blocked.finished == 1)
        let next = await engine.search("CORS", root: files.other, settings: settings, mode: .online)
        #expect(next.map(\.title) == ["New session"])
        #expect(await engine.notices.isEmpty)
    }
}
