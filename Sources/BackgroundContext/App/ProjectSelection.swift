import AppKit
import SwiftUI

enum FolderPurpose {
    case project, attachment, document
    var title: String {
        switch self {
        case .project: return "Закріпити папку проєкту"
        case .attachment: return "Додати папку до розмови"
        case .document: return "Додати документ до розмови"
        }
    }
}

struct PendingProject: Identifiable {
    let id = UUID()
    let url: URL
    let session: UUID
}

extension Assistant {
    var projectWait: String? {
        if meetingReview != nil { return "Збережіть або видаліть огляд зустрічі перед переходом." }
        if executing != nil { return "Зміна проєкту доступна після завершення задачі." }
        if networkAction { return "Дочекайтеся завершення перевірки підключення." }
        if busy { return "Дочекайтеся відповіді або зупиніть запит у чаті." }
        if loadingFiles { return "Зачекайте, поки додадуться вкладення." }
        if pickingFiles { return "Завершіть вибір у вікні macOS." }
        return nil
    }
    var sourceWait: String? {
        if let projectWait { return projectWait }
        if active { return "Щоб змінити джерела, спершу зупиніть слухання кнопкою ■ вгорі." }
        if editor != nil || !input.isEmpty { return "Перед зміною джерел збережіть чернетку задачі або завершіть введення в чаті." }
        return nil
    }
    func requestProject(_ url: URL) {
        if let projectWait { notice = projectWait; return }
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              let flags = try? url.resourceValues(forKeys:[.isAliasFileKey,.isSymbolicLinkKey,.isDirectoryKey]),
              flags.isDirectory == true, flags.isAliasFile != true, flags.isSymbolicLink != true,
              FileManager.default.isReadableFile(atPath:url.path) else {
            notice = "Виберіть доступну папку проєкту без псевдонімів. Перевірте доступ до папки в macOS."
            return
        }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        if project?.path == resolved.path {
            notice = "Цей проєкт уже закріплено. Змінити джерела можна в «Налаштування → Проєкт»."
            return
        }
        if active || windowSession != nil || !messages.isEmpty || !input.isEmpty || editor != nil || !conversationItems.isEmpty {
            pendingProject = PendingProject(url:resolved,session:session)
            return
        }
        pin(resolved)
    }
    func confirmProject(_ change: PendingProject) {
        pendingProject = nil
        guard change.session == session else { return }
        if let projectWait { notice = projectWait; return }
        guard change.url.resolvingSymlinksInPath().standardizedFileURL.path == change.url.path else {
            notice = "Шлях змінився. Виберіть папку ще раз."
            return
        }
        pin(change.url)
    }
    func presentPicker(_ purpose:FolderPurpose) {
        if let projectWait { notice = projectWait; return }
        guard pendingProject == nil, let window = ownerPanel, window.isVisible, window.layout == .full,
              window.attachedSheet == nil else { notice = "Поверніться до повної панелі й завершіть відкритий діалог."; return }
        let id = session
        pickingFiles = true
        // Dismiss the originating menu before presenting a sheet on the nonactivating window.
        DispatchQueue.main.async { [weak self,weak window] in
            guard let self else { return }
            guard let window, self.session == id, window.attachedSheet == nil else {
                self.pickingFiles = false
                return
            }
            let sheet = NSOpenPanel()
            sheet.title = purpose.title
            sheet.canChooseDirectories = purpose != .document
            sheet.canChooseFiles = purpose == .document
            sheet.canCreateDirectories = false
            sheet.allowsMultipleSelection = purpose != .project
            sheet.resolvesAliases = false
            sheet.prompt = purpose == .project ? "Закріпити" : "Додати до розмови"
            sheet.message = purpose == .project
                ? "Виберіть папку проєкту. Її шлях і налаштування джерел збережуться на цьому Mac."
                : "Матеріали додадуться лише до поточної розмови. Проєкт залишиться без змін."
            if let hook = self.testPicker {
                sheet.message = "Перевірка Background Context · тестові папки. Діалог закриється автоматично."
                hook(sheet,purpose)
            }
            if self.testPicker == nil || CommandLine.arguments.contains("--interactive-fixture") { NSApp.activate() }
            window.requestedFocus = true
            window.makeKeyAndOrderFront(nil)
            sheet.beginSheetModal(for:window) { [weak self] response in
                guard let self else { return }
                self.pickingFiles = false
                if self.testPicker != nil { print("Sheet accepted=\(response == .OK), session intact=\(self.session == id)") }
                guard response == .OK, self.session == id else { return }
                let selection = sheet.urls
                if self.testPicker != nil && !selection.allSatisfy({ $0.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(self.archive.directory.resolvingSymlinksInPath().standardizedFileURL.path + "/") }) {
                    self.notice = "Виберіть лише тестові матеріали."
                    return
                }
                self.acceptSelection(selection,for:purpose)
            }
        }
    }
    func acceptSelection(_ urls:[URL], for purpose:FolderPurpose) {
        guard let first = urls.first else { notice = "Не вибрано жодного джерела. Повторіть вибір."; return }
        if let projectWait { notice = projectWait; return }
        if purpose == .project { requestProject(first) }
        else { loadFiles(Array(urls.prefix(20))) }
    }
}

struct ProjectChooser: View {
    @ObservedObject var model:Assistant
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Button(model.project == nil ? "Закріпити папку проєкту…" : "Змінити папку проєкту…") {
                    model.pickFolder()
                }.overlayCheck(model,"project-folder")
                if !model.prefs.projects.isEmpty {
                    Menu("Збережені") {
                        ForEach(model.prefs.projects) { profile in
                            Button(profile.name) { model.requestProject(profile.url) }
                                .disabled(model.prefs.selected == profile.id)
                        }
                    }.fixedSize()
                }
            }.disabled(model.projectWait != nil)
            if let problem = model.projectWait ?? (model.project != nil ? model.sourceWait : nil) {
                Text(problem).font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            } else if model.project == nil {
                Text("Папка визначає проєкт і його джерела. Щоб додати матеріали тільки до розмови, у чаті виберіть «+ → Папку до розмови…».")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
}
