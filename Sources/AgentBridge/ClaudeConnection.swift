import Foundation

/// 설정 화면이 한 줄로 보여 줄 Claude Code 연결 상태. 훅과 MCP를 함께 본다.
public struct ClaudeConnection: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// 훅도 MCP도 없다
        case notConnected
        /// 훅과 MCP 가운데 하나만 있다
        case partial
        /// 다른 위치의 Retouch를 가리킨다 (앱을 옮겼거나 다른 사본으로 연결했다)
        case stale
        /// 예전 버전이 연결해서 새 훅(알림)이 빠져 있다
        case outdated
        case connected
    }

    public var kind: Kind
    public var hook: HookInstallState
    /// 등록된 MCP 서버의 실행 파일 (Retouch의 것일 때만)
    public var mcpCommand: String?
    /// 이 맥에서 Claude Code를 쓴 흔적(~/.claude, ~/.claude.json)이 있는지
    public var claudeFound: Bool

    public var hookIsManaged: Bool {
        if case .managed = hook { return true }
        return false
    }
}

extension ClaudeIntegration {
    /// 훅과 MCP 상태를 한 번에 읽는다
    public static func connection(cliPath: String = cliPath) -> ClaudeConnection {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return connection(settingsURL: defaultSettingsURL, managedSettingsURL: managedSettingsURL,
                          claudeJSONURL: defaultClaudeJSONURL, home: home, cliPath: cliPath)
    }

    /// 훅과 MCP를 함께 넣는다. 이미 있으면 지금 앱의 경로로 고친다
    public static func connect(cliPath: String = cliPath) throws {
        try connect(settingsURL: defaultSettingsURL, claudeJSONURL: defaultClaudeJSONURL, cliPath: cliPath)
    }

    /// 훅과 MCP를 함께 지운다. Retouch가 넣은 것만 지운다
    public static func disconnect() throws {
        try disconnect(settingsURL: defaultSettingsURL, claudeJSONURL: defaultClaudeJSONURL)
    }

    /// 다른 MCP 클라이언트의 설정 파일에 넣을 조각
    public static func mcpConfigSnippet(cliPath: String = cliPath) -> String {
        JSONValue.object([
            JSONMember("mcpServers", .object([JSONMember(mcpServerName, mcpEntry(cliPath: cliPath))])),
        ]).serialized(pretty: true)
    }

    // MARK: - 경로를 주입할 수 있는 내부 구현 (테스트용)

    static func connection(settingsURL: URL, managedSettingsURL: URL, claudeJSONURL: URL, home: URL,
                           cliPath: String) -> ClaudeConnection {
        let hook = hookState(settingsURL: settingsURL, managedSettingsURL: managedSettingsURL)
        let mcp = mcpCommand(claudeJSONURL: claudeJSONURL)
        let userHooks = (try? SettingsFile.load(settingsURL))?.value["hooks"]
        let notifySpecs = claudeHookSpecs.filter { $0.key != "PreToolUse" }
        let notifyCurrent = groupsCurrent(userHooks, specs: notifySpecs, cliPath: cliPath, agent: .claude)
        let fm = FileManager.default
        let found = fm.fileExists(atPath: home.appendingPathComponent(".claude").path)
            || fm.fileExists(atPath: home.appendingPathComponent(".claude.json").path)

        let hookCommandNow: String? = {
            switch hook {
            case .notInstalled: nil
            case .installed(let c), .managed(let c): c
            }
        }()
        let kind: ClaudeConnection.Kind
        switch (hookCommandNow, mcp) {
        case (nil, nil): kind = .notConnected
        case (nil, _), (_, nil): kind = .partial
        case (let h?, let m?):
            if h != hookCommand(cliPath: cliPath) || m != cliPath {
                kind = .stale
            } else {
                kind = notifyCurrent ? .connected : .outdated
            }
        }
        return ClaudeConnection(kind: kind, hook: hook, mcpCommand: mcp, claudeFound: found)
    }

    static func mcpCommand(claudeJSONURL: URL) -> String? {
        guard let file = try? SettingsFile.load(claudeJSONURL),
              let entry = file.value["mcpServers"]?[mcpServerName],
              let command = entry["command"]?.stringValue,
              isRetouchExecutable(command), entry["args"] == .array([.string("mcp")]) else { return nil }
        return command
    }

    static func connect(settingsURL: URL, claudeJSONURL: URL, cliPath: String) throws {
        try installHook(settingsURL: settingsURL, cliPath: cliPath)
        try installMCP(claudeJSONURL: claudeJSONURL, cliPath: cliPath)
    }

    static func disconnect(settingsURL: URL, claudeJSONURL: URL) throws {
        try uninstallHook(settingsURL: settingsURL)
        try uninstallMCP(claudeJSONURL: claudeJSONURL)
    }
}
