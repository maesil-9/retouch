import Foundation
import RetouchIPC

/// Claude Code 말고 다른 코딩 에이전트 연결. 도구 실행 전 훅, 할 일을 마쳤을 때 훅, MCP 서버를 그 에이전트의
/// 사용자 설정 파일에 넣는다. Retouch가 넣은 항목만 고치고 지운다.
///
/// - Codex CLI: ~/.codex/hooks.json (PreToolUse, Stop), ~/.codex/config.toml의 [mcp_servers.retouch]
/// - Grok Build(옛 Cursor) 데스크톱 앱: ~/.cursor/hooks.json (version 1, preToolUse, stop), ~/.cursor/mcp.json.
///   이름이 바뀐 뒤에도 설정 파일 위치는 그대로다. 터미널 앱(grok)은 ~/.grok의 다른 형식을 써서 다루지 않는다
/// - Antigravity CLI: ~/.gemini/config/hooks.json의 "retouch" 묶음 (PreToolUse, Stop), ~/.gemini/config/mcp_config.json
public enum OtherAgents {
    public static let supported: [AgentKind] = [.codex, .cursor, .antigravity]

    public struct Status: Equatable, Sendable {
        public var kind: ClaudeConnection.Kind
        /// 이 맥에서 그 에이전트를 쓴 흔적(설정 폴더)이 있는지
        public var found: Bool
        /// 훅을 넣는 파일과 MCP를 넣는 파일 (화면에 보여 준다)
        public var hooksFile: String
        public var mcpFile: String
    }

    public static func status(_ agent: AgentKind, cliPath: String = ClaudeIntegration.cliPath) -> Status {
        status(agent, home: FileManager.default.homeDirectoryForCurrentUser, cliPath: cliPath, codexHome: codexHomeFromEnvironment)
    }

    public static func connect(_ agent: AgentKind, cliPath: String = ClaudeIntegration.cliPath) throws {
        try connect(agent, home: FileManager.default.homeDirectoryForCurrentUser, cliPath: cliPath, codexHome: codexHomeFromEnvironment)
    }

    public static func disconnect(_ agent: AgentKind) throws {
        try disconnect(agent, home: FileManager.default.homeDirectoryForCurrentUser, codexHome: codexHomeFromEnvironment)
    }

