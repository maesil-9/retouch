import Foundation
import RetouchIPC
import Testing
@testable import AgentBridge

/// Codex CLI, Cursor, Antigravity CLI 연결: 남의 설정은 그대로 두고 Retouch 항목만 넣고 뺀다
@Suite struct OtherAgentsTests {
    let cli = "/Applications/Retouch.app/Contents/MacOS/retouch"

    func status(_ a: AgentKind, _ home: URL, cliPath: String? = nil) -> OtherAgents.Status {
        OtherAgents.status(a, home: home, cliPath: cliPath ?? cli)
    }

    func groupCommands(_ obj: [String: Any]?, _ key: String) -> [String] {
        ((obj?[key] as? [[String: Any]]) ?? []).flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
    }

    // MARK: Codex CLI

    @Test func codexConnectKeepsOtherSettings() throws {
        let tmp = try TempDir()
        let home = tmp.url
        let codex = home.appendingPathComponent(".codex")
        let toml = """
        model = "gpt-5"

        [mcp_servers.docs]
        command = "docs-mcp"
        args = ["--stdio"]

        [profiles.fast]
        model = "mini"
        """
        try write(toml + "\n", to: codex.appendingPathComponent("config.toml"))
        try write(#"{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"/x/guard.sh"}]}]}}"#,
                  to: codex.appendingPathComponent("hooks.json"))
        #expect(status(.codex, home).kind == .notConnected)
        #expect(status(.codex, home).found)

        try OtherAgents.connect(.codex, home: home, cliPath: cli)
        #expect(status(.codex, home).kind == .connected)
        let text = try String(contentsOf: codex.appendingPathComponent("config.toml"), encoding: .utf8)
        #expect(text.hasPrefix(toml + "\n\n[mcp_servers.retouch]\n"))
        #expect(text.hasSuffix("command = \"\(cli)\"\nargs = [\"mcp\"]\n"))
        let hooks = jsonObject(at: codex.appendingPathComponent("hooks.json"))?["hooks"] as? [String: Any]
        #expect(groupCommands(hooks, "PreToolUse") == ["/x/guard.sh", "\(cli) hook pre-tool-use --agent codex"])
        #expect(groupCommands(hooks, "Stop") == ["\(cli) hook stop --agent codex"])
        // 다시 연결해도 바뀌지 않는다
        let before = try Data(contentsOf: codex.appendingPathComponent("config.toml"))
        try OtherAgents.connect(.codex, home: home, cliPath: cli)
        #expect(try Data(contentsOf: codex.appendingPathComponent("config.toml")) == before)

        try OtherAgents.disconnect(.codex, home: home)
        #expect(status(.codex, home).kind == .notConnected)
        #expect(try String(contentsOf: codex.appendingPathComponent("config.toml"), encoding: .utf8) == toml + "\n")
        let after = jsonObject(at: codex.appendingPathComponent("hooks.json"))?["hooks"] as? [String: Any]
        #expect(groupCommands(after, "PreToolUse") == ["/x/guard.sh"])
        #expect(after?["Stop"] == nil)
    }

    @Test func codexMovedAppIsStaleAndReconnectReplaces() throws {
        let tmp = try TempDir()
        try OtherAgents.connect(.codex, home: tmp.url, cliPath: "/Old/Retouch.app/Contents/MacOS/retouch")
        #expect(status(.codex, tmp.url).kind == .stale)
        try OtherAgents.connect(.codex, home: tmp.url, cliPath: cli)
        #expect(status(.codex, tmp.url).kind == .connected)
        let text = try String(contentsOf: tmp.url.appendingPathComponent(".codex/config.toml"), encoding: .utf8)
        #expect(text.components(separatedBy: "[mcp_servers.retouch]").count == 2)
        #expect(!text.contains("/Old/"))
    }

    @Test func codexRefusesOtherForms() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent(".codex/config.toml")
        let inline = "[mcp_servers]\nretouch = { command = \"/x/retouch\", args = [\"mcp\"] }\n"
        try write(inline, to: url)
        #expect(throws: ClaudeIntegrationError.self) { try OtherAgents.connect(.codex, home: tmp.url, cliPath: cli) }
        #expect(try String(contentsOf: url, encoding: .utf8) == inline)

