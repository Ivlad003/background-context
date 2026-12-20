import Foundation
import Security
import CryptoKit

struct RemoteAgent: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var name: String
}

struct MCPServer: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var name = ""
    var url = "" {
        didSet {
            if oldValue != url {
                enabled = false
                allowRead = false
                allowWrite = false
                validatedURL = nil
            }
        }
    }
    var enabled = false
    var allowRead = false
    var allowWrite = false
    var importNote = ""
    private(set) var validatedURL: String?
    var isValidated: Bool { url == validatedURL && endpoint != nil }
    mutating func markValidated() {
        if endpoint != nil { validatedURL = url }
    }

    /// Credentials may only be replayed to the same registered endpoint.
    private var credential: AgentCredential { AgentCredential(account: id.uuidString, scope: url) }
    var hasToken: Bool { endpoint != nil && credential.exists }
    func setToken(_ value: String) throws {
        guard value.isEmpty || endpoint != nil else { throw AgentError.invalidEndpoint }
        try credential.set(value)
    }
    func token() throws -> String? { try credential.get() }

    var endpoint: URL? {
        guard url.count <= 1024, !url.contains("\\"), !url.contains("%"),
              url.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty,
              parts.scheme == "https" || (parts.scheme == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(host)),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              parts.path.range(of: #"^[/A-Za-z0-9_.~-]*$"#, options: .regularExpression) != nil,
              !parts.path.contains(".."), !parts.path.contains("//"),
              !Self.sensitive(url) else { return nil }
        return parts.url
    }

    static func sensitive(_ value: String) -> Bool {
        value.range(of: #"(?i)(bearer[ ]+|(?:password|token|secret|api[-_ ]?key)[ ]*[:=]|sk-[A-Za-z0-9_-]{8,}|gh[pousr]_|github_pat_|xox[baprs]-|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]+\.|[A-Za-z0-9_-]{40,}|(?:^|/)(?:key|token|secret|password|apikey|api_key)/)"#,
                    options: .regularExpression) != nil
    }

    // Discard incomplete and credential-bearing addresses even during autosave.
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(Self.sensitive(name) ? "MCP" : name, forKey: .name)
        try values.encode(endpoint == nil ? "" : url, forKey: .url)
        try values.encode(isValidated && enabled, forKey: .enabled)
        try values.encode(isValidated && allowRead, forKey: .allowRead)
        try values.encode(isValidated && allowWrite, forKey: .allowWrite)
        try values.encode(importNote, forKey: .importNote)
        try values.encodeIfPresent(isValidated ? validatedURL : nil, forKey: .validatedURL)
    }
}

private struct AgentCredential {
    let account: String
    let scope: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "BackgroundContext.Agents",
         kSecAttrAccount as String: account + "." + Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()]
    }
    var exists: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess }
    func get() throws -> String? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let token = String(data: data, encoding: .utf8) else { throw AgentError.keychain }
        return token
    }
    func set(_ raw: String) throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            let result = SecItemDelete(query as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw AgentError.keychain }
            return
        }
        guard value.utf8.count <= 8192, value.utf8.allSatisfy({ (33...126).contains($0) }) else { throw AgentError.keychain }
        let attributes = [kSecValueData as String: Data(value.utf8)]
        let result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            var item = query
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item.merge(attributes) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw AgentError.keychain }
        } else if result != errSecSuccess { throw AgentError.keychain }
    }
}

extension AgentService {
    fileprivate static var kiroKey:AgentCredential {AgentCredential(account:"kiro",scope:"KIRO_API_KEY")}
    static var hasKiroKey:Bool {kiroKey.exists}
    static func setKiroKey(_ value:String)throws {try kiroKey.set(value)}
    static func kiroAPIKey() throws -> String? {try kiroKey.get()}
    private static var cursorKey: AgentCredential { AgentCredential(account: "cursor", scope: "CURSOR_API_KEY") }
    static var hasCursorKey: Bool { cursorKey.exists }
    static func setCursorKey(_ value: String) throws { try cursorKey.set(value) }
    static func cursorAPIKey() throws -> String? { try cursorKey.get() }

    // Import only names and safe endpoints. No launch commands, environment,
    // headers, embedded tokens, activation state or inherited permissions.
    static func importServers(_ text: String) throws -> [MCPServer] {
        guard text.utf8.count <= 1_048_576 else { throw AgentError.tooLarge }
        typealias Object = [String: Any]
        var entries = [(String, String)]()
        if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
            let config = json as? Object
            let inner = config?["mcpServers"] ?? config?["mcp_servers"] ?? config?["servers"] ?? json
            func append(_ name: String, _ record: Object) {
                entries.append((name, record["command"] != nil ? "" : (record["url"] as? String ?? record["serverUrl"] as? String ?? "")))
            }
            if let list = inner as? [Object] {
                for item in list { append(item["name"] as? String ?? "MCP", item) }
            } else if let map = inner as? Object {
                if map["url"] != nil || map["command"] != nil { append(map["name"] as? String ?? "MCP", map) }
                else {
                    for key in map.keys.sorted() {
                        if let item = map[key] as? Object, item["url"] != nil || item["command"] != nil || item["serverUrl"] != nil {
                            append(key, item)
                        }
                    }
                }
            }
        } else {
            // Conservative subsets: [mcp_servers.name] TOML and mcpServers: maps in YAML.
            var current: Int?, yaml = false
            let quotes = CharacterSet(charactersIn: "\"'")
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                if line.hasPrefix("[") {
                    current = nil
                    yaml = false
                    if line.hasPrefix("[mcp_servers."), let end = line.firstIndex(of: "]") {
                        let key = String(line[..<end].dropFirst(13)).trimmingCharacters(in: quotes)
                        if !key.contains(".") { entries.append((key, "")); current = entries.count - 1 }
                    }
                } else if raw == line && line.hasSuffix(":") {
                    current = nil
                    yaml = ["mcpServers:", "mcp_servers:", "servers:"].contains(line)
                } else if yaml && raw.hasPrefix("  ") && !raw.hasPrefix("   ") && line.hasSuffix(":") {
                    entries.append((String(line.dropLast()).trimmingCharacters(in: quotes), ""))
                    current = entries.count - 1
                } else if let index = current {
                    if yaml && (!raw.hasPrefix("    ") || raw.hasPrefix("     ")) { continue }
                    let pair = line.split(separator: yaml ? ":" : "=", maxSplits: 1)
                    guard pair.count == 2 else { continue }
                    let key = pair[0].trimmingCharacters(in: .whitespaces)
                    if key == "command" { current = nil; entries[index].1 = ""; continue }
                    if key == "url" || key == "serverUrl" {
                        let rawURL = pair[1].trimmingCharacters(in: .whitespaces)
                        let value = rawURL.components(separatedBy: " #")[0].trimmingCharacters(in: .whitespaces)
                        entries[index].1 = value.trimmingCharacters(in: quotes)
                    }
                }
            }
        }
        guard !entries.isEmpty, entries.count <= 100 else { throw AgentError.invalidConfig }
        return entries.map { name, address in
            var server = MCPServer()
            server.name = name.range(of: #"^[\p{L}\p{N} ._-]{1,80}$"#, options: .regularExpression) != nil &&
                !MCPServer.sensitive(name) ? name : "MCP"
            server.url = address
            if server.endpoint == nil {
                server.url = ""
                server.importNote = "Вкажіть безпечну HTTP(S)-адресу MCP вручну. Команди stdio та секрети пропущено."
            } else {
                server.importNote = "Секрети й заголовки пропущено. Перевірте адресу перед активацією."
            }
            return server
        }
    }
}
