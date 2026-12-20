import Foundation
import SQLite3
import Testing
@testable import BackgroundContext

#if DEBUG
private struct SyntheticSFCC {
    let dir: URL
    let file: URL
    let now: Date
    private enum Problem: Error { case sqlite }

    init(age: TimeInterval = 20, ready: Bool = true, scope: String = "DEMO", space: String = "12345",
         status: String = "current", indexed: Int = 5, ref: String = "31001") throws {
        let manager = FileManager.default
        dir = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        file = dir.appending(path: "current.sqlite")
        try manager.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        now = Date().addingTimeInterval(3)
        let completed = iso.string(from: now.addingTimeInterval(-age))
        let started = iso.string(from: now.addingTimeInterval(-age - 10))
        var handle: OpaquePointer?
        guard sqlite3_open(file.path, &handle) == SQLITE_OK, let handle else { throw Problem.sqlite }
        defer { sqlite3_close(handle) }
        let sql = """
        CREATE TABLE info(value TEXT NOT NULL);
        CREATE TABLE records(kind TEXT,id TEXT,source TEXT,parent TEXT,state TEXT,updated TEXT,title TEXT,raw TEXT NOT NULL,UNIQUE(kind,id));
        CREATE VIRTUAL TABLE search USING fts5(ref,title,body);
        INSERT INTO info VALUES('{"scope":"\(scope)","started":"\(started)","completed":"\(completed)","ready":\(ready),"counts":{"pages":3,"jira":1},"indexed":\(indexed)}');
        INSERT INTO records VALUES
          ('page','31001','',NULL,'','2025-03-17T00:00:00Z','Cobalt Widget','{"id":"31001","spaceId":"\(space)","status":"\(status)","private":"not-indexed"}'),
          ('page','31002','',NULL,'','','How to paint','{"id":"31002","spaceId":12345,"status":"current"}'),
          ('issue','DEMO-1','',NULL,'','','Hidden Jira','{}'),
          ('footer','70010','31001',NULL,'','','','{}'),
          ('page','31004','',NULL,'','','Restricted','{"id":"31004","spaceId":"12345","status":"current"}');
        INSERT INTO search(rowid,ref,title,body) VALUES
          (1,'\(ref) ','Cobalt Widget','Collect a Cobalt Widget near the lighthouse.'),
          (2,'31002 ','How to paint','A cobalt widget under the bridge.'),
          (3,'DEMO-1 ','Hidden Jira','Cobalt Widget private Jira text.'),
          (4,'70010 31001','','Cobalt Widget private comment.'),
          (5,'31004 ','Restricted','Cobalt Widget authorization test marker.');
        """
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Problem.sqlite }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func close() { try? FileManager.default.removeItem(at: dir) }
    func search(_ text: String = "Cobalt Widget") throws -> [SourceHit] {
        try SFCCSnapshot.testSearch(text, fixture: file, now: now)
    }
}
#endif

struct SFCCSnapshotTests {
    @Test func isolatedSnapshotConfiguration() {
        let config = ["BC_SFCC_ROOT": "/tmp/example", "BC_CONFLUENCE_SITE": "example",
                      "BC_CONFLUENCE_SPACE": "DEMO", "BC_CONFLUENCE_SPACE_ID": "12345"]
        #expect(SFCCSnapshot.Profile(config)?.site == "example")
        #expect(SFCCSnapshot.Profile([:]) == nil)
        for (field, value) in [("BC_SFCC_ROOT", "/"), ("BC_CONFLUENCE_SITE", "name.org/path"),
                               ("BC_CONFLUENCE_SPACE", "../"), ("BC_CONFLUENCE_SPACE_ID", "-1")] {
            var changed = config
            changed[field] = value
            #expect(SFCCSnapshot.Profile(changed) == nil)
        }
    }

    @Test func permissionAndProjectAreMandatoryBeforeOpeningAnything() async {
        let other = URL(fileURLWithPath: "/tmp/missing/example-store")
        #expect(!SFCCSnapshot.accepts(other))
        await #expect(throws: SFCCSnapshot.Failure.denied) {
            _ = try await SFCCSnapshot.search("synthetic", root: other, permitted: true)
        }
        await #expect(throws: SFCCSnapshot.Failure.denied) {
            _ = try await SFCCSnapshot.search("synthetic", root: other, permitted: false)
        }
    }

    #if DEBUG
    @Test func indexedTitleAndBodyWithDatesAndCanonicalLinks() throws {
        let f = try SyntheticSFCC()
        defer { f.close() }
        let original = try Data(contentsOf: f.file)
        let hits = try f.search("покажи Cobalt Widget")
        #expect(hits.count == 2)
        let first = try #require(hits.first)
        #expect(first.title.contains("Confluence · копія "))
        #expect(first.title.contains("UTC · Cobalt Widget"))
        #expect(first.detail.contains("2025-03-17"))
        #expect(first.detail.contains("lighthouse"))
        #expect(first.score > hits.last!.score)
        #expect(first.location == "https://example.atlassian.net/wiki/spaces/DEMO/pages/31001")
        #expect(try f.search("lighthouse").count == 1)
        #expect(try f.search("not-indexed").isEmpty)
        #expect(try f.search("автомобіль").isEmpty)
        #expect(try Data(contentsOf: f.file) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.dir.path) == ["current.sqlite"])
    }

    @Test func noPermissionFallbackOnLiveAddressesOrSecrets() throws {
        let f = try SyntheticSFCC()
        defer { f.close() }
        for q in ["Confluence page 31001 Cobalt Widget", "/wiki/spaces/DEMO/pages/31001 Cobalt Widget",
                  "authorization Cobalt Widget", "token=synthetic Cobalt Widget", "+++"] {
            #expect(try f.search(q).isEmpty)
        }
        #expect(try f.search(#"lighthouse" OR "!!!"#).count == 1)
    }

    @Test func invalidOrMismatchedPublicationFailsClosed() throws {
        for fixture in try [SyntheticSFCC(ready: false), SyntheticSFCC(scope: "WRONG"),
                            SyntheticSFCC(space: "123"), SyntheticSFCC(status: "archived"),
                            SyntheticSFCC(indexed: 7), SyntheticSFCC(ref: "999")] {
            defer { fixture.close() }
            #expect(throws: SFCCSnapshot.Failure.invalid) { try fixture.search() }
        }
    }

    @Test func expiredOrFutureSnapshotRejectedEvenWithNewFileTimestamp() throws {
        for age in [Double(SFCCSnapshot.maxAgeHours * 3600 + 1), -120.0] {
            let f = try SyntheticSFCC(age: age)
            defer { f.close() }
            #expect(throws: SFCCSnapshot.Failure.expired) { try f.search() }
        }
    }

    @Test func nonPrivateSymlinkOrLiveJournalRejected() throws {
        let f = try SyntheticSFCC()
        defer { f.close() }
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.file.path)
        #expect(throws: SFCCSnapshot.Failure.unsafe) { try f.search() }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.file.path)
        let journal = f.dir.appending(path: "current.sqlite-wal")
        try Data().write(to: journal)
        #expect(throws: SFCCSnapshot.Failure.unsafe) { try f.search() }
        try fm.removeItem(at: journal)
        let renamed = f.dir.appending(path: "data")
        try fm.moveItem(at: f.file, to: renamed)
        try fm.createSymbolicLink(at: f.file, withDestinationURL: renamed)
        #expect(throws: SFCCSnapshot.Failure.unsafe) { try f.search() }
    }
    #endif
}
