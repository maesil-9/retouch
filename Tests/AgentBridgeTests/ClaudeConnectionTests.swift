import Foundation
import Testing
@testable import AgentBridge

/// 설정 화면의 'Claude Code에 연결' 한 단추가 기대는 상태 판단과 연결, 해제
@Suite struct ClaudeConnectionTests {
    let cli = "/Applications/Retouch.app/Contents/MacOS/retouch"

    struct Paths {
        let home: URL
        var settings: URL { home.appendingPathComponent(".claude/settings.json") }
        var claudeJSON: URL { home.appendingPathComponent(".claude.json") }
        var managed: URL { home.appendingPathComponent("managed/managed-settings.json") }
    }

    func state(_ p: Paths, cliPath: String? = nil) -> ClaudeConnection {
        ClaudeIntegration.connection(settingsURL: p.settings, managedSettingsURL: p.managed, claudeJSONURL: p.claudeJSON,
                                     home: p.home, cliPath: cliPath ?? cli)
    }

    @Test func freshHomeIsNotConnectedAndClaudeNotFound() throws {
        let tmp = try TempDir()
        let s = state(Paths(home: tmp.url))
        #expect(s.kind == .notConnected)
        #expect(!s.claudeFound)
        #expect(s.mcpCommand == nil)
    }

    @Test func connectInstallsBothAndDisconnectRemovesBoth() throws {
        let tmp = try TempDir()
        let p = Paths(home: tmp.url)
        try ClaudeIntegration.connect(settingsURL: p.settings, claudeJSONURL: p.claudeJSON, cliPath: cli)
        let s = state(p)
        #expect(s.kind == .connected)
        #expect(s.claudeFound)
        #expect(s.mcpCommand == cli)
        #expect(s.hook == .installed(command: "\(cli) hook pre-tool-use"))

        try ClaudeIntegration.disconnect(settingsURL: p.settings, claudeJSONURL: p.claudeJSON)
        #expect(state(p).kind == .notConnected)
    }

    @Test func onlyHookIsPartial() throws {
        let tmp = try TempDir()
        let p = Paths(home: tmp.url)
        try ClaudeIntegration.installHook(settingsURL: p.settings, cliPath: cli)
        #expect(state(p).kind == .partial)
        try ClaudeIntegration.connect(settingsURL: p.settings, claudeJSONURL: p.claudeJSON, cliPath: cli)
        #expect(state(p).kind == .connected)
    }

    @Test func movedAppIsStaleUntilReconnected() throws {
        // 내려받기 폴더에서 연결한 뒤 응용 프로그램 폴더로 옮긴 경우
        let tmp = try TempDir()
        let p = Paths(home: tmp.url)
        let old = "/Users/someone/Downloads/Retouch.app/Contents/MacOS/retouch"
        try ClaudeIntegration.connect(settingsURL: p.settings, claudeJSONURL: p.claudeJSON, cliPath: old)
        #expect(state(p).kind == .stale)
        try ClaudeIntegration.connect(settingsURL: p.settings, claudeJSONURL: p.claudeJSON, cliPath: cli)
        #expect(state(p).kind == .connected)
        let groups = ((jsonObject(at: p.settings)?["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]) ?? []
        #expect(groups.count == 1)
    }

    @Test func otherServerNamedRetouchIsNotOurs() throws {
        let tmp = try TempDir()
        let p = Paths(home: tmp.url)
        try write(#"{"mcpServers":{"retouch":{"command":"python3","args":["x.py"]}}}"#, to: p.claudeJSON)
        #expect(state(p).mcpCommand == nil)
        #expect(state(p).claudeFound)
        #expect(throws: ClaudeIntegrationError.self) {
            try ClaudeIntegration.connect(settingsURL: p.settings, claudeJSONURL: p.claudeJSON, cliPath: cli)
        }
    }

    @Test func snippetForOtherClients() throws {
        let text = ClaudeIntegration.mcpConfigSnippet(cliPath: cli)
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let entry = try #require((obj["mcpServers"] as? [String: Any])?["retouch"] as? [String: Any])
        #expect(entry["command"] as? String == cli)
        #expect(entry["args"] as? [String] == ["mcp"])
    }
}
