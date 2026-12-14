import Foundation
import Testing
@testable import AgentBridge

@Suite struct ClaudeIntegrationTests {
    let cli = "/Applications/Retouch.app/Contents/MacOS/retouch"

    func preToolUse(_ url: URL) -> [[String: Any]] {
        ((jsonObject(at: url)?["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]) ?? []
    }

    func commands(_ groups: [[String: Any]]) -> [String] {
        groups.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
    }

    // MARK: settings.json 훅

    @Test func installCreatesFileAndDirectories() throws {
        let tmp = try TempDir()
        let settings = tmp.file("home/.claude/settings.json")
        let managed = tmp.file("managed/managed-settings.json")
        #expect(ClaudeIntegration.hookState(settingsURL: settings, managedSettingsURL: managed) == .notInstalled)

        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli)
        let groups = preToolUse(settings)
        #expect(groups.count == 1)
        #expect(groups[0]["matcher"] as? String == "*")
        let hook = try #require((groups[0]["hooks"] as? [[String: Any]])?.first)
        #expect(hook["type"] as? String == "command")
        #expect(hook["command"] as? String == "\(cli) hook pre-tool-use")
        #expect(hook["timeout"] as? Int == 120)
        #expect(!FileManager.default.fileExists(atPath: settings.path + ".bak"))
        #expect(ClaudeIntegration.hookState(settingsURL: settings, managedSettingsURL: managed)
            == .installed(command: "\(cli) hook pre-tool-use"))
    }

    static let existingSettings = """
    {
      "model": "opus",
      "permissions": {
        "allow": ["Bash(npm test:*)"],
        "deny": []
      },
      "hooks": {
        "PreToolUse": [
          {
            "matcher": "Bash",
            "hooks": [
              { "type": "command", "command": "/usr/local/bin/guard.sh", "timeout": 30 }
            ]
          }
        ],
        "PostToolUse": [
          { "matcher": "Edit", "hooks": [ { "type": "command", "command": "prettier --write" } ] }
        ]
      },
      "cleanupPeriodDays": 30.0,
      "env": { "FOO": "a/b" }
    }

    """

    @Test func installPreservesOtherContentAndBacksUp() throws {
        let tmp = try TempDir()
        let settings = tmp.file(".claude/settings.json")
        try write(Self.existingSettings, to: settings)

        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli)

        let bak = try String(contentsOf: URL(fileURLWithPath: settings.path + ".bak"), encoding: .utf8)
        #expect(bak == Self.existingSettings)

        let obj = try #require(jsonObject(at: settings))
        #expect(obj["model"] as? String == "opus")
        #expect(((obj["permissions"] as? [String: Any])?["allow"] as? [String]) == ["Bash(npm test:*)"])
        #expect(((obj["env"] as? [String: Any])?["FOO"] as? String) == "a/b")
        let hooks = try #require(obj["hooks"] as? [String: Any])
        #expect((hooks["PostToolUse"] as? [[String: Any]])?.count == 1)
        let groups = preToolUse(settings)
        #expect(groups.count == 2)
        #expect(commands(groups) == ["/usr/local/bin/guard.sh", "\(cli) hook pre-tool-use"])

        // 키 순서, 숫자 원문, 끝 줄바꿈을 지킨다
        let text = try String(contentsOf: settings, encoding: .utf8)
        let order = ["\"model\"", "\"permissions\"", "\"hooks\"", "\"cleanupPeriodDays\"", "\"env\""]
            .compactMap { text.range(of: $0)?.lowerBound }
        #expect(order.count == 5)
        #expect(order == order.sorted())
        #expect(text.contains("\"cleanupPeriodDays\": 30.0"))
        #expect(text.contains("\"a/b\""))
        #expect(text.hasSuffix("}\n"))
    }