    /// Codex CLI는 CODEX_HOME이 있으면 그 폴더를 쓴다 (앱은 보통 이 값을 모른다)
    static var codexHomeFromEnvironment: URL? {
        ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// 연결한 뒤 사람이 그 에이전트에서 할 일
    public static func afterConnectNote(_ agent: AgentKind) -> String {
        switch agent {
        case .codex: String(localized: "Codex를 다시 시작한 뒤 /hooks에서 Retouch 훅을 신뢰하도록 허용하세요. 허용하기 전에는 훅이 돌지 않습니다.")
        case .cursor: String(localized: "Grok Build를 다시 시작하세요.")
        case .antigravity: String(localized: "Antigravity CLI를 다시 시작하세요.")
        case .claude: String(localized: "Claude Code를 다시 시작하세요.")
        }
    }

    // MARK: - 경로

    struct Paths {
        var folder: URL
        var hooks: URL
        var mcp: URL
    }

    static func paths(_ agent: AgentKind, home: URL, codexHome: URL? = nil) -> Paths {
        switch agent {
        case .codex:
            let dir = codexHome ?? home.appendingPathComponent(".codex", isDirectory: true)
            return Paths(folder: dir, hooks: dir.appendingPathComponent("hooks.json"), mcp: dir.appendingPathComponent("config.toml"))
        case .cursor:
            let dir = home.appendingPathComponent(".cursor", isDirectory: true)
            return Paths(folder: dir, hooks: dir.appendingPathComponent("hooks.json"), mcp: dir.appendingPathComponent("mcp.json"))
        case .antigravity:
            let dir = home.appendingPathComponent(".gemini/config", isDirectory: true)
            return Paths(folder: home.appendingPathComponent(".gemini", isDirectory: true),
                         hooks: dir.appendingPathComponent("hooks.json"), mcp: dir.appendingPathComponent("mcp_config.json"))
        case .claude:
            let dir = home.appendingPathComponent(".claude", isDirectory: true)
            return Paths(folder: dir, hooks: dir.appendingPathComponent("settings.json"), mcp: home.appendingPathComponent(".claude.json"))
        }
    }

    static func display(_ url: URL, home: URL) -> String {
        let p = url.path
        return p.hasPrefix(home.path + "/") ? "~" + p.dropFirst(home.path.count) : p
    }

    // MARK: - 훅 이벤트

    static let codexSpecs = [
        ClaudeIntegration.HookSpec(key: "PreToolUse", event: "pre-tool-use", matcher: nil, timeout: ClaudeIntegration.hookTimeout),
        ClaudeIntegration.HookSpec(key: "Stop", event: "stop", matcher: nil, timeout: 10),
    ]
    static let antigravitySpecs = [
        ClaudeIntegration.HookSpec(key: "PreToolUse", event: "pre-tool-use", matcher: nil, timeout: ClaudeIntegration.hookTimeout),
        ClaudeIntegration.HookSpec(key: "Stop", event: "stop", matcher: nil, timeout: 10),
    ]
    /// Grok Build(옛 Cursor)는 묶음 없이 이벤트마다 명령 목록을 둔다
    static let cursorEvents = [("preToolUse", "pre-tool-use"), ("stop", "stop")]
    static let antigravityGroup = "retouch"

    // MARK: - 상태

    static func status(_ agent: AgentKind, home: URL, cliPath: String, codexHome: URL? = nil) -> Status {
        let p = paths(agent, home: home, codexHome: codexHome)
        let fm = FileManager.default
        let found = fm.fileExists(atPath: p.folder.path)
        let hook = hookState(agent, p: p, cliPath: cliPath)
        let mcp = mcpCommand(agent, p: p)
        let kind: ClaudeConnection.Kind
        switch (hook, mcp) {
        case (.missing, nil): kind = .notConnected
        case (.missing, _), (_, nil): kind = .partial
        case (.current, let m?) where m == cliPath: kind = .connected
        default: kind = .stale
        }
        return Status(kind: kind, found: found, hooksFile: display(p.hooks, home: home), mcpFile: display(p.mcp, home: home))
    }

    enum HookPresence { case missing, current, other }

    static func hookState(_ agent: AgentKind, p: Paths, cliPath: String) -> HookPresence {
        guard let root = (try? SettingsFile.load(p.hooks))?.value else { return .missing }
        switch agent {
        case .codex:
            let hooks = root["hooks"]
            if ClaudeIntegration.groupsCurrent(hooks, specs: codexSpecs, cliPath: cliPath, agent: agent) { return .current }
            return ClaudeIntegration.anyRetouchHook(hooks) ? .other : .missing
        case .antigravity:
            let group = root[antigravityGroup]
            if ClaudeIntegration.groupsCurrent(group, specs: antigravitySpecs, cliPath: cliPath, agent: agent) { return .current }
            return ClaudeIntegration.anyRetouchHook(group) ? .other : .missing
        case .cursor:
            let hooks = root["hooks"]
            let current = cursorEvents.allSatisfy { key, event in
                let cmds = (hooks?[key]?.elements ?? []).compactMap { $0["command"]?.stringValue }
                    .filter(ClaudeIntegration.isRetouchHookCommand)
                return cmds == [ClaudeIntegration.hookCommand(cliPath: cliPath, event: event, agent: .cursor)]
            }
            if current { return .current }
            let any = (hooks?.members ?? []).contains { m in
                (m.value.elements ?? []).contains { ($0["command"]?.stringValue).map(ClaudeIntegration.isRetouchHookCommand) ?? false }
            }
            return any ? .other : .missing
        case .claude:
            return .missing
        }
    }

    static func mcpCommand(_ agent: AgentKind, p: Paths) -> String? {
        switch agent {
        case .codex:
            guard let text = try? String(contentsOf: p.mcp, encoding: .utf8),
                  let cmd = CodexTOML.retouchCommand(in: text), ClaudeIntegration.isRetouchExecutable(cmd) else { return nil }
            return cmd
        case .cursor, .antigravity:
            return ClaudeIntegration.mcpCommand(claudeJSONURL: p.mcp)
        case .claude:
            return nil
        }
    }

    // MARK: - 연결과 해제

    static func connect(_ agent: AgentKind, home: URL, cliPath: String, codexHome: URL? = nil) throws {
        let p = paths(agent, home: home, codexHome: codexHome)
        switch agent {
        case .codex:
            // 고치기 어려운 TOML을 먼저 해서, 거기서 멈추면 아무것도 바뀌지 않게 한다
            try CodexTOML.install(url: p.mcp, cliPath: cliPath)
            try ClaudeIntegration.installGroupedHooks(fileURL: p.hooks, specs: codexSpecs, cliPath: cliPath, agent: .codex)
        case .cursor:
            try installCursorHooks(url: p.hooks, cliPath: cliPath)
            try installJSONMCP(url: p.mcp, entry: ClaudeIntegration.mcpEntry(cliPath: cliPath))
        case .antigravity:
            try installAntigravityHooks(url: p.hooks, cliPath: cliPath)
            try installJSONMCP(url: p.mcp, entry: .object([
                JSONMember("command", .string(cliPath)),
                JSONMember("args", .array([.string("mcp")])),
            ]))
        case .claude:
            try ClaudeIntegration.connect(cliPath: cliPath)
        }
    }

    static func disconnect(_ agent: AgentKind, home: URL, codexHome: URL? = nil) throws {
        let p = paths(agent, home: home, codexHome: codexHome)
        switch agent {
        case .codex:
            try ClaudeIntegration.uninstallGroupedHooks(fileURL: p.hooks)
            try CodexTOML.uninstall(url: p.mcp)
        case .cursor:
            try uninstallCursorHooks(url: p.hooks)
            try ClaudeIntegration.uninstallMCP(claudeJSONURL: p.mcp)
        case .antigravity:
            try uninstallAntigravityHooks(url: p.hooks)
            try ClaudeIntegration.uninstallMCP(claudeJSONURL: p.mcp)
        case .claude:
            try ClaudeIntegration.disconnect()
        }
    }

    /// {"mcpServers": {"retouch": …}} 꼴 (Grok Build, Antigravity). 이름이 같은 남의 서버는 건드리지 않는다
    static func installJSONMCP(url: URL, entry: JSONValue) throws {
        var file = try SettingsFile.load(url, newFilePermissions: 0o600)
        guard case .object = file.value else {
            throw ClaudeIntegrationError.unexpectedStructure(path: url.path, detail: String(localized: "최상위가 객체가 아닙니다"))
        }
        var root = file.value
        var servers = root["mcpServers"] ?? .object([])
        guard case .object = servers else {
            throw ClaudeIntegrationError.unexpectedStructure(path: url.path, detail: String(localized: "mcpServers가 객체가 아닙니다"))
        }
        if let existing = servers[ClaudeIntegration.mcpServerName] {
            if existing == entry { return }
            let cmd = existing["command"]?.stringValue ?? existing.serialized()
            guard ClaudeIntegration.isRetouchExecutable(cmd) else {
                throw ClaudeIntegrationError.conflictingMCPServer(path: url.path, command: cmd)
            }
        }
        servers.set(ClaudeIntegration.mcpServerName, entry)
        root.set("mcpServers", servers)
        file.value = root
        try file.save()
    }

    // MARK: Grok Build(옛 Cursor) 훅

    static func installCursorHooks(url: URL, cliPath: String) throws {
        var file = try SettingsFile.load(url)
        guard case .object = file.value else {
            throw ClaudeIntegrationError.unexpectedStructure(path: url.path, detail: String(localized: "최상위가 객체가 아닙니다"))
        }
        var root = file.value
        var hooks = root["hooks"] ?? .object([])
        guard case .object = hooks else {
            throw ClaudeIntegrationError.unexpectedStructure(path: url.path, detail: String(localized: "hooks가 객체가 아닙니다"))
        }
        var changed = false
        if root["version"] == nil {
            root.set("version", .int(1))
            changed = true
        }
        for (key, event) in cursorEvents {
            let arr = hooks[key] ?? .array([])
            guard let entries = arr.elements else {
                throw ClaudeIntegrationError.unexpectedStructure(path: url.path, detail: String(localized: "hooks.\(key)가 배열이 아닙니다"))
            }
            let want = JSONValue.object([JSONMember("command",
                                                    .string(ClaudeIntegration.hookCommand(cliPath: cliPath, event: event, agent: .cursor)))])
            let ours = entries.filter { ($0["command"]?.stringValue).map(ClaudeIntegration.isRetouchHookCommand) ?? false }
            if ours == [want] { continue }
            var kept = entries.filter { !(($0["command"]?.stringValue).map(ClaudeIntegration.isRetouchHookCommand) ?? false) }
            kept.append(want)
            hooks.set(key, .array(kept))
            changed = true
        }
        guard changed else { return }
        root.set("hooks", hooks)
        file.value = root
        try file.save()
    }

    static func uninstallCursorHooks(url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var file = try SettingsFile.load(url)
        var root = file.value
        guard var hooks = root["hooks"], case .object = hooks else { return }
        var removed = 0
        for key in (hooks.members ?? []).map(\.key) {
            guard let entries = hooks[key]?.elements else { continue }
            let kept = entries.filter { !(($0["command"]?.stringValue).map(ClaudeIntegration.isRetouchHookCommand) ?? false) }
            guard kept.count != entries.count else { continue }
            removed += entries.count - kept.count
            if kept.isEmpty { hooks.remove(key) } else { hooks.set(key, .array(kept)) }
        }
        guard removed > 0 else { return }
        root.set("hooks", hooks)
        file.value = root
        try file.save()
    }

    // MARK: Antigravity 훅

    static func installAntigravityHooks(url: URL, cliPath: String) throws {
        var file = try SettingsFile.load(url)
        guard case .object = file.value else {
            throw ClaudeIntegrationError.unexpectedStructure(path: url.path, detail: String(localized: "최상위가 객체가 아닙니다"))
        }
        var root = file.value
        var group = root[antigravityGroup] ?? .object([])
        guard case .object = group else {
            throw ClaudeIntegrationError.unexpectedStructure(path: url.path, detail: String(localized: "\(antigravityGroup)가 객체가 아닙니다"))
        }
        // 같은 이름의 묶음에 남의 훅이 있으면 건드리지 않는다
        for m in group.members ?? [] {
            guard let groups = m.value.elements else { continue }
            for g in groups {
                for e in g["hooks"]?.elements ?? [] {
                    if let c = e["command"]?.stringValue, !ClaudeIntegration.isRetouchHookCommand(c) {
                        throw ClaudeIntegrationError.unexpectedStructure(path: url.path,
                                                                         detail: String(localized: "\(antigravityGroup) 묶음에 Retouch가 아닌 훅(\(c))이 있습니다"))
                    }
                }
            }
        }
        var changed = false
        if group["enabled"]?.boolValue == false {
            group.set("enabled", .bool(true))
            changed = true
        }
        if try ClaudeIntegration.installGroups(&group, specs: antigravitySpecs, cliPath: cliPath, agent: .antigravity,
                                               path: url.path, prefix: antigravityGroup) {
            changed = true
        }
        guard changed else { return }
        root.set(antigravityGroup, group)
        file.value = root
        try file.save()
    }

    static func uninstallAntigravityHooks(url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var file = try SettingsFile.load(url)
        var root = file.value
        guard var group = root[antigravityGroup], case .object = group else { return }
        guard ClaudeIntegration.removeGroups(&group) > 0 else { return }
        let left = (group.members ?? []).filter { $0.key != "enabled" }
        if left.isEmpty { root.remove(antigravityGroup) } else { root.set(antigravityGroup, group) }
        file.value = root
        try file.save()
    }
}

/// Codex CLI의 config.toml에서 [mcp_servers.retouch] 표만 다룬다. 표 단위로 줄을 넣고 빼며, 나머지 줄은 그대로 둔다.
/// 다른 꼴(인라인 표, 점 표기 열쇠)로 retouch 서버가 적혀 있으면 고치지 않는다 (같은 열쇠를 두 번 정의하면 Codex가 설정을 읽지 못한다).
enum CodexTOML {
    static let header = "[mcp_servers.retouch]"

