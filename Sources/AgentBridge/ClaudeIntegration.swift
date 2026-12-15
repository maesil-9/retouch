import Foundation
import RetouchIPC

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
        case .invalidJSON(let p, let d): String(localized: "\(p) 파일이 올바른 JSON이 아니라서 고치지 않았습니다 (\(d))")
        case .unexpectedStructure(let p, let d): String(localized: "\(p) 파일의 구조가 예상과 달라 고치지 않았습니다: \(d)")
        case .conflictingMCPServer(let p, let c): String(localized: "\(p)에 이름이 retouch인 다른 MCP 서버(\(c))가 이미 있어 바꾸지 않았습니다")
        case .io(let p, let d): String(localized: "\(p) 파일을 읽거나 쓸 수 없습니다: \(d)")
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

    /// 도구 실행 전(PreToolUse), 권한 요청(PermissionRequest), 알림(Notification), 멈춤(Stop) 훅을 넣는다. 이미 있으면 지금 경로로 고친다
    public static func installHook(settingsURL: URL = defaultSettingsURL, cliPath: String = cliPath) throws {
        try installGroupedHooks(fileURL: settingsURL, specs: claudeHookSpecs, cliPath: cliPath, agent: .claude)
    }

    /// 모든 훅 이벤트에서 Retouch 훅만 뺀다
    public static func uninstallHook(settingsURL: URL = defaultSettingsURL) throws {
        try uninstallGroupedHooks(fileURL: settingsURL)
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
            throw ClaudeIntegrationError.unexpectedStructure(path: claudeJSONURL.path, detail: String(localized: "최상위가 객체가 아닙니다"))
        }
        var root = file.value
        var servers = root["mcpServers"] ?? .object([])
        guard case .object = servers else {
            throw ClaudeIntegrationError.unexpectedStructure(path: claudeJSONURL.path, detail: String(localized: "mcpServers가 객체가 아닙니다"))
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

    /// 훅 이벤트 하나: 설정 파일의 열쇠, `retouch hook` 뒤에 붙는 이름, 맞출 도구, 제한 시간(초)
    struct HookSpec: Sendable {
        var key: String
        var event: String
        var matcher: String?
        var timeout: Int?
    }

    static let claudeHookSpecs = [
        HookSpec(key: "PreToolUse", event: "pre-tool-use", matcher: "*", timeout: hookTimeout),
        // 사람에게 물을 호출에만 돈다. 답이 없으면 출력 없이 끝나 원래 확인 창이 뜬다
        HookSpec(key: "PermissionRequest", event: "permission-request", matcher: "*", timeout: hookTimeout),
        HookSpec(key: "Notification", event: "notification", matcher: nil, timeout: 10),
        HookSpec(key: "Stop", event: "stop", matcher: nil, timeout: 10),
    ]

    static func hookCommand(cliPath: String, event: String = "pre-tool-use", agent: AgentKind = .claude) -> String {
        shellQuoted(cliPath) + " hook " + event + (agent == .claude ? "" : " --agent " + agent.rawValue)
    }

    static func hookEntry(cliPath: String, event: String = "pre-tool-use", agent: AgentKind = .claude,
                          timeout: Int? = hookTimeout) -> JSONValue {
        var m = [JSONMember("type", .string("command")),
                 JSONMember("command", .string(hookCommand(cliPath: cliPath, event: event, agent: agent)))]
        if let timeout { m.append(JSONMember("timeout", .int(timeout))) }
        return .object(m)
    }

    static func hookGroup(cliPath: String) -> JSONValue {
        .object([JSONMember("matcher", .string("*")), JSONMember("hooks", .array([hookEntry(cliPath: cliPath)]))])
    }

    static func hookGroup(_ spec: HookSpec, cliPath: String, agent: AgentKind) -> JSONValue {
        var m: [JSONMember] = []
        if let matcher = spec.matcher { m.append(JSONMember("matcher", .string(matcher))) }
        m.append(JSONMember("hooks", .array([hookEntry(cliPath: cliPath, event: spec.event, agent: agent, timeout: spec.timeout)])))
        return .object(m)
    }

    /// hooks 객체 안의 이벤트별 묶음에 Retouch 훅을 넣는다. 바뀐 것이 있으면 true
    static func installGroups(_ hooks: inout JSONValue, specs: [HookSpec], cliPath: String, agent: AgentKind,
                              path: String, prefix: String = "hooks") throws -> Bool {
        var changed = false
        for spec in specs {
            let arr = hooks[spec.key] ?? .array([])
            guard let groups = arr.elements else {
                throw ClaudeIntegrationError.unexpectedStructure(path: path, detail: String(localized: "\(prefix).\(spec.key)가 배열이 아닙니다"))
            }
            let entry = hookEntry(cliPath: cliPath, event: spec.event, agent: agent, timeout: spec.timeout)
            let found = retouchHooks(in: groups)
            if found.count == 1, found[0].entry == entry, found[0].matcher == spec.matcher { continue }
            var kept = removingRetouchHooks(from: groups).groups
            kept.append(hookGroup(spec, cliPath: cliPath, agent: agent))
            hooks.set(spec.key, .array(kept))
            changed = true
        }
        return changed
    }

    /// hooks 객체의 모든 이벤트에서 Retouch 훅을 뺀다. 비게 된 이벤트는 지운다. 뺀 개수
    static func removeGroups(_ hooks: inout JSONValue) -> Int {
        var removed = 0
        for key in (hooks.members ?? []).map(\.key) {
            guard let groups = hooks[key]?.elements else { continue }
            let r = removingRetouchHooks(from: groups)
            guard r.removed > 0 else { continue }
            removed += r.removed
            if r.groups.isEmpty { hooks.remove(key) } else { hooks.set(key, .array(r.groups)) }
        }
        return removed
    }

    /// {"hooks": {이벤트: [묶음]}} 꼴의 파일 (Claude Code, Codex CLI)
    static func installGroupedHooks(fileURL: URL, specs: [HookSpec], cliPath: String, agent: AgentKind) throws {
        var file = try SettingsFile.load(fileURL)
        guard case .object = file.value else {
            throw ClaudeIntegrationError.unexpectedStructure(path: fileURL.path, detail: String(localized: "최상위가 객체가 아닙니다"))
        }
        var root = file.value
        var hooks = root["hooks"] ?? .object([])
        guard case .object = hooks else {
            throw ClaudeIntegrationError.unexpectedStructure(path: fileURL.path, detail: String(localized: "hooks가 객체가 아닙니다"))
        }
        guard try installGroups(&hooks, specs: specs, cliPath: cliPath, agent: agent, path: fileURL.path) else { return }
        root.set("hooks", hooks)
        file.value = root
        try file.save()
    }

    static func uninstallGroupedHooks(fileURL: URL) throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        var file = try SettingsFile.load(fileURL)
        var root = file.value
        guard var hooks = root["hooks"], case .object = hooks else { return }
        guard removeGroups(&hooks) > 0 else { return }
        if hooks.members?.isEmpty == true { root.remove("hooks") } else { root.set("hooks", hooks) }
        file.value = root
        try file.save()
    }

    /// 이벤트마다 지금 경로의 Retouch 훅이 하나씩 있는지
    static func groupsCurrent(_ hooks: JSONValue?, specs: [HookSpec], cliPath: String, agent: AgentKind) -> Bool {
        specs.allSatisfy { spec in
            guard let groups = hooks?[spec.key]?.elements else { return false }
            let found = retouchHooks(in: groups)
            return found.count == 1 && found[0].command == hookCommand(cliPath: cliPath, event: spec.event, agent: agent)
        }
    }

    /// 어느 이벤트에든 Retouch 훅이 있는지
    static func anyRetouchHook(_ hooks: JSONValue?) -> Bool {
        (hooks?.members ?? []).contains { !retouchHooks(in: $0.value.elements ?? []).isEmpty }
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

    static let hookEvents = ["pre-tool-use", "permission-request", "notification", "stop"]

    /// "…/retouch hook <이벤트> [--agent 종류]" 꼴인지 (경로가 따옴표로 감싸여 있어도)
    static func isRetouchHookCommand(_ command: String) -> Bool {
        var rest = command.trimmingCharacters(in: .whitespaces)
        if let r = rest.range(of: #"\s+--agent\s+[a-z]+$"#, options: .regularExpression) { rest = String(rest[..<r.lowerBound]) }
        guard let event = hookEvents.first(where: { rest.hasSuffix(" hook " + $0) }) else { return false }
        var exe = String(rest.dropLast(" hook ".count + event.count)).trimmingCharacters(in: .whitespaces)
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
