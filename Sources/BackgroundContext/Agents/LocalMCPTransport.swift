import Foundation
import Darwin

/// Private local stream, one connection per stdio client. No TCP listener or command interpreter.
enum LocalMCPTransport {
    static var path:String { Archive().directory.appending(path:"context.sock").path }
    static func socketFD() throws -> Int32 {
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        var on:Int32 = 1
        guard fd >= 0, fcntl(fd,F_SETFD,FD_CLOEXEC) != -1,
              setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&on,socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            if fd >= 0 { close(fd) }
            throw AgentError.connection
        }
        return fd
    }
    static func address(_ path:String,_ perform:(UnsafePointer<sockaddr>,socklen_t) -> Int32) throws -> Int32 {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue:addr.sun_path) else { throw AgentError.invalidEndpoint }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout.size(ofValue:addr))
        withUnsafeMutableBytes(of:&addr.sun_path) { $0.copyBytes(from:bytes) }
        return withUnsafePointer(to:&addr) { ptr in
            ptr.withMemoryRebound(to:sockaddr.self,capacity:1) { perform($0,socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
    static func local(_ fd:Int32) -> Bool {
        var uid:uid_t = .max, gid:gid_t = .max
        return getpeereid(fd,&uid,&gid) == 0 && uid == getuid()
    }
    static func listener(_ path:String) throws -> Int32 {
        let directory = URL(fileURLWithPath:path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var info = stat()
        guard lstat(directory.path,&info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR,
              info.st_mode & 0o022 == 0 else { throw AgentError.permission }
        if lstat(path,&info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid() else { throw AgentError.permission }
            let other = try socketFD()
            defer { close(other) }
            let result = try address(path) { connect(other,$0,$1) }
            guard result == -1 && errno == ECONNREFUSED else { throw UIError("MCP уже працює в іншій копії.") }
            guard unlink(path) == 0 else { throw AgentError.permission }
        }
        let fd = try socketFD()
        guard try address(path,{ bind(fd,$0,$1) }) == 0 else { close(fd); throw AgentError.connection }
        guard chmod(path,0o600) == 0, listen(fd,8) == 0, fcntl(fd,F_SETFL,O_NONBLOCK) != -1 else {
            close(fd); unlink(path); throw AgentError.connection
        }
        return fd
    }
    static func writeAll(_ data:Data,_ fd:Int32) -> Bool {
        var offset = 0
        while offset < data.count {
            let n = data.withUnsafeBytes { Darwin.write(fd,$0.baseAddress!.advanced(by:offset),data.count-offset) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return false }
            offset += n
        }
        return true
    }
    static func relay(_ from:Int32,_ to:Int32) {
        var b=[UInt8](repeating:0,count:16384)
        while true {
            let n = Darwin.read(from,&b,b.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0, writeAll(Data(b.prefix(n)),to) else { break }
        }
    }
    static func stdio() throws {
        let fd = try socketFD()
        guard try address(path,{ connect(fd,$0,$1) }) == 0, local(fd) else { close(fd); throw AgentError.connection }
        DispatchQueue.global().async { relay(STDIN_FILENO,fd); shutdown(fd,SHUT_WR) }
        relay(fd,STDOUT_FILENO)
        close(fd)
    }
}

@MainActor final class LocalMCPConnection {
    let id = UUID()
    let fd:Int32
    private let reader:DispatchSourceRead
    private var buffer=Data(), queue=[Data]()
    private var task:Task<Void,Never>?
    private var open = true
    var initialized = false
    weak var host:LocalMCPHost?

    init(fd:Int32,host:LocalMCPHost) {
        self.fd=fd
        self.host=host
        reader=DispatchSource.makeReadSource(fileDescriptor:fd,queue:.main)
        reader.setEventHandler { [weak self] in self?.readFrames() }
        reader.setCancelHandler { Darwin.close(fd) }
        reader.resume()
    }
    func close() {
        guard open else { return }
        open=false
        task?.cancel()
        reader.cancel()
        shutdown(fd,SHUT_RDWR)
        host?.disconnected(id)
    }
    private func readFrames() {
        var bytes=[UInt8](repeating:0,count:16384)
        let n=recv(fd,&bytes,bytes.count,MSG_DONTWAIT)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard n > 0 else { close(); return }
        buffer.append(contentsOf:bytes.prefix(n))
        while let end=buffer.firstIndex(of:10) {
            guard queue.count < 24, buffer.distance(from:buffer.startIndex,to:end) <= 65536 else { close(); return }
            let line=Data(buffer[..<end])
            buffer.removeSubrange(...end)
            if !line.isEmpty { queue.append(line) }
        }
        guard buffer.count <= 65536 else { close(); return }
        if task == nil {
            task=Task { [weak self] in
                guard let self else { return }
                defer { self.task=nil }
                while self.open, !self.queue.isEmpty, let host=self.host {
                    let frame=self.queue.removeFirst()
                    if let response=await host.reply(frame,from:self), self.open {
                        guard response.count < 65536 else { self.close(); return }
                        let fd=self.fd
                        // Separate descriptor keeps a slow client off the UI thread and avoids descriptor reuse.
                        let writer=fcntl(fd,F_DUPFD_CLOEXEC,3)
                        guard writer >= 0 else { self.close(); return }
                        let ok=await Task.detached {
                            defer { Darwin.close(writer) }
                            return LocalMCPTransport.writeAll(response,writer)
                        }.value
                        if !ok { self.close(); return }
                    }
                }
            }
        }
    }
}
