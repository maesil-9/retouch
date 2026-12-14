import Foundation

/// Claude Code 훅과 MCP 서버 등록. 앱의 설정 화면과 `retouch` 명령줄 도구가 함께 쓴다.
public enum HookInstallState: Equatable, Sendable {
    case notInstalled
    /// 사용자 설정(~/.claude/settings.json)에 Retouch 훅이 있다
    case installed(command: String)
    /// 관리형 설정(/Library/Application Support/ClaudeCode/managed-settings.json)에 있다
    case managed(command: String)
}

public enum ClaudeIntegrationError: Error, LocalizedError, Equatable {
    /// 파일이 JSON이 아니다. 덮어쓰지 않는다
    case invalidJSON(path: String, detail: String)
    /// JSON이지만 예상한 모양이 아니다 (예: hooks가 객체가 아님)
    case unexpectedStructure(path: String, detail: String)
    /// 다른 프로그램이 이미 "retouch"라는 이름으로 MCP 서버를 등록했다
    case conflictingMCPServer(path: String, command: String)
    case io(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let p, let d): "\(p) 파일이 올바른 JSON이 아니라서 고치지 않았습니다 (\(d))"
        case .unexpectedStructure(let p, let d): "\(p) 파일의 구조가 예상과 달라 고치지 않았습니다: \(d)"
        case .conflictingMCPServer(let p, let c): "\(p)에 이름이 retouch인 다른 MCP 서버(\(c))가 이미 있어 바꾸지 않았습니다"
        case .io(let p, let d): "\(p) 파일을 읽거나 쓸 수 없습니다: \(d)"
        }
    }
}

public enum ClaudeIntegration {
    public static var defaultSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    /// 번들 안 retouch 명령줄 도구의 절대 경로
    public static var cliPath: String {
        let fm = FileManager.default
        let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/retouch").path
        if fm.isExecutableFile(atPath: exe) { return exe }
        // 명령줄 도구 자신이 부른 경우 (심볼릭 링크는 실제 위치로)
        if let me = Bundle.main.executableURL?.resolvingSymlinksInPath(), me.lastPathComponent == "retouch",
           fm.isExecutableFile(atPath: me.path) {
            return me.path
        }
        return "/Applications/Retouch.app/Contents/MacOS/retouch"
    }

    public static func hookState(settingsURL: URL = defaultSettingsURL) -> HookInstallState {
        hookState(settingsURL: settingsURL, managedSettingsURL: managedSettingsURL)
    }

    public static func installHook(settingsURL: URL = defaultSettingsURL, cliPath: String = cliPath) throws {
        var file = try SettingsFile.load(settingsURL)
        guard case .object = file.value else {
            throw ClaudeIntegrationError.unexpectedStructure(path: settingsURL.path, detail: "최상위가 객체가 아닙니다")
        }
        var root = file.value
        var hooks = root["hooks"] ?? .object([])
        guard case .object = hooks else {
            throw ClaudeIntegrationError.unexpectedStructure(path: settingsURL.path, detail: "hooks가 객체가 아닙니다")
        }
        let pre = hooks["PreToolUse"] ?? .array([])
        guard let groups = pre.elements else {
            throw ClaudeIntegrationError.unexpectedStructure(path: settingsURL.path, detail: "hooks.PreToolUse가 배열이 아닙니다")
        }

        let entry = hookEntry(cliPath: cliPath)
        let found = retouchHooks(in: groups)
        if found.count == 1, found[0].entry == entry, found[0].matcher == "*" { return }

        var kept = removingRetouchHooks(from: groups).groups
        kept.append(hookGroup(cliPath: cliPath))
        hooks.set("PreToolUse", .array(kept))
        root.set("hooks", hooks)
        file.value = root
        try file.save()
    }

