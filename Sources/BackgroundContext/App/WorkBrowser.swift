import WebKit
import SwiftUI

private final class PreviewWeb:WKWebView {
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override var acceptsFirstResponder:Bool {false}
}

/// A single nonpersistent, read-only presentation surface. Only a pending, exact request is navigable.
@MainActor final class WorkBrowser:NSObject,WKNavigationDelegate {
    let web:WKWebView
    let scope:WorkScope
    private var allowed:(url:URL,method:String)?
    private var loaded:URL?
    private var failed=false
    private var stopped=false
    private var steps=0
    private let world=WKContentWorld.world(name:"BackgroundContextPage")
    private var plans=[UUID:WebPlan]()
    init(scope:WorkScope) {
        self.scope=scope
        let c=WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript=false
        c.preferences.javaScriptCanOpenWindowsAutomatically=false
        c.mediaTypesRequiringUserActionForPlayback = .all
        c.preferences.isElementFullscreenEnabled=false
        c.userContentController=WKUserContentController()
        web=PreviewWeb(frame:NSRect(x:0,y:0,width:660,height:640),configuration:c)
        super.init()
        web.navigationDelegate=self
        web.allowsLinkPreview=false
    }
    func stop(){
        stopped=true;plans.removeAll();allowed=nil;web.stopLoading()
    }
    private func check() throws {
        try Task.checkCancellation()
        guard !stopped else {throw CancellationError()}
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,
                 decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        guard !stopped,webView===web,let pending=allowed,action.targetFrame?.isMainFrame==true,
              pending.url==action.request.url,pending.method==action.request.httpMethod,scope.allows(pending.url),
              !action.shouldPerformDownload else {decisionHandler(.cancel);return}
        allowed=nil;decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse,
                 decisionHandler:@escaping (WKNavigationResponsePolicy)->Void) {
        guard !stopped,response.isForMainFrame,let http=response.response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),let url=http.url,scope.allows(url),http.mimeType=="text/html" else {
            failed=true;decisionHandler(.cancel);return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,didReceiveServerRedirectForProvisionalNavigation navigation:WKNavigation!){
        failed=true;webView.stopLoading()
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!){loaded=webView.url}
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error){failed=true}
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){failed=true}
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView){failed=true;plans.removeAll()}
    func webView(_ webView:WKWebView,didReceive challenge:URLAuthenticationChallenge,completionHandler:@escaping(URLSession.AuthChallengeDisposition,URLCredential?)->Void){
        completionHandler(challenge.protectionSpace.authenticationMethod==NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge,nil)
    }
    private func navigate(_ url:URL,method:String="GET",script:String?=nil,args:[String:Any]=[:]) async throws {
        try check()
        guard scope.allows(url),steps<10,allowed==nil else {throw AgentError.permission}
        steps+=1;plans.removeAll();loaded=nil;failed=false;allowed=(url,method)
        defer {allowed=nil}
        if let script {
            let clicked=try await web.callAsyncJavaScript(script,arguments:args,in:nil,contentWorld:world)
            guard clicked as? Bool==true else {throw AgentError.permission}
        } else {
            guard method=="GET" else {throw AgentError.permission}
            web.load(URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:12))
        }
        let end=ContinuousClock.now.advanced(by:.seconds(15))
        while loaded==nil && !failed {
            try check()
            guard ContinuousClock.now<end else {web.stopLoading();throw AgentError.timeout}
            try await Task.sleep(for:.milliseconds(30))
        }
        try check()
        guard !failed,loaded==url,web.url==url else {throw UIError("Сторінка змінилася, недоступна або переспрямовує запит. Операцію зупинено.")}
    }
    func reopen(_ address:URL) async throws {
        guard scope.readable(address) || address==scope.start else {throw AgentError.permission}
        try await navigate(address)
    }
    func start() async throws {
        // Drop all subresource fetches, not just off-site trackers. Frames cannot navigate.
        let rules = #"[{"trigger":{"url-filter":".*","resource-type":["image","style-sheet","script","font","media","svg-document","raw","popup","ping","websocket","other"]},"action":{"type":"block"}}]"#
        let filter:WKContentRuleList=try await withCheckedThrowingContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier:"BC-Work-Bounded-v1",encodedContentRuleList:rules) { result,error in
                if let result {continuation.resume(returning:result)}
                else {continuation.resume(throwing:UIError("WebKit не застосував правила ізоляції."))}
            }
        }
        try check()
        web.configuration.userContentController.add(filter)
        guard !["save","savepreferences","savesettings"].contains(scope.start.lastPathComponent.lowercased()) else {throw AgentError.permission}
        try await navigate(scope.start)
    }
    func snapshot() async throws ->PageData {
        try check()
        guard !failed,!web.isLoading,let current=web.url,current==loaded,scope.allows(current) else {throw AgentError.permission}
        let value=try await web.callAsyncJavaScript(WorkDOM.snapshot,arguments:["binding":scope.heading,"siteID":scope.site,"env":scope.environment.rawValue],in:nil,contentWorld:world)
        try check()
        guard let json=value as? String,json.utf8.count<240000,
              let page=try? JSONDecoder().decode(PageData.self,from:Data(json.utf8)),
              page.address==current.absoluteString,web.url==current,!web.isLoading,
              (scope.readOnly || page.site.isEmpty || page.site==scope.site),
              (scope.readOnly || page.environment.isEmpty || page.environment==scope.environment.rawValue) else {
            throw UIError("Адреса, сайт або середовище не збігаються з вибором.")
        }
        return page
    }
    func follow(_ link:PageData.Link,on page:PageData) async throws {
        guard let url=URL(string:link.href),scope.readable(url),page.address==web.url?.absoluteString,
              page.links.filter({$0.href==link.href && $0.label==link.label}).count==1 else {throw AgentError.permission}
        try await navigate(url,script:WorkDOM.follow,args:["page":page.address,"expected":page.nonce,"target":link.href,"caption":link.label])
    }
    func prepare(key:String,value:String) async throws -> WebPlan {
        plans.removeAll()
        let page=try await snapshot()
        let matches=page.fields.filter{$0.key==key}
        guard !scope.readOnly, page.site==scope.site,page.environment==scope.environment.rawValue,
              matches.count==1,let f=matches.first,f.old != value,f.choices.contains(value),
              let destination=URL(string:f.action),scope.allows(destination),let current=web.url,scope.readable(current),
              (destination==current || ["save","savepreferences","savesettings"].contains(destination.lastPathComponent.lowercased())) else {
            throw UIError("Не вдалося однозначно підтвердити сайт, середовище, поле і спосіб збереження.")
        }
        let plan=WebPlan(scope:scope,address:current,field:f,value:value,nonce:page.nonce)
        plans[plan.id]=plan
        return plan
    }
    func apply(_ plan:WebPlan,confirmed:Bool,production:String) async throws {
        try check()
        guard let stored=plans.removeValue(forKey:plan.id),stored==plan,confirmed,scope==plan.scope,
              Date().timeIntervalSince(plan.created)<120,
              scope.environment != .production || production=="PRODUCTION "+scope.site else {throw AgentError.confirmation}
        let fresh=try await snapshot()
        let field=plan.field
        guard fresh.address==plan.address.absoluteString,fresh.nonce==plan.nonce,
              fresh.site==scope.site,fresh.environment==scope.environment.rawValue,
              fresh.fields.filter({$0.key==field.key})==[field],let action=URL(string:field.action) else {throw AgentError.permission}
        let args:[String:Any]=["expected":plan.nonce,"siteID":scope.site,"env":scope.environment.rawValue,"binding":scope.heading,"page":fresh.address,
            "endpoint":field.action,"key":field.key,"before":field.old,"after":plan.value,"choices":field.choices]
        try await navigate(action,method:"POST",script:WorkDOM.commit,args:args)
        try await navigate(plan.address)
        let verify=try await snapshot()
        let fields=verify.fields.filter{$0.key==field.key}
        guard verify.site==scope.site,verify.environment==scope.environment.rawValue,fields.count==1,
              fields.first?.action==field.action,fields.first?.old==plan.value else {
            throw UIError("Запит відправлено. Повторне читання не підтвердило результат. Перевірте вручну.")
        }
    }
}

struct BoundWebView:NSViewRepresentable {
    let browser:WorkBrowser
    func makeNSView(context:Context)->WKWebView {browser.web.setAccessibilityLabel("Дозволена сторінка робочого вікна");return browser.web}
    func updateNSView(_ view:WKWebView,context:Context){}
}
