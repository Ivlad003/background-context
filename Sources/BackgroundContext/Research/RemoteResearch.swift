import Foundation

enum ResearchRequest: Hashable, Sendable {
    case web(PublicTopic)
    case github(String, String)
    case jira(URL, String)
    case confluence(URL, String)

    static func validRepository(_ name: String) -> Bool {
        name.range(of: #"\A[a-zA-Z0-9][a-zA-Z0-9-]{0,38}/[a-zA-Z0-9_][a-zA-Z0-9._-]{0,99}\z"#, options: .regularExpression) != nil
    }
    static func plan(_ text: String, root: URL, settings: ResearchSettings, mode: ProcessingMode,
                     terms: [TermEntry] = []) -> [ResearchRequest] {
        guard mode == .online, text.count <= 1200, !ResearchText.sensitive(text),
              !Terminology.analyze(text, terms: terms).privateMatch else { return [] }
        if settings.web, let topic = PublicSearch.automatic(text, settings: settings, root: root, terms: terms) {
            return [.web(topic)]
        }
        var requests = [ResearchRequest]()
        func match(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let group = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(group.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
        if settings.github, validRepository(settings.repository),
           let pr = match(#"(?i)\b(?:pr|pull request|пул реквест)\s*#?\s*([1-9][0-9]{0,7})\b"#) {
            requests.append(.github(settings.repository, pr))
        }
        if settings.jira, let key = match(#"\b([A-Z][A-Z0-9]{1,9}-[1-9][0-9]{0,8})\b"#) {
            requests.append(.jira(root, key))
        }
        if settings.confluence,
           let page = match(#"(?i)(?:\bconfluence(?: page)?\s*#?\s*|/wiki/spaces/[A-Z0-9_-]+/pages/)([1-9][0-9]{3,17})\b"#) {
            requests.append(.confluence(root, page))
        }
        return requests
    }

    var unavailable: String {
        switch self {
        case .web: return "Вебпошук недоступний. Залишено локальні результати."
        case .github: return "Не вдалося прочитати PR. Перевірте репозиторій, gh та доступ."
        case .jira: return "Jira недоступна. Перевірте ключ проєкту, доступ і версію локальних скриптів."
        case .confluence: return "Confluence недоступний. Перевірте сторінку, доступ і версію локальних скриптів."
        }
    }
}

enum ResearchConnector {
    enum Failure: Error { case rejected, unavailable, invalidResponse }
    static func fetch(_ request: ResearchRequest) async throws -> [SourceHit] {
        try Task.checkCancellation()
        switch request {
        case let .web(topic):
            return try await PublicSearch.fetch(topic)
        case let .github(repository, number):
            guard ResearchRequest.validRepository(repository),
                  number.range(of: #"\A[1-9][0-9]{0,7}\z"#, options: .regularExpression) != nil else { throw Failure.rejected }
            let gh = URL(fileURLWithPath: "/opt/homebrew/bin/gh").resolvingSymlinksInPath()
            guard gh.path.hasPrefix("/opt/homebrew/Cellar/gh/"), gh.lastPathComponent == "gh" else { throw Failure.rejected }
            let data = try await readTool(gh, [
                "api", "--hostname", "github.com", "--method", "GET", "repos/\(repository)/pulls/\(number)",
                "--jq", "{title:.title, state:.state, merged:.merged, draft:.draft}"
            ])
            struct Pull: Decodable { let title, state: String; let draft, merged: Bool }
            let pr = try JSONDecoder().decode(Pull.self, from: data)
            guard let detail = ResearchText.snippet(pr.title) else { return [] }
            let status = pr.merged ? "Merged" : pr.draft ? "Draft" : pr.state
            return [SourceHit(title: "GitHub · PR #\(number) · \(status)", detail: detail,
                              location: "https://github.com/\(repository)/pull/\(number)", score: 0.99)]
        case .jira(let root, let key):
            return try await readAtlassian(root, product: "jira", id: key)
        case .confluence(let root, let page):
            return try await readAtlassian(root, product: "confluence", id: page)
        }
    }

    static func publicHits(_ data: Data) throws -> [SourceHit] {
        try PublicSearch.stackOverflowHits(data)
    }

    private static func readAtlassian(_ root: URL, product: String, id: String) async throws -> [SourceHit] {
        let scripts = root.appendingPathComponent(".cursor/skills/operate/atlassian/scripts/lib/atlassian/auth.mjs")
        let loader = root.appendingPathComponent(".cursor/.project/lib/load-env.mjs")
        let env = root.appendingPathComponent(".cursor/.project/.env")
        let files = [scripts, loader, env]
        guard root.isFileURL, root.path != "/", files.allSatisfy({ file in
            guard let path = realpath(file.path, nil) else { return false }
            defer { free(path) }
            var attrs = stat()
            return file.path == String(cString: path) && lstat(file.path, &attrs) == 0 &&
                attrs.st_mode & S_IFMT == S_IFREG && attrs.st_nlink == 1 &&
                attrs.st_flags & UInt32(SF_DATALESS) == 0 && FileManager.default.isReadableFile(atPath: file.path)
        }) else { throw Failure.unavailable }
        let node = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".nvm/versions/node/v26.13.0/bin/node")
        guard node.resolvingSymlinksInPath().path == node.path else { throw Failure.rejected }
        let args = ["--permission", "--allow-net", "--no-warnings", "--input-type=module"]
            + files.map { "--allow-fs-read=" + $0.path }
            + ["-", scripts.absoluteString, loader.absoluteString, product, id]
        let data = try await readTool(node, args, input: Data(atlassianReader.utf8))
        struct Reply: Decodable { let title, status, link: String }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard let link = URL(string: reply.link), link.scheme == "https", link.host?.hasSuffix(".atlassian.net") == true,
              let detail = ResearchText.snippet(reply.title) else { return [] }
        let title = product == "jira" ? "Jira · \(id) · \(reply.status)" : "Confluence · \(id)"
        return [SourceHit(title: title, detail: detail, location: reply.link, score: 0.99)]
    }

    // Node loads the project's existing JS directly. Hash the *bytes being loaded*, allow only
    // these two modules and builtins, and limit network requests to one tenant and exact GETs.
    static let atlassianReader = #"""
    import {registerHooks} from 'node:module'
    import {createHash} from 'node:crypto'
    const [auth, env, kind, id] = process.argv.slice(2)
    const hashes = new Map([
      [auth, '6c6441d718dcdf976ef681b2005b7a767929d96dd2ae2f07b46fdf7cf55a2c91'],
      [env,  '9c1751e4bea523b74eddb27de3ed26dbfe4cbc02f0f3352b375019edeec00765']
    ])
    registerHooks({load(url, context, next) {
      if (url.startsWith('node:')) return next(url, context)
      if (!hashes.has(url)) throw new Error('unknown module')
      const result = next(url, context)
      if (createHash('sha256').update(result.source).digest('hex') !== hashes.get(url))
        throw new Error('unverified module')
      return result
    }})
    const {api, jiraApi, baseUrl} = await import(auth)
    if (!/^https:\/\/[a-z0-9-]+\.atlassian\.net$/.test(baseUrl)) process.exit(2)
    let path
    if (kind === 'jira' && /^[A-Z][A-Z0-9]{1,9}-[1-9][0-9]{0,8}$/.test(id) &&
        id.split('-')[0] === process.env.JIRA_PROJECT_KEY) path = 'issue/' + id + '?fields=summary,status'
    else if (kind === 'confluence' && /^[1-9][0-9]{3,17}$/.test(id)) path = 'pages/' + id
    else process.exit(2)
    const originalFetch = globalThis.fetch
    globalThis.fetch = (url, options) => {
      const prefix = kind === 'jira' ? '/rest/api/3/' : '/wiki/api/v2/'
      if (url !== baseUrl + prefix + path || options.method !== 'GET') throw new Error('denied')
      return originalFetch(url, {...options, redirect:'error', signal:AbortSignal.timeout(6000)})
    }
    if (kind === 'jira') {
      const {key, fields} = await jiraApi(path)
      if (key !== id) process.exit(2)
      console.log(JSON.stringify({title: fields.summary, status: fields.status.name, link: baseUrl + '/browse/' + id}))
    } else {
      const page = await api(path)
      if (String(page.id) !== id) process.exit(2)
      console.log(JSON.stringify({title: page.title, status:'', link:baseUrl + '/wiki/pages/viewpage.action?pageId=' + id}))
    }
    """#

    /// Only this file can launch a tool. No shell, user-supplied program, project startup hook or terminal.
    static func reviews(repository:String,mode:ProcessingMode,allowed:Bool) async throws -> [SourceHit] {
        guard mode == .online, allowed, ResearchRequest.validRepository(repository) else { throw Failure.rejected }
        let gh=URL(fileURLWithPath:"/opt/homebrew/bin/gh").resolvingSymlinksInPath()
        guard gh.path.hasPrefix("/opt/homebrew/Cellar/gh/"),gh.lastPathComponent=="gh" else {throw Failure.rejected}
        let data=try await readTool(gh,["pr","list","--repo","github.com/"+repository,"--state","open",
            "--search","review-requested:@me draft:false","--json","number,title","--limit","20"])
        return try decodeReviews(data,repository:repository)
    }
    static func decodeReviews(_ data:Data, repository:String) throws -> [SourceHit] {
        struct Row:Decodable {let number:Int;let title:String}
        guard ResearchRequest.validRepository(repository) else {throw Failure.rejected}
        return try JSONDecoder().decode([Row].self,from:data).prefix(20).compactMap{row in
            guard row.number>0,let title=ResearchText.snippet(row.title) else {return nil}
            return SourceHit(title:"PR #\(row.number)",detail:title,location:"https://github.com/\(repository)/pull/\(row.number)",score:1)
        }
    }

    private static func readTool(_ binary: URL, _ arguments: [String], input: Data? = nil) async throws -> Data {
        try Task.checkCancellation()
        let task = Process()
        task.executableURL = binary
        task.currentDirectoryURL = URL(fileURLWithPath: "/")
        task.arguments = arguments
        task.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin",
                            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
                            "GIT_TERMINAL_PROMPT": "0", "NO_COLOR": "1"]
        let pipe = Pipe()
        let stdin = Pipe()
        task.standardOutput = pipe
        task.standardInput = stdin
        task.standardError = FileHandle.nullDevice
        try task.run()
        defer { if task.isRunning { task.terminate() } }
        if let input {
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try stdin.fileHandleForWriting.write(contentsOf: input)
        }
        try stdin.fileHandleForWriting.close()
        let handle = pipe.fileHandleForReading
        let fd = handle.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) >= 0 else { throw Failure.unavailable }
        let start = ContinuousClock.now
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while start.duration(to: .now) < .seconds(9) {
            try Task.checkCancellation()
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                guard result.count + count < 65_536 else { throw Failure.invalidResponse }
                result.append(contentsOf: buffer.prefix(count))
            } else if count == 0 && !task.isRunning {
                guard task.terminationStatus == 0 else { throw Failure.unavailable }
                return result
            } else {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        throw Failure.unavailable
    }
}
