import Foundation
import Testing
@testable import BackgroundContext

@Suite("Project chooser and conversation folders")
@MainActor
struct ProjectSelectionTests {
    @Test func chooseSwitchAndRestore() throws {
        let fixture = try ReleaseTests.Demo()
        defer { fixture.remove() }
        let model = Assistant(archive:fixture.archive)
        model.setMode(.local)
        model.configuration = .project
        model.acceptSelection([fixture.project],for:.project)
        let first = try #require(model.project)
        #expect(first.name == "Example" && model.configuration == .project)
        model.projectBinding(\.sources.code,fallback:true).wrappedValue = false
        model.projectBinding(\.sources.documents,fallback:true).wrappedValue = false
        let other = fixture.other.appending(path:"Другий проєкт")
        try FileManager.default.createDirectory(at:other,withIntermediateDirectories:true)
        model.acceptSelection([other],for:.project)
        #expect(model.project?.name == "Другий проєкт" && model.configuration == .project)
        #expect(model.project?.sources.code == true && model.project?.sources.documents == true)
        model.requestProject(first.url)
        model.requestProject(first.url)
        let restored = try fixture.archive.read()
        #expect(restored.current?.id == first.id && restored.projects.count == 2)
        #expect(restored.current?.sources.code == false && restored.current?.sources.documents == false)
    }

    @Test func sessionFolderDuringListeningAndExplicitSwitch() async throws {
        let fixture = try ReleaseTests.Demo()
        defer { fixture.remove() }
        _ = try fixture.write("Local.md","Temporary test material")
        let model = Assistant(archive:fixture.archive)
        model.setMode(.local)
        model.listening = true
        model.input = "Unsaved"
        model.acceptSelection([fixture.project],for:.attachment)
        await model.loadingTask?.value
        #expect(model.project == nil && model.conversationItems.first?.kind == .folder)
        #expect(model.active && model.sourceWait != nil && model.input == "Unsaved")
        model.requestProject(fixture.other)
        #expect(model.pendingProject != nil && model.project == nil && model.active)
        model.pendingProject = nil
        #expect(model.input == "Unsaved" && model.active)
        model.requestProject(fixture.other)
        let change = try #require(model.pendingProject)
        model.confirmProject(change)
        #expect(!model.active && model.input.isEmpty && model.conversationItems.isEmpty)
        #expect(model.project?.name == "Other")
        model.clearSession()
        model.requestProject(fixture.project)
        model.confirmProject(change)
        #expect(model.project?.name == "Example")
    }
    @Test func unavailableAndInvalidFolders() throws {
        let fixture = try ReleaseTests.Demo()
        defer { fixture.remove() }
        let model = Assistant(archive:fixture.archive)
        let file = try fixture.write("Spec.md","Sample")
        model.requestProject(file)
        #expect(model.project == nil && !model.notice.isEmpty)
        model.networkAction = true
        model.requestProject(fixture.project)
        #expect(model.project == nil && model.notice == model.projectWait)
        model.networkAction = false
        model.executing = UUID()
        model.acceptSelection([fixture.project],for:.project)
        #expect(model.project == nil && model.notice == model.projectWait)
        model.executing = nil
        model.requestProject(fixture.project)
        #expect(model.project?.name == "Example")
    }
    @Test func fixtureCannotBecomeLiveOnReopen() throws {
        let fixture = try ReleaseTests.Demo()
        defer { fixture.remove() }
        let id = "app.background-context.folderfixture"
        #expect(LaunchPolicy.resolve(id:id,executable:"BCFixture",arguments:[]) == .refuse)
        #expect(LaunchPolicy.resolve(id:id,executable:"BackgroundContext",arguments:[]) == .refuse)
        #expect(LaunchPolicy.resolve(id:nil,executable:"BCFixture",arguments:[]) == .refuse)
        #expect(LaunchPolicy.resolve(id:id,executable:"BCFixture",arguments:["--interface-check"]) == .interfaceCheck)
        #expect(LaunchPolicy.resolve(id:"app.background-context.mac",executable:"BackgroundContext",arguments:[]) == .normal)
        let isolated = InterfaceCheck.syntheticModel(directory:fixture.archive.directory)
        isolated.start(approvedOutput:true)
        isolated.address()
        #expect(!isolated.active && isolated.startAudio == nil)
    }
}