        let foreign = "[mcp_servers.retouch]\ncommand = \"/usr/local/bin/something-else\"\n"
        try write(foreign, to: url)
        #expect(throws: ClaudeIntegrationError.self) { try OtherAgents.connect(.codex, home: tmp.url, cliPath: cli) }
        try OtherAgents.disconnect(.codex, home: tmp.url)
        #expect(try String(contentsOf: url, encoding: .utf8) == foreign)
    }

    @Test func codexRemovesSubtablesToo() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent(".codex/config.toml")
        try write("""
        [mcp_servers.retouch]
        command = '\(cli)'
        args = ["mcp"]

        [mcp_servers.retouch.env]
        A = "1"

        [other]
        x = 1
        """, to: url)
        #expect(CodexTOML.retouchCommand(in: try String(contentsOf: url, encoding: .utf8)) == cli)
        try OtherAgents.disconnect(.codex, home: tmp.url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "[other]\nx = 1")
    }

    @Test func tomlHelpers() {
        #expect(CodexTOML.tableName("[ mcp_servers . \"retouch\" ]  # c") == "mcp_servers.retouch")
        #expect(CodexTOML.tableName("[[profiles]]") == "profiles")
        #expect(CodexTOML.tableName("args = [\"mcp\"]") == nil)
        #expect(CodexTOML.parseString(#""a\"b\\c""#) == #"a"b\c"#)
        #expect(CodexTOML.quote(#"/a "b"/retouch"#) == #""/a \"b\"/retouch""#)
    }

    // MARK: Cursor

    @Test func cursorConnectAndDisconnect() throws {
        let tmp = try TempDir()
        let dir = tmp.url.appendingPathComponent(".cursor")
        try write(#"{"version":1,"hooks":{"afterFileEdit":[{"command":"./format.sh"}]}}"#, to: dir.appendingPathComponent("hooks.json"))
        try write(#"{"mcpServers":{"docs":{"command":"docs"}}}"#, to: dir.appendingPathComponent("mcp.json"))
        try OtherAgents.connect(.cursor, home: tmp.url, cliPath: cli)
        #expect(status(.cursor, tmp.url).kind == .connected)
        let hooks = jsonObject(at: dir.appendingPathComponent("hooks.json"))
        #expect(hooks?["version"] as? Int == 1)
        let h = hooks?["hooks"] as? [String: Any]
        #expect((h?["preToolUse"] as? [[String: Any]])?.compactMap { $0["command"] as? String } == ["\(cli) hook pre-tool-use --agent cursor"])
        #expect((h?["stop"] as? [[String: Any]])?.compactMap { $0["command"] as? String } == ["\(cli) hook stop --agent cursor"])
        #expect((h?["afterFileEdit"] as? [[String: Any]])?.count == 1)
        let servers = jsonObject(at: dir.appendingPathComponent("mcp.json"))?["mcpServers"] as? [String: Any]
        #expect((servers?["retouch"] as? [String: Any])?["command"] as? String == cli)
        #expect(servers?["docs"] != nil)

        try OtherAgents.disconnect(.cursor, home: tmp.url)
        #expect(status(.cursor, tmp.url).kind == .notConnected)
        let after = jsonObject(at: dir.appendingPathComponent("hooks.json"))?["hooks"] as? [String: Any]
        #expect(after?.keys.sorted() == ["afterFileEdit"])
        #expect((jsonObject(at: dir.appendingPathComponent("mcp.json"))?["mcpServers"] as? [String: Any])?.keys.sorted() == ["docs"])
    }

    @Test func cursorNewFileGetsVersion() throws {
        let tmp = try TempDir()
        #expect(!status(.cursor, tmp.url).found)
        try OtherAgents.connect(.cursor, home: tmp.url, cliPath: cli)
        #expect(jsonObject(at: tmp.url.appendingPathComponent(".cursor/hooks.json"))?["version"] as? Int == 1)
    }

    // MARK: Antigravity CLI

    @Test func antigravityUsesItsOwnGroup() throws {
        let tmp = try TempDir()
        let dir = tmp.url.appendingPathComponent(".gemini/config")
        try write(#"{"lint":{"PostToolUse":[{"matcher":"run_command","hooks":[{"command":"./lint.sh"}]}]}}"#,
                  to: dir.appendingPathComponent("hooks.json"))
        try OtherAgents.connect(.antigravity, home: tmp.url, cliPath: cli)
        #expect(status(.antigravity, tmp.url).kind == .connected)
        let root = jsonObject(at: dir.appendingPathComponent("hooks.json"))
        #expect(root?.keys.sorted() == ["lint", "retouch"])
        let group = root?["retouch"] as? [String: Any]
        #expect(groupCommands(group, "PreToolUse") == ["\(cli) hook pre-tool-use --agent antigravity"])
        #expect(groupCommands(group, "Stop") == ["\(cli) hook stop --agent antigravity"])
        let entry = ((group?["PreToolUse"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first
        #expect(entry?["timeout"] as? Int == 120)
        let mcp = (jsonObject(at: dir.appendingPathComponent("mcp_config.json"))?["mcpServers"] as? [String: Any])?["retouch"] as? [String: Any]
        #expect(mcp?["command"] as? String == cli)
        #expect(mcp?["type"] == nil)

        try OtherAgents.disconnect(.antigravity, home: tmp.url)
        #expect(jsonObject(at: dir.appendingPathComponent("hooks.json"))?.keys.sorted() == ["lint"])
        #expect(status(.antigravity, tmp.url).kind == .notConnected)
    }

    @Test func antigravityLeavesForeignRetouchGroupAlone() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent(".gemini/config/hooks.json")
        let text = #"{"retouch":{"PreToolUse":[{"hooks":[{"command":"/x/mine.sh"}]}]}}"#
        try write(text, to: url)
        #expect(throws: ClaudeIntegrationError.self) { try OtherAgents.connect(.antigravity, home: tmp.url, cliPath: cli) }
        #expect(try String(contentsOf: url, encoding: .utf8) == text)
    }
}
