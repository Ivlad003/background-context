import AppKit
import SwiftUI
import WebKit

@MainActor final class WorkDesk:NSObject,ObservableObject,NSWindowDelegate {
    weak var app:Assistant?
    var host:NSWindow?
    private var session=UUID(),ticket=UUID()
    private var projectID:UUID?
    private var job:Task<Void,Never>?
    @Published var query="";@Published var address="";@Published var site="";@Published var heading=""
    @Published var environment=WorkEnvironment.sandbox
    @Published var useCode=false;@Published var share=false;@Published var running=false
    @Published var editor=IDEBridge.cursor.installed ? IDEBridge.cursor : .code
    @Published var browser:WorkBrowser?
    @Published var page:PageData?
    @Published var hits=[SourceHit]()
    @Published var log=[String]()
    @Published var plan:WebPlan?
    @Published var key="";@Published var desired="";@Published var approval=""
    private var applying=false
    var links:[PageData.Link] {
        guard let page,let browser else {return []}
        return WorkLookup.links(page,scope:browser.scope,question:query)
    }
    var codeAllowed:Bool { app?.project?.sources.code==true }
    var webAllowed:Bool {app?.isLocal==false && app?.project?.sources.web != false}
    func show(_ app:Assistant,_ question:String) {
        if let host {
            if !running && !question.trimmed.isEmpty && query != question {stop();query=question}
            host.makeKeyAndOrderFront(nil);return
        }
        self.app=app;session=app.session;projectID=app.project?.id
        query=question
        let frame=NSRect(x:0,y:0,width:1030,height:710)
        let w=NSWindow(contentRect:frame,styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false;w.isRestorable=false;w.level = .floating;w.delegate=self
        w.title="Background Context · Робоче вікно";w.minSize=NSSize(width:840,height:580)
        w.contentView=NSHostingView(rootView:DeskView(desk:self,app:app))
        w.setContentSize(frame.size);w.center();host=w;w.makeKeyAndOrderFront(nil)
        if !app.interfaceOnly {NSApp.activate(ignoringOtherApps:true)}
    }
    func windowWillClose(_ notification:Notification){
        stop();host=nil;app=nil;address="";site="";heading="";environment = .sandbox;query="";useCode=false;log=[]
    }
    func record(_ line:String){
        log=Array(([line]+log).prefix(12))
    }
    func discardPlan(){plan=nil;approval=""}
    func stop(){
        ticket=UUID();job?.cancel();job=nil;browser?.stop();browser=nil
        if applying {record("Запит міг надійти. Перевірте значення вручну.")}
        else if running || page != nil {record("Зупинено. Дозвіл вкладки скасовано.")}
        applying=false;running=false;page=nil;hits=[];share=false;discardPlan();key="";desired=""
    }
    private func check() throws {
        try Task.checkCancellation()
        guard let app,host != nil,app.session==session,app.project?.id==projectID,
              !app.locked,(!useCode || codeAllowed),(browser==nil || webAllowed) else {throw AgentError.permission}
    }
    private func perform(_ activity:@escaping () async throws ->Void) {
        guard !running else {return}
        let token=UUID();ticket=token;running=true
        job=Task { [weak self] in
            guard let self,token==self.ticket else {return}
            defer {if token==self.ticket {self.running=false;self.applying=false;self.job=nil}}
            do {try self.check();try await activity();try self.check()}
            catch {
                guard token==self.ticket else {return}
                self.discardPlan()
                self.record(self.applying ? "Зміну не підтверджено. Перечитайте форму перед повтором." :
                    ((error as? UIError)?.errorDescription ?? "Зупинено. Перевірте доступ, адресу та відповідність сторінки."))
            }
        }
    }
    func find() {
        guard !running,!query.trimmed.isEmpty else {return}
        stop();log=[]
        let question=query
        perform { [self] in
            if useCode,let p=app?.project {
                let result=await WorkLookup.code(question,project:p)
                try check();hits=result;record("Збіги в коді · \(result.count)")
            }
            if !address.trimmed.isEmpty {
                guard webAllowed else {throw AgentError.permission}
                let scope=try WorkScope(address,site:site,environment:environment,heading:heading)
                let tab=WorkBrowser(scope:scope)
                browser=tab;record("Відкриваю "+(scope.start.host ?? ""))
                try await tab.start();try await collect(tab)
                if let link=links.first,let page,WorkLookup.score(link.label,question)>0 {
                    try check()
                    try await tab.follow(link,on:page)
                    record("Перехід за відповідним посиланням")
                    try await collect(tab)
                }
            }
            try check()
            record(hits.isEmpty ? "Збігів немає. Уточніть запит або виберіть вікно." : "Знайдено джерел · \(hits.count)")
        }
    }
    private func collect(_ tab:WorkBrowser) async throws {
        let info=try await tab.snapshot()
        try check()
        guard tab === browser else {throw AgentError.permission}
        page=info;discardPlan();key="";desired=""
        hits.removeAll{$0.location==info.address}
        hits+=WorkLookup.excerpts(info,scope:tab.scope,question:query)
        if let first=info.fields.first {choose(first.key)}
        record("Прочитано сторінку · \(URL(string:info.address)?.lastPathComponent ?? "")")
    }
    func select(_ link:PageData.Link) {
        guard let page,let browser else {return}
        discardPlan()
        perform { [self] in try await browser.follow(link,on:page);try await collect(browser) }
    }
    func choose(_ name:String){
        discardPlan();key=name
        if let field=page?.fields.first(where:{$0.key==name}) {
            desired=field.choices.first(where:{$0 != field.old}) ?? ""
        }
    }
    func prepare(){
        guard let browser,!site.isEmpty else {return}
        discardPlan()
        perform { [self] in
            let preview=try await browser.prepare(key:key,value:desired)
            try check();plan=preview;record("План готовий. Форму не змінено.")
        }
    }
    func apply(_ accepted:WebPlan) {
        guard !running,plan==accepted,let browser else {return}
        let typed=approval
        discardPlan();applying=true
        perform { [self] in
            try await browser.apply(accepted,confirmed:true,production:typed)
            try check();try await collect(browser)
            record("Збережено й перевірено · "+accepted.field.key+" → "+accepted.value)
        }
    }
    func openEditor(_ hit:SourceHit){
        guard hits.contains(hit),useCode,let project=app?.project else {return}
        perform { [self] in
            _=try await editor.open(hit,project:project)
            try check();record("Передано в "+editor.rawValue+" · рядок "+String(hit.line ?? 1))
        }
    }
    func canShare(_ hit:SourceHit)->Bool {
        webAllowed && share && hit.workTab==browser?.scope.id && hit.workTab != nil && hits.contains(hit) && !running
    }
    func showSource(_ hit:SourceHit){
        guard let browser,browser.scope.id==hit.workTab,hits.contains(hit),let url=URL(string:hit.location) else {
            app?.notice="Дозвіл робочого вікна завершився. Повторіть пошук.";return
        }
        host?.makeKeyAndOrderFront(nil)
        if page?.address != hit.location {
            discardPlan()
            perform { [self] in try await browser.reopen(url);try await collect(browser) }
        }
    }
    func toChat(){
        guard let app,!running,!hits.isEmpty,(try? check()) != nil else {return}
        guard ContextPolicy.blocked(hits.map(\.location),project:app.project?.url).isEmpty else {
            record("Доступ до коду змінився. Повторіть пошук.");return
        }
        app.add(Exchange(text:"Результати пошуку · "+query.withoutSecrets,hits:hits,searchQuestion:query,assistedSearch:true))
        host?.orderOut(nil);app.openChat?()
    }
}