    @Test func installIsIdempotent() throws {
        let tmp = try TempDir()
        let settings = tmp.file("settings.json")
        try write(Self.existingSettings, to: settings)
        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli)
        let once = try Data(contentsOf: settings)
        let bakOnce = try Data(contentsOf: URL(fileURLWithPath: settings.path + ".bak"))

        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli)
        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli)
        #expect(try Data(contentsOf: settings) == once)
        #expect(try Data(contentsOf: URL(fileURLWithPath: settings.path + ".bak")) == bakOnce)
        #expect(commands(preToolUse(settings)).filter { $0.contains("hook pre-tool-use") }.count == 1)
    }

    @Test func reinstallWithNewPathReplacesOldEntryAndDuplicates() throws {
        let tmp = try TempDir()
        let settings = tmp.file("settings.json")
        try write("""
        {"hooks":{"PreToolUse":[
          {"matcher":"*","hooks":[{"type":"command","command":"/Old/Retouch.app/Contents/MacOS/retouch hook pre-tool-use","timeout":120}]},
          {"matcher":"Bash","hooks":[{"type":"command","command":"/x/guard"},{"type":"command","command":"/Old2/retouch hook pre-tool-use"}]}
        ]}}
        """, to: settings)
        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli)
        let groups = preToolUse(settings)
        #expect(commands(groups) == ["/x/guard", "\(cli) hook pre-tool-use"])
        #expect(groups.first?["matcher"] as? String == "Bash")
    }

    @Test func uninstallRemovesOnlyRetouch() throws {
        let tmp = try TempDir()
        let settings = tmp.file("settings.json")
        try write(Self.existingSettings, to: settings)
        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli)
        let installed = try Data(contentsOf: settings)

        try ClaudeIntegration.uninstallHook(settingsURL: settings)
        #expect(try Data(contentsOf: URL(fileURLWithPath: settings.path + ".bak")) == installed)
        #expect(commands(preToolUse(settings)) == ["/usr/local/bin/guard.sh"])
        let original = try #require(jsonObject(Self.existingSettings))
        let now = try #require(jsonObject(at: settings))
        #expect(NSDictionary(dictionary: original).isEqual(to: now))
        #expect(ClaudeIntegration.hookState(settingsURL: settings, managedSettingsURL: tmp.file("none.json")) == .notInstalled)

        // 두 번째 제거는 아무것도 바꾸지 않는다
        let after = try Data(contentsOf: settings)
        try ClaudeIntegration.uninstallHook(settingsURL: settings)
        #expect(try Data(contentsOf: settings) == after)
    }

    @Test func uninstallDropsContainersItEmptied() throws {
        let tmp = try TempDir()
        let settings = tmp.file("settings.json")
        try write(#"{"theme":"dark"}"#, to: settings)
        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli)
        try ClaudeIntegration.uninstallHook(settingsURL: settings)
        let obj = try #require(jsonObject(at: settings))
        #expect(obj.keys.sorted() == ["theme"])
    }

    @Test func uninstallWithoutFileIsNoop() throws {
        let tmp = try TempDir()
        let settings = tmp.file("missing/settings.json")
        try ClaudeIntegration.uninstallHook(settingsURL: settings)
        #expect(!FileManager.default.fileExists(atPath: settings.path))
    }

    @Test func pathWithSpacesIsQuotedAndRecognized() throws {
        let tmp = try TempDir()
        let settings = tmp.file("settings.json")
        let spaced = "/Users/me/My Apps/Retouch's.app/Contents/MacOS/retouch"
        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: spaced)
        let cmd = try #require(commands(preToolUse(settings)).first)
        #expect(cmd == #"'/Users/me/My Apps/Retouch'\''s.app/Contents/MacOS/retouch' hook pre-tool-use"#)
        #expect(ClaudeIntegration.isRetouchHookCommand(cmd))
        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: spaced)
        #expect(commands(preToolUse(settings)).count == 1)
        try ClaudeIntegration.uninstallHook(settingsURL: settings)
        #expect(commands(preToolUse(settings)).isEmpty)
    }

    @Test func recognizesOnlyRetouchCommands() {
        #expect(ClaudeIntegration.isRetouchHookCommand("/Applications/Retouch.app/Contents/MacOS/retouch hook pre-tool-use"))
        #expect(ClaudeIntegration.isRetouchHookCommand("\"/a b/retouch\" hook pre-tool-use"))
        #expect(!ClaudeIntegration.isRetouchHookCommand("/usr/local/bin/notretouch hook pre-tool-use"))
        #expect(!ClaudeIntegration.isRetouchHookCommand("/x/retouch status"))
        #expect(!ClaudeIntegration.isRetouchHookCommand("/x/guard.sh"))
    }

    @Test func invalidJSONIsNotOverwritten() throws {
        let tmp = try TempDir()
        let settings = tmp.file("settings.json")
        try write("{ \"model\": \"opus\", // comment\n}", to: settings)
        let before = try Data(contentsOf: settings)
        #expect(throws: ClaudeIntegrationError.self) { try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli) }
        #expect(try Data(contentsOf: settings) == before)
        #expect(!FileManager.default.fileExists(atPath: settings.path + ".bak"))

        try write(#"{"hooks": []}"#, to: settings)
        #expect(throws: ClaudeIntegrationError.self) { try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli) }
        try write(#"{"hooks": {"PreToolUse": {}}}"#, to: settings)
        #expect(throws: ClaudeIntegrationError.self) { try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli) }
        try write("[1,2]", to: settings)
        #expect(throws: ClaudeIntegrationError.self) { try ClaudeIntegration.installHook(settingsURL: settings, cliPath: cli) }
    }

    @Test func followsSymlinkedSettings() throws {
        let tmp = try TempDir()
        let real = tmp.file("dotfiles/settings.json")
        try write(#"{"model":"opus"}"#, to: real)
        let link = tmp.file(".claude/settings.json")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try ClaudeIntegration.installHook(settingsURL: link, cliPath: cli)
        let attrs = try FileManager.default.attributesOfItem(atPath: link.path)
        #expect(attrs[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(commands(preToolUse(real)).count == 1)
    }

    @Test func managedSettingsTakePrecedence() throws {
        let tmp = try TempDir()
        let settings = tmp.file("settings.json")
        let managed = tmp.file("managed-settings.json")
        try write(ClaudeIntegration.managedSettingsSnippet(cliPath: cli), to: managed)
        try ClaudeIntegration.installHook(settingsURL: settings, cliPath: "/other/retouch")
        #expect(ClaudeIntegration.hookState(settingsURL: settings, managedSettingsURL: managed)
            == .managed(command: "\(cli) hook pre-tool-use"))
    }

    @Test func managedSnippetShape() throws {
        let snippet = ClaudeIntegration.managedSettingsSnippet(cliPath: cli)
        let obj = try #require(jsonObject(snippet))
        let groups = try #require((obj["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]])
        #expect(groups.count == 1)
        #expect(groups[0]["matcher"] as? String == "*")
        let hook = try #require((groups[0]["hooks"] as? [[String: Any]])?.first)
        #expect(hook["command"] as? String == "\(cli) hook pre-tool-use")
        #expect(hook["timeout"] as? Int == 120)
        #expect(snippet.contains("\n  \"hooks\": {"))
    }

    // MARK: ~/.claude.json MCP

    static let claudeJSON = """
    {
      "numStartups": 42,
      "theme": "dark",
      "mcpServers": {
        "github": {
          "type": "stdio",
          "command": "npx",
          "args": ["-y", "@modelcontextprotocol/server-github"],
          "env": { "GITHUB_TOKEN": "x" }
        }
      },
      "projects": {
        "/Users/me/p": { "mcpServers": {}, "allowedTools": [] }
      },
      "ratio": 1.50
    }
    """

    @Test func installMCPPreservesOtherServersAndPermissions() throws {
        let tmp = try TempDir()
        let url = tmp.file(".claude.json")
        try write(Self.claudeJSON, to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(!ClaudeIntegration.mcpInstalled(claudeJSONURL: url))

        try ClaudeIntegration.installMCP(claudeJSONURL: url, cliPath: cli)
        #expect(ClaudeIntegration.mcpInstalled(claudeJSONURL: url))
        let obj = try #require(jsonObject(at: url))
        let servers = try #require(obj["mcpServers"] as? [String: Any])
        #expect(servers.keys.sorted() == ["github", "retouch"])
        let entry = try #require(servers["retouch"] as? [String: Any])
        #expect(entry["type"] as? String == "stdio")
        #expect(entry["command"] as? String == cli)
        #expect(entry["args"] as? [String] == ["mcp"])
        #expect(obj["numStartups"] as? Int == 42)
        #expect((obj["projects"] as? [String: Any])?.keys.first == "/Users/me/p")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("\"ratio\": 1.50"))
        #expect(!text.hasSuffix("\n"))

        let bak = URL(fileURLWithPath: url.path + ".bak")
        #expect(try String(contentsOf: bak, encoding: .utf8) == Self.claudeJSON)
        for p in [url.path, bak.path] {
            let perms = try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? NSNumber
            #expect(perms?.intValue == 0o600, "\(p)")
        }

        // 다시 등록해도 그대로
        let once = try Data(contentsOf: url)
        try ClaudeIntegration.installMCP(claudeJSONURL: url, cliPath: cli)
        #expect(try Data(contentsOf: url) == once)

        try ClaudeIntegration.uninstallMCP(claudeJSONURL: url)
        #expect(!ClaudeIntegration.mcpInstalled(claudeJSONURL: url))
        let after = try #require(jsonObject(at: url))
        let original = try #require(jsonObject(Self.claudeJSON))
        #expect(NSDictionary(dictionary: after).isEqual(to: original))
    }

    @Test func installMCPCreatesPrivateFile() throws {
        let tmp = try TempDir()
        let url = tmp.file("home/.claude.json")
        try ClaudeIntegration.installMCP(claudeJSONURL: url, cliPath: cli)
        #expect(ClaudeIntegration.mcpInstalled(claudeJSONURL: url))
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(perms?.intValue == 0o600)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".bak"))
    }

    @Test func installMCPUpdatesOwnStaleEntry() throws {
        let tmp = try TempDir()
        let url = tmp.file(".claude.json")
        try write(#"{"mcpServers":{"retouch":{"type":"stdio","command":"/Old/retouch","args":["mcp"]}}}"#, to: url)
        try ClaudeIntegration.installMCP(claudeJSONURL: url, cliPath: cli)
        let entry = (jsonObject(at: url)?["mcpServers"] as? [String: Any])?["retouch"] as? [String: Any]
        #expect(entry?["command"] as? String == cli)
    }

    @Test func conflictingServerIsLeftAlone() throws {
        let tmp = try TempDir()
        let url = tmp.file(".claude.json")
        let text = #"{"mcpServers":{"retouch":{"type":"stdio","command":"python3","args":["other.py"]}}}"#
        try write(text, to: url)
        #expect(!ClaudeIntegration.mcpInstalled(claudeJSONURL: url))
        #expect(throws: ClaudeIntegrationError.self) { try ClaudeIntegration.installMCP(claudeJSONURL: url, cliPath: cli) }
        try ClaudeIntegration.uninstallMCP(claudeJSONURL: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == text)
    }

    @Test func uninstallMCPWithoutFileOrEntryIsNoop() throws {
        let tmp = try TempDir()
        let missing = tmp.file("none/.claude.json")
        try ClaudeIntegration.uninstallMCP(claudeJSONURL: missing)
        #expect(!FileManager.default.fileExists(atPath: missing.path))

        let url = tmp.file(".claude.json")
        try write(Self.claudeJSON, to: url)
        try ClaudeIntegration.uninstallMCP(claudeJSONURL: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == Self.claudeJSON)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".bak"))
    }

    // MARK: JSON 왕복

    @Test func orderedJSONRoundTrip() throws {
        let text = #"{"b":1,"a":[true,false,null,-0.5e10,"é\n\"\\\/"],"c":{}, "d":[], "e":"😀😀"}"#
        let v = try JSONParser.parse(text)
        #expect(v.serialized() == #"{"b":1,"a":[true,false,null,-0.5e10,"é\n\"\\/"],"c":{},"d":[],"e":"😀😀"}"#)
        #expect(try JSONParser.parse(v.serialized(pretty: true)) == v)
        #expect(throws: JSONParseError.self) { try JSONParser.parse("{\"a\":1,}") }
        #expect(throws: JSONParseError.self) { try JSONParser.parse("[01]") }
        #expect(throws: JSONParseError.self) { try JSONParser.parse("\"a\" x") }
    }
}
