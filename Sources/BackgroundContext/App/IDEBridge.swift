import Foundation
import AppKit

enum IDEBridge:String,CaseIterable {
    case cursor="Cursor",code="VS Code"
    var bundle:URL { URL(fileURLWithPath:self == .cursor ? "/Applications/Cursor.app" : "/Applications/Visual Studio Code.app") }
    var installed:Bool {Bundle(url:bundle)?.bundleIdentifier==(self == .cursor ? "com.todesktop.230313mzl4w4u92" : "com.microsoft.VSCode")}
    @MainActor func open(_ hit:SourceHit,project:Project,profile:URL?=nil) async throws -> NSRunningApplication {
        let file=URL(fileURLWithPath:hit.location)
        guard installed,project.sources.code,hit.contextID==nil,!hit.displayOnly,
              hit.location.hasPrefix("/"),!hit.location.contains(":"),project.inside(file),
              !ResearchCorpus.isDocument(file),ContextFilter.allowed([file],root:project.url).contains(hit.location),
              let line=hit.line,line>0 else {throw AgentError.permission}
        try Task.checkCancellation()
        var args=["--new-window","--goto",hit.location+":"+String(line)+":1"]
#if SWIFT_PACKAGE
        if let profile {
            args=["--disable-extensions","--disable-telemetry","--skip-welcome","--user-data-dir",profile.path]+args
        }
#endif
        let options=NSWorkspace.OpenConfiguration()
        options.arguments=args
        options.activates=false
        options.createsNewApplicationInstance=true
        return try await NSWorkspace.shared.openApplication(at:bundle,configuration:options)
    }
}