    /// 표 머리 줄이면 표 이름 (예: "mcp_servers.retouch", "mcp_servers.retouch.env"). 배열 표는 [[…]]의 안쪽
    static func tableName(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("[") else { return nil }
        var inner = t
        if let hash = inner.firstIndex(of: "#") { inner = String(inner[..<hash]).trimmingCharacters(in: .whitespaces) }
        let double = inner.hasPrefix("[[")
        guard inner.hasSuffix(double ? "]]" : "]") else { return nil }
        inner = String(inner.dropFirst(double ? 2 : 1).dropLast(double ? 2 : 1))
        let parts = inner.split(separator: ".", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return parts.joined(separator: ".")
    }

    static func isRetouchTable(_ name: String) -> Bool {
        name == "mcp_servers.retouch" || name.hasPrefix("mcp_servers.retouch.")
    }

    /// 줄 번호 범위들 (머리 줄부터 다음 표 머리 줄 앞까지)
    static func retouchRanges(_ lines: [String]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start: Int?
        for (i, l) in lines.enumerated() {
            guard let name = tableName(l) else { continue }
            if let s = start { out.append(s..<i); start = nil }
            if isRetouchTable(name) { start = i }
        }
        if let s = start { out.append(s..<lines.count) }
        return out
    }

    /// 표 밖에서 retouch 서버를 다른 꼴로 적었는지
    static func hasOtherForm(_ lines: [String], excluding ranges: [Range<Int>]) -> Bool {
        var table = ""
        for (i, l) in lines.enumerated() {
            if let name = tableName(l) { table = name; continue }
            if ranges.contains(where: { $0.contains(i) }) { continue }
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") { continue }
            let key = t.split(separator: "=", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            let full = (table.isEmpty ? "" : table + ".") + key.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")
            if t.contains("="), full == "mcp_servers.retouch" || full.hasPrefix("mcp_servers.retouch.") { return true }
        }
        return false
    }

    static func retouchCommand(in text: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard let r = retouchRanges(lines).first(where: { tableName(lines[$0.lowerBound]) == "mcp_servers.retouch" }) else { return nil }
        for l in lines[r].dropFirst() {
            let t = l.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("command") else { continue }
            let rest = t.dropFirst("command".count).trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix("=") else { continue }
            return parseString(rest.dropFirst().trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// TOML 기본 문자열("…")이나 리터럴 문자열('…') 하나
    static func parseString(_ s: String) -> String? {
        if s.hasPrefix("'") {
            let body = s.dropFirst()
            guard let end = body.firstIndex(of: "'") else { return nil }
            return String(body[..<end])
        }
        guard s.hasPrefix("\"") else { return nil }
        var out = ""
        var it = s.dropFirst().makeIterator()
        while let c = it.next() {
            if c == "\"" { return out }
            if c == "\\" {
                guard let n = it.next() else { return nil }
                switch n {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "\\": out.append("\\")
                case "\"": out.append("\"")
                default: out.append(n)
                }
            } else {
                out.append(c)
            }
        }
        return nil
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func block(cliPath: String) -> [String] {
        [header, "command = \(quote(cliPath))", "args = [\"mcp\"]"]
    }

    static func install(url: URL, cliPath: String) throws {
        let file = try TextFile.load(url)
        var lines = file.text.isEmpty ? [] : file.text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        let ranges = retouchRanges(lines)
        if hasOtherForm(lines, excluding: ranges) {
            throw ClaudeIntegrationError.unexpectedStructure(path: url.path, detail: String(localized: "retouch MCP 서버가 [mcp_servers.retouch] 표가 아닌 꼴로 적혀 있습니다"))
        }
        if let cmd = retouchCommand(in: file.text), !ClaudeIntegration.isRetouchExecutable(cmd) {
            throw ClaudeIntegrationError.conflictingMCPServer(path: url.path, command: cmd)
        }
        if retouchCommand(in: file.text) == cliPath, ranges.count == 1,
           lines[ranges[0]].filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) == block(cliPath: cliPath) { return }
        for r in ranges.reversed() { lines.removeSubrange(r) }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        if !lines.isEmpty { lines.append("") }
        lines.append(contentsOf: block(cliPath: cliPath))
        try file.save(lines.joined(separator: "\n") + "\n")
    }

    static func uninstall(url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let file = try TextFile.load(url)
        var lines = file.text.components(separatedBy: "\n")
        let ranges = retouchRanges(lines)
        guard !ranges.isEmpty else { return }
        // 이름만 같은 남의 서버는 건드리지 않는다
        if let cmd = retouchCommand(in: file.text), !ClaudeIntegration.isRetouchExecutable(cmd) { return }
        for r in ranges.reversed() { lines.removeSubrange(r) }
        var text = lines.joined(separator: "\n")
        while text.hasSuffix("\n\n") { text.removeLast() }
        try file.save(text)
    }
}

/// 사용자 텍스트 설정 파일 하나. 고치기 전에 .bak을 남기고 권한을 지킨다
struct TextFile {
    let url: URL
    let text: String
    let original: Data?
    let permissions: Int?

    static func load(_ requested: URL) throws -> TextFile {
        let url = requested.resolvingSymlinksInPath()
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return TextFile(url: url, text: "", original: nil, permissions: nil) }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw ClaudeIntegrationError.io(path: url.path, detail: error.localizedDescription)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ClaudeIntegrationError.io(path: url.path, detail: String(localized: "UTF-8 글이 아닙니다"))
        }
        let perms = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        return TextFile(url: url, text: text, original: data, permissions: perms)
    }

    func save(_ newText: String) throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let original {
                let bak = url.appendingPathExtension("bak")
                try original.write(to: bak, options: .atomic)
                if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: bak.path) }
            }
            try Data(newText.utf8).write(to: url, options: .atomic)
            if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path) }
        } catch {
            throw ClaudeIntegrationError.io(path: url.path, detail: error.localizedDescription)
        }
    }
}
