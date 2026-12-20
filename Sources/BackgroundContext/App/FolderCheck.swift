import AppKit
import SwiftUI

extension InterfaceCheck {
    func checkFolders(panel:FloatingPanel,host:NSHostingView<PanelView>,model:Assistant,base:URL,
                      capture:(String) async throws -> Void) async throws {
        setbuf(stdout,nil)
        let other = model.archive.directory.appending(path:"Другий проєкт")
        try FileManager.default.createDirectory(at:other,withIntermediateDirectories:true)
        try "Test folder contents".write(to:base.appending(path:"Guide.md"),atomically:true,encoding:.utf8)
        try "A demo folder".write(to:other.appending(path:"Readme.md"),atomically:true,encoding:.utf8)
        model.clearSession()
        model.prefs.projects = []
        model.prefs.selected = nil
        model.configuration = .project
        model.checkFrames = [:]
        var chooser:NSOpenPanel?
        var kind:FolderPurpose?
        var target = base
        model.testPicker = { panel,purpose in
            panel.directoryURL = target
            chooser = panel
            kind = purpose
        }
        defer { model.checkFrames = nil; model.testPicker = nil }
        func press(_ label:String) throws { try clickButton(label,panel:panel,host:host,model:model) }
        func checkSheet(_ purpose:FolderPurpose) async throws {
            for _ in 0..<70 {
                if let chooser,chooser.isVisible,chooser.isKeyWindow { break }
                try await Task.sleep(for:.milliseconds(50))
            }
            guard let sheet = chooser else { throw UIError("Folder button did not open a chooser") }
            print("Folder sheet \(purpose): visible=\(sheet.isVisible), key=\(sheet.isKeyWindow), attached=\(sheet.sheetParent === panel), folder=\(sheet.canChooseDirectories), level=\(sheet.level.rawValue)")
            guard kind == purpose, sheet.canChooseDirectories, !sheet.canChooseFiles, sheet.isVisible,
                  sheet.sheetParent === panel, sheet.isKeyWindow, !sheet.resolvesAliases,
                  sheet.allowsMultipleSelection == (purpose != .project) else {
                sheet.cancel(nil)
                throw UIError("Unexpected folder dialog")
            }
            try await Task.sleep(for:.milliseconds(240))
            if CommandLine.arguments.contains("--interactive-fixture") {
                for _ in 0..<600 {
                    if !model.pickingFiles { break }
                    try await Task.sleep(for:.milliseconds(250))
                }
            }
            if model.pickingFiles { sheet.cancel(nil) }
            for _ in 0..<50 {
                if !model.pickingFiles { break }
                try await Task.sleep(for:.milliseconds(50))
            }
            guard !model.pickingFiles else { throw UIError("Folder sheet still open") }
            chooser = nil
            let native = purpose == .project ? model.project?.name == target.lastPathComponent : model.loadingFiles || !model.conversationItems.isEmpty
            print("Folder \(purpose) · \(native ? "selection via macOS" : "cancelled chooser")")
            if !native {
                print("Selection received: pending=\(model.pendingProject != nil) active=\(model.active) notice=\(model.notice)")
                guard !CommandLine.arguments.contains("--interactive-fixture") else { throw UIError("Selection not confirmed") }
                model.acceptSelection([target],for:purpose)
            }
            try await Task.sleep(for:.milliseconds(260))
        }
        try await capture("project-empty")
        try press("project-folder")
        try await checkSheet(.project)
        guard model.project?.name == base.lastPathComponent, model.configuration == .project else {
            throw UIError("Did not stay in project settings")
        }
        try await capture("project-pinned")
        try press("source-code")
        try await Task.sleep(for:.milliseconds(160))
        try press("source-docs")
        try await Task.sleep(for:.milliseconds(160))
        guard model.project?.sources.code == false, model.project?.sources.documents == false else {
            throw UIError("Source toggles did not change")
        }
        let restored = try model.archive.read()
        guard restored.current?.sources.code == false, restored.current?.sources.documents == false else {
            throw UIError("Source settings not saved")
        }
        model.listening = true
        try await capture("project-listening")
        try press("source-code")
        guard model.listening, model.project?.sources.code == false,model.sourceWait != nil else {
            throw UIError("Recording interrupted on source change")
        }
        model.stop()
        try await Task.sleep(for:.milliseconds(300))
        target = other
        try press("project-folder")
        try await checkSheet(.project)
        guard model.project?.name == other.lastPathComponent, model.project?.sources.code == true,
              model.prefs.projects.count == 2 else { throw UIError("Switch project") }
        model.configuration = nil
        model.listening = true
        target = base
        model.chooseContext(folder:true)
        try await checkSheet(.attachment)
        await model.loadingTask?.value
        guard model.conversationItems.first?.kind == .folder, model.project?.name == other.lastPathComponent,
              model.listening, model.project?.pinnedContext?.isEmpty != false else { throw UIError("Attachment isolation") }
        model.stop()
        print("Folders PASS: sheet on empty and selected project, toggles, saved profile, source lock, session folder while listening")
    }
}
