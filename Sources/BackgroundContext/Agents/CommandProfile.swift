import Foundation
import CryptoKit

/// Explicitly selected standalone executables only. Arguments and shell commands
/// are never read from a repository, an MCP response or a task description.
struct CommandProfile:Codable,Equatable {
    private static let key="BackgroundContext.approvedCLI"
    let path:String
    private let digest:Data
    var binary:URL? {
        guard FileManager.default.isExecutableFile(atPath:path) else {return nil}
        let url=URL(fileURLWithPath:path)
        return url.resolvingSymlinksInPath().path==path ? url : nil
    }
    static var current:Self? {
        guard let bytes=UserDefaults.standard.data(forKey:key) else {return nil}
        return try? JSONDecoder().decode(Self.self,from:bytes)
    }
    init(file:URL)throws {
        let resolved=file.resolvingSymlinksInPath()
        let meta=try resolved.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isExecutableKey])
        guard file.isFileURL,meta.isRegularFile==true,meta.isExecutable==true,(meta.fileSize ?? .max)<600_000_000,
              !["/bin/","/sbin/","/usr/bin/","/usr/sbin/","/System/"].contains(where:resolved.path.hasPrefix),
              !["sh","bash","zsh","fish","dash","python","python3","node","ruby","perl","swift","osascript","env"].contains(resolved.lastPathComponent)
              else {throw AgentError.invalidConfig}
        let data=try Data(contentsOf:resolved,options:.mappedIfSafe)
        guard [[0xcf,0xfa,0xed,0xfe],[0xca,0xfe,0xba,0xbe],[0xca,0xfe,0xba,0xbf]].contains(Array(data.prefix(4))) else {throw AgentError.invalidConfig}
        path=resolved.path
        digest=Data(SHA256.hash(data:data))
    }
    static func verify(_ binary:URL)throws {
        guard let profile=current,profile.binary==binary,try Self(file:binary)==profile else {throw AgentError.permission}
    }
    func register()throws {UserDefaults.standard.set(try JSONEncoder().encode(self),forKey:Self.key)}
    static func forget(){UserDefaults.standard.removeObject(forKey:key)}
}