    public static func uninstallHook(settingsURL: URL = defaultSettingsURL) throws {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return }
        var file = try SettingsFile.load(settingsURL)
        var root = file.value
        guard var hooks = root["hooks"], case .object = hooks, let groups = hooks["PreToolUse"]?.elements else { return }
        let (kept, removed) = removingRetouchHooks(from: groups)
        guard removed > 0 else { return }
        if kept.isEmpty {
            hooks.remove("PreToolUse")
        } else {
            hooks.set("PreToolUse", .array(kept))
        }
        if hooks.members?.isEmpty == true {
            root.remove("hooks")
        } else {
            root.set("hooks", hooks)
        }
        file.value = root
        try file.save()
    }

    /// 관리자 권한으로 넣을 관리형 설정 조각
    public static func managedSettingsSnippet(cliPath: String = cliPath) -> String {
        JSONValue.object([
            JSONMember("hooks", .object([JSONMember("PreToolUse", .array([hookGroup(cliPath: cliPath)]))])),
        ]).serialized(pretty: true)
    }

    public static func mcpInstalled() -> Bool { mcpInstalled(claudeJSONURL: defaultClaudeJSONURL) }

    public static func installMCP(cliPath: String = cliPath) throws {
        try installMCP(claudeJSONURL: defaultClaudeJSONURL, cliPath: cliPath)
    }

    public static func uninstallMCP() throws { try uninstallMCP(claudeJSONURL: defaultClaudeJSONURL) }

    // MARK: - 경로를 주입할 수 있는 내부 구현 (테스트용)

    /// Claude Code의 관리형 설정. 관리자만 고칠 수 있어 에이전트가 훅을 지우지 못한다. 읽기만 한다
    static let managedSettingsURL = URL(fileURLWithPath: "/Library/Application Support/ClaudeCode/managed-settings.json")

    /// Claude Code가 사용자 범위 MCP 서버를 두는 파일
    static var defaultClaudeJSONURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
    }

    static let mcpServerName = "retouch"
    static let hookTimeout = 120

    static func hookState(settingsURL: URL, managedSettingsURL: URL) -> HookInstallState {
        if let managed = try? SettingsFile.load(managedSettingsURL),
           let groups = managed.value["hooks"]?["PreToolUse"]?.elements,
           let first = retouchHooks(in: groups).first {
            return .managed(command: first.command)
        }
        if let user = try? SettingsFile.load(settingsURL),
           let groups = user.value["hooks"]?["PreToolUse"]?.elements,
           let first = retouchHooks(in: groups).first {
            return .installed(command: first.command)
        }
        return .notInstalled
    }

    static func mcpInstalled(claudeJSONURL: URL) -> Bool {
        guard let file = try? SettingsFile.load(claudeJSONURL),
              let entry = file.value["mcpServers"]?[mcpServerName],
              let command = entry["command"]?.stringValue else { return false }
        return isRetouchExecutable(command) && entry["args"] == .array([.string("mcp")])
    }

    static func installMCP(claudeJSONURL: URL, cliPath: String) throws {
        var file = try SettingsFile.load(claudeJSONURL, newFilePermissions: 0o600)
        guard case .object = file.value else {
            throw ClaudeIntegrationError.unexpectedStructure(path: claudeJSONURL.path, detail: "최상위가 객체가 아닙니다")
        }
        var root = file.value
        var servers = root["mcpServers"] ?? .object([])
        guard case .object = servers else {
            throw ClaudeIntegrationError.unexpectedStructure(path: claudeJSONURL.path, detail: "mcpServers가 객체가 아닙니다")
        }
        let desired = mcpEntry(cliPath: cliPath)
        if let existing = servers[mcpServerName] {
            if existing == desired { return }
            let cmd = existing["command"]?.stringValue ?? existing.serialized()
            guard isRetouchExecutable(cmd) else {
                throw ClaudeIntegrationError.conflictingMCPServer(path: claudeJSONURL.path, command: cmd)
            }
        }
        servers.set(mcpServerName, desired)
        root.set("mcpServers", servers)
        file.value = root
        try file.save()
    }

    static func uninstallMCP(claudeJSONURL: URL) throws {
        guard FileManager.default.fileExists(atPath: claudeJSONURL.path) else { return }
        var file = try SettingsFile.load(claudeJSONURL)
        var root = file.value
        guard var servers = root["mcpServers"], case .object = servers, let existing = servers[mcpServerName] else { return }
        // 이름만 같은 남의 서버는 건드리지 않는다
        guard let cmd = existing["command"]?.stringValue, isRetouchExecutable(cmd) else { return }
        servers.remove(mcpServerName)
        root.set("mcpServers", servers)
        file.value = root
        try file.save()
    }

    // MARK: - 훅 항목

    static func hookCommand(cliPath: String) -> String { shellQuoted(cliPath) + " hook pre-tool-use" }

    static func hookEntry(cliPath: String) -> JSONValue {
        .object([
            JSONMember("type", .string("command")),
            JSONMember("command", .string(hookCommand(cliPath: cliPath))),
            JSONMember("timeout", .int(hookTimeout)),
        ])
    }

    static func hookGroup(cliPath: String) -> JSONValue {
        .object([JSONMember("matcher", .string("*")), JSONMember("hooks", .array([hookEntry(cliPath: cliPath)]))])
    }

    static func mcpEntry(cliPath: String) -> JSONValue {
        .object([
            JSONMember("type", .string("stdio")),
            JSONMember("command", .string(cliPath)),
            JSONMember("args", .array([.string("mcp")])),
        ])
    }

    /// 셸이 그대로 읽을 수 있게 필요할 때만 작은따옴표로 감싼다 (Claude Code는 훅 명령을 셸로 실행한다)
    static func shellQuoted(_ s: String) -> String {
        let safe = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+:@%,=")
        if !s.isEmpty, s.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func isRetouchExecutable(_ path: String) -> Bool { path.hasSuffix("/retouch") }

    /// "…/retouch hook pre-tool-use" 꼴인지 (경로가 따옴표로 감싸여 있어도)
    static func isRetouchHookCommand(_ command: String) -> Bool {
        guard let r = command.range(of: "hook pre-tool-use", options: .backwards) else { return false }
        var exe = command[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        if exe.count >= 2, let f = exe.first, f == "'" || f == "\"", exe.last == f {
            exe = String(exe.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
        }
        return isRetouchExecutable(exe)
    }

    struct FoundHook {
        var groupIndex: Int
        var matcher: String?
        var entry: JSONValue
        var command: String
    }

    static func retouchHooks(in groups: [JSONValue]) -> [FoundHook] {
        var out: [FoundHook] = []
        for (gi, g) in groups.enumerated() {
            guard let entries = g["hooks"]?.elements else { continue }
            for e in entries {
                if let cmd = e["command"]?.stringValue, isRetouchHookCommand(cmd) {
                    out.append(FoundHook(groupIndex: gi, matcher: g["matcher"]?.stringValue, entry: e, command: cmd))
                }
            }
        }
        return out
    }

    /// Retouch 훅 항목을 빼고, 그 때문에 비게 된 묶음은 지운다. 다른 훅은 그대로 둔다
    static func removingRetouchHooks(from groups: [JSONValue]) -> (groups: [JSONValue], removed: Int) {
        var out: [JSONValue] = []
        var removed = 0
        for g in groups {
            guard let entries = g["hooks"]?.elements else { out.append(g); continue }
            let kept = entries.filter { e in
                guard let cmd = e["command"]?.stringValue else { return true }
                return !isRetouchHookCommand(cmd)
            }
            let n = entries.count - kept.count
            if n == 0 { out.append(g); continue }
            removed += n
            if kept.isEmpty { continue }
            var ng = g
            ng.set("hooks", .array(kept))
            out.append(ng)
        }
        return (out, removed)
    }
}

/// 사용자 JSON 설정 파일 하나. 읽은 모양(키 순서, 숫자 원문, 끝 줄바꿈, 권한)을 지켜 다시 쓰고,
/// 바꾸기 전에 .bak을 남긴다.
struct SettingsFile {
    /// 심볼릭 링크를 따라간 실제 파일 (점 파일 관리 도구가 링크로 두는 경우)
    let url: URL
    var value: JSONValue
    let original: Data?
    let trailingNewline: Bool
    let permissions: Int?

    static func load(_ requested: URL, newFilePermissions: Int? = nil) throws -> SettingsFile {
        let url = requested.resolvingSymlinksInPath()
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return SettingsFile(url: url, value: .object([]), original: nil, trailingNewline: true, permissions: newFilePermissions)
        }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw ClaudeIntegrationError.io(path: url.path, detail: error.localizedDescription)
        }
        let perms = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        let text = String(decoding: data, as: UTF8.self)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return SettingsFile(url: url, value: .object([]), original: data, trailingNewline: true, permissions: perms)
        }
        let v: JSONValue
        do { v = try JSONParser.parse(data) } catch {
            throw ClaudeIntegrationError.invalidJSON(path: url.path, detail: String(describing: error))
        }
        return SettingsFile(url: url, value: v, original: data, trailingNewline: data.last == 0x0A, permissions: perms)
    }

    var backupURL: URL { url.appendingPathExtension("bak") }

    func save() throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let original {
                try original.write(to: backupURL, options: .atomic)
                if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: backupURL.path) }
            }
            var text = value.serialized(pretty: true)
            if trailingNewline { text += "\n" }
            try Data(text.utf8).write(to: url, options: .atomic)
            if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path) }
        } catch let e as ClaudeIntegrationError {
            throw e
        } catch {
            throw ClaudeIntegrationError.io(path: url.path, detail: error.localizedDescription)
        }
    }
}
