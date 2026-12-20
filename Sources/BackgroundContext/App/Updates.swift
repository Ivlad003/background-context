import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
final class UpdateService: NSObject, ObservableObject {
    static let repository = "https://github.com/Ivlad003/background-context"
    static let feed = repository + "/releases/latest/download/appcast.xml"
    static var version: String {
        let p=Bundle.main.infoDictionary
        return (p?["CFBundleShortVersionString"] as? String ?? "0.14.0") + " (" + (p?["CFBundleVersion"] as? String ?? "20") + ")"
    }
    weak var app: Assistant?
    @Published private(set) var ready = false
    @Published private(set) var automatic = false
    @Published private(set) var install = false
    @Published private(set) var status = ""
    var blockReason: String? {
        guard let app else { return nil }
        if app.isLocal {return "Пошук оновлень призупинено в режимі «Лише на Mac»."}
        if app.active || app.continuous || app.locked || app.busy || app.probing != nil || app.windowSession != nil ||
            app.checkingInput || app.loadingVoice || app.loadingFiles || app.speaking != nil || app.pickingFiles {
            return "Перевірте оновлення після завершення поточної операції."
        }
        if app.meetingReview != nil || app.editor != nil || app.answerPlan != nil || !app.input.trimmed.isEmpty {
            return "Завершіть перегляд або збережіть чернетку перед оновленням."
        }
        return nil
    }
    #if canImport(Sparkle)
    private var controller: SPUStandardUpdaterController?
    private var probe=false
    private var updater: SPUUpdater? {controller?.updater}
    private var waiting: Task<Void,Never>?

    func start(_ model: Assistant? = nil, probe: Bool = false) {
        guard controller == nil, model?.interfaceOnly != true else {return}
        self.probe=probe
        app=model
        let control=SPUStandardUpdaterController(startingUpdater:false,updaterDelegate:self,userDriverDelegate:nil)
        controller=control
        do {
            try control.updater.start()
            ready=true
            sync()
            if probe {
                DispatchQueue.main.asyncAfter(deadline:.now()+45) {
                    fputs("Update check timed out\n",stderr)
                    exit(4)
                }
                control.updater.checkForUpdateInformation()
            }
        } catch {
            status="Sparkle · " + error.localizedDescription
            if probe {print(status);exit(2)}
        }
    }
    private func sync() {
        automatic=updater?.automaticallyChecksForUpdates == true
        install=updater?.automaticallyDownloadsUpdates == true
    }
    #else
    func start(_ model:Assistant) {}
    #endif
    func setAutomatic(_ value:Bool) {
        #if canImport(Sparkle)
        guard ready else {return}
        if !value {updater?.automaticallyDownloadsUpdates=false}
        updater?.automaticallyChecksForUpdates=value
        sync()
        #endif
    }
    func setInstall(_ value:Bool) {
        #if canImport(Sparkle)
        guard ready,automatic else {return}
        updater?.automaticallyDownloadsUpdates=value
        sync()
        #endif
    }
    func check() {
        #if canImport(Sparkle)
        if let blockReason {app?.notice=blockReason;status=blockReason;return}
        guard ready,let updater,updater.canCheckForUpdates else {status="Перевірка вже триває або Sparkle недоступний.";return}
        status="Перевіряю GitHub Releases…"
        updater.checkForUpdates()
        #endif
    }
}

#if canImport(Sparkle)
extension UpdateService: SPUUpdaterDelegate {
    func updater(_ updater:SPUUpdater, mayPerform updateCheck:SPUUpdateCheck) throws {
        if let blockReason {throw UIError(blockReason)}
    }
    func updater(_ updater:SPUUpdater, shouldProceedWithUpdate item:SUAppcastItem, updateCheck:SPUUpdateCheck) throws {
        if let blockReason {throw UIError(blockReason)}
    }
    func updater(_ updater:SPUUpdater, didFindValidUpdate item:SUAppcastItem) {
        status="Є оновлення · " + item.displayVersionString
        if probe {print("SPARKLE FOUND \(item.displayVersionString) build \(item.versionString)");exit(0)}
    }
    func updaterDidNotFindUpdate(_ updater:SPUUpdater,error:Error) {
        status="Установлено актуальну версію."
        if probe {
            let info=(error as NSError).userInfo
            if let item=info[SPULatestAppcastItemFoundKey] as? SUAppcastItem {
                print("SPARKLE CURRENT \(item.displayVersionString) build \(item.versionString)")
                exit(0)
            }
            print("No compatible update in feed",error.localizedDescription)
            exit(3)
        }
    }
    func updater(_ updater:SPUUpdater,didAbortWithError error:Error) {
        if probe {print("SPARKLE ERROR",error);exit(3)}
        if (error as NSError).code != SUError.noUpdateError.rawValue {status=error.localizedDescription}
    }
    func updater(_ updater:SPUUpdater,shouldPostponeRelaunchForUpdate item:SUAppcastItem,
                 untilInvokingBlock installHandler:@escaping () -> Void) -> Bool {
        guard blockReason != nil else {return false}
        status="Перезапуск відкладено до завершення роботи."
        waiting?.cancel()
        waiting=Task { @MainActor [weak self] in
            while self?.blockReason != nil {
                do {try await Task.sleep(for:.seconds(2))} catch {return}
            }
            guard self != nil, !Task.isCancelled else {return}
            installHandler()
        }
        return true
    }
}
#endif

struct UpdateControls:View {
    @ObservedObject var service:UpdateService
    @ObservedObject var model:Assistant
    @PanelState private var expanded=false
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Divider()
            HStack {
                Button {expanded.toggle()} label: {
                    Label("Оновлення · "+UpdateService.version,systemImage:expanded ? "chevron.down" : "chevron.right")
                }.buttonStyle(.plain)
                Spacer()
                Button("Перевірити"){service.check()}.disabled(!service.ready || service.blockReason != nil)
            }
            if expanded {
                Toggle("Перевіряти щодня",isOn:Binding(get:{service.automatic},set:service.setAutomatic))
                    .disabled(!service.ready || model.isLocal)
                Toggle("Встановлювати під час виходу",isOn:Binding(get:{service.install},set:service.setInstall))
                    .disabled(!service.ready || !service.automatic || model.isLocal)
                if let reason=service.blockReason {Text(reason).foregroundStyle(.secondary)}
                if !service.status.isEmpty {Text(service.status).lineLimit(3)}
                if !model.isLocal,let url=URL(string:UpdateService.repository+"/releases/latest") {Link("Відкрити реліз на GitHub",destination:url)}
            }
        }.font(.caption).padding(.bottom,6)
    }
}
