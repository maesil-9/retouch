import Foundation
import Testing
@testable import AgentBridge

/// 항상 묻기 목록: 묻는 쪽이므로 넓게 맞춘다
@Suite struct AskListTests {
    func bash(_ cmd: String) -> String {
        JSONValue.object([JSONMember("command", .string(cmd)), JSONMember("description", .string("d"))]).serialized()
    }

    func file(_ path: String) -> String { JSONValue.object([JSONMember("file_path", .string(path))]).serialized() }

    @Test func bashMatchesAnywhereInTheCommand() {
        let list = AskList(patterns: ["Bash(git push:*)"])
        for cmd in ["git push", "git push origin main", "cd repo && git push", "sudo git push --force", "bash -c 'git push'",
                    "git  push", "git \\\n  push", "x=$(git push)", "/usr/bin/git push", "true;git push|cat", "\\git push"] {
            #expect(list.match(toolName: "Bash", toolInputJSON: bash(cmd), cwd: "/w") == "Bash(git push:*)", "\(cmd)")
        }
        for cmd in ["git pushx", "git status", "git-push-helper", "agit push"] {
            #expect(list.match(toolName: "Bash", toolInputJSON: bash(cmd), cwd: "/w") == nil, "\(cmd)")
        }
        // 적은 그대로(:* 없이)도 같은 뜻이다
        #expect(AskList(patterns: ["Bash(git push)"]).match(toolName: "Bash", toolInputJSON: bash("cd x && git push"), cwd: nil) != nil)
    }

    @Test func rmMatchesTheCommandNotTheLetters() {
        let list = AskList(patterns: ["Bash(rm:*)"])
        for cmd in ["rm a.txt", "rm -rf build", "cd build && rm -r x", "find . -name x | xargs rm", "\\rm -rf build", "rm$X build"] {
            #expect(list.match(toolName: "Bash", toolInputJSON: bash(cmd), cwd: "/w") != nil, "\(cmd)")
        }
        for cmd in ["rmdir x", "cat notes/rm-list", "npm run format", "echo farm"] {
            #expect(list.match(toolName: "Bash", toolInputJSON: bash(cmd), cwd: "/w") == nil, "\(cmd)")
        }
    }

    @Test func editAndWriteCoverEveryFileChangingTool() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let list = AskList(patterns: ["Edit(~/.claude/settings*.json)", "Edit(**/.claude/settings*.json)"])
        for tool in ["Edit", "MultiEdit", "Write"] {
            #expect(list.match(toolName: tool, toolInputJSON: file("\(home)/.claude/settings.json"), cwd: "/w") != nil, "\(tool)")
        }
        #expect(list.match(toolName: "Write", toolInputJSON: file(".claude/settings.local.json"), cwd: "/w/p") != nil)
        #expect(list.match(toolName: "Read", toolInputJSON: file("\(home)/.claude/settings.json"), cwd: "/w") == nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: file("\(home)/.claude/notes.md"), cwd: "/w") == nil)
        let read = AskList(patterns: ["Read(~/.ssh/**)"])
        #expect(read.match(toolName: "Read", toolInputJSON: file("\(home)/.ssh/id_ed25519"), cwd: "/w") != nil)
        #expect(read.match(toolName: "Edit", toolInputJSON: file("\(home)/.ssh/config"), cwd: "/w") == nil)
    }

    @Test func broadPatternsAreFineWhenAsking() {
        for p in ["Bash", "Bash(:*)", "Edit", "Write(~/**)", "Read(/**)", "WebFetch", "mcp__computer-use", "Edit(**)"] {
            #expect(AskList.validate(p) == nil, "\(p)")
        }
        #expect(AskList(patterns: ["Bash"]).match(toolName: "Bash", toolInputJSON: bash("ls"), cwd: nil) == "Bash")
        #expect(AskList(patterns: ["Edit"]).match(toolName: "Write", toolInputJSON: file("/a/b"), cwd: nil) == "Edit")
        #expect(AskList(patterns: ["Write(~/**)"]).match(toolName: "Edit", toolInputJSON: file("~/x"), cwd: nil) != nil)
        // 허용 목록에서는 여전히 넓은 패턴을 받지 않는다
        for p in ["Bash", "Edit", "Write(~/**)", "Read(/**)", "mcp__computer-use"] {
            #expect(AllowList.validate(p) != nil, "\(p)")
        }
        #expect(AskList.validate("*") != nil)
        #expect(AskList.validate("Bash(git *)") != nil)
        #expect(AskList.validate("Edit(../x)") != nil)
    }

    @Test func allowListKeepsItsStrictPrefixMatch() {
        // 같은 패턴이라도 허용 목록에서는 앞부분만, 연결된 명령에는 맞지 않는다
        let allow = AllowList(patterns: ["Bash(git push:*)"])
        #expect(allow.match(toolName: "Bash", toolInputJSON: bash("cd x && git push"), cwd: nil) == nil)
        #expect(allow.match(toolName: "Bash", toolInputJSON: bash("git push"), cwd: nil) != nil)
    }
}
