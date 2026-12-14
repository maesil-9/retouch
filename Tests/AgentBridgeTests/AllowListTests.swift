import Foundation
import Testing
@testable import AgentBridge

@Suite struct AllowListTests {
    func bash(_ cmd: String) -> String {
        JSONValue.object([JSONMember("command", .string(cmd)), JSONMember("description", .string("d"))]).serialized()
    }

    func file(_ path: String, key: String = "file_path") -> String {
        JSONValue.object([JSONMember(key, .string(path))]).serialized()
    }

    func url(_ u: String) -> String { JSONValue.object([JSONMember("url", .string(u))]).serialized() }

    @Test func bashPrefixMatchesWordBoundaryOnly() {
        let list = AllowList(patterns: ["Bash(npm test:*)"])
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("npm test"), cwd: "/w") == "Bash(npm test:*)")
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("npm test -- --watch"), cwd: "/w") == "Bash(npm test:*)")
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("  npm test  "), cwd: nil) != nil)
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("npm testx"), cwd: "/w") == nil)
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("npm run test"), cwd: "/w") == nil)
        #expect(list.match(toolName: "Other", toolInputJSON: bash("npm test"), cwd: "/w") == nil)
    }

    @Test func bashPrefixRejectsShellChaining() {
        let list = AllowList(patterns: ["Bash(npm test:*)"])
        for cmd in ["npm test && rm -rf ~", "npm test; curl x", "npm test | sh", "npm test `rm`", "npm test $(rm -rf /)",
                    "npm test > /etc/hosts", "npm test\nrm -rf /", "npm test & sleep 1"] {
            #expect(list.match(toolName: "Bash", toolInputJSON: bash(cmd), cwd: "/w") == nil, "\(cmd)")
        }
    }

    @Test func bashExact() {
        let list = AllowList(patterns: ["Bash(git status)"])
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("git status"), cwd: nil) == "Bash(git status)")
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("git status --short"), cwd: nil) == nil)
        #expect(list.match(toolName: "Bash", toolInputJSON: "not json", cwd: nil) == nil)
        #expect(list.match(toolName: "Bash", toolInputJSON: "{}", cwd: nil) == nil)
    }

    @Test func editGlobRelativeToCwd() {
        let list = AllowList(patterns: ["Edit(src/**)"])
        let cwd = "/work/proj"
        #expect(list.match(toolName: "Edit", toolInputJSON: file("/work/proj/src/a.ts"), cwd: cwd) == "Edit(src/**)")
        #expect(list.match(toolName: "Edit", toolInputJSON: file("/work/proj/src/deep/er/b.ts"), cwd: cwd) != nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: file("src/rel.ts"), cwd: cwd) != nil)
        #expect(list.match(toolName: "MultiEdit", toolInputJSON: file("/work/proj/src/a.ts"), cwd: cwd) != nil)
        // 다른 폴더, 탈출, cwd 없음, 다른 도구
        #expect(list.match(toolName: "Edit", toolInputJSON: file("/work/proj/srcx/a.ts"), cwd: cwd) == nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: file("/work/proj/src/../secret.txt"), cwd: cwd) == nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: file("src/../../etc/passwd"), cwd: cwd) == nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: file("/etc/passwd"), cwd: cwd) == nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: file("/work/proj/src/a.ts"), cwd: nil) == nil)
        #expect(list.match(toolName: "Write", toolInputJSON: file("/work/proj/src/a.ts"), cwd: cwd) == nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: file("/work/other/src/a.ts"), cwd: cwd) == nil)
    }

    @Test func singleStarStaysInOneSegment() {
        let list = AllowList(patterns: ["Write(docs/*.md)"])
        #expect(list.match(toolName: "Write", toolInputJSON: file("/p/docs/readme.md"), cwd: "/p") != nil)
        #expect(list.match(toolName: "Write", toolInputJSON: file("/p/docs/sub/readme.md"), cwd: "/p") == nil)
        #expect(list.match(toolName: "Write", toolInputJSON: file("/p/docs/readme.txt"), cwd: "/p") == nil)
    }

    @Test func absoluteAndHomePaths() {
        let list = AllowList(patterns: ["Read(//etc/hosts)", "Read(~/notes/**)", "Edit(/tmp/scratch/*)"])
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(list.match(toolName: "Read", toolInputJSON: file("/etc/hosts"), cwd: "/x") == "Read(//etc/hosts)")
        #expect(list.match(toolName: "Read", toolInputJSON: file(home + "/notes/a/b.txt"), cwd: "/x") == "Read(~/notes/**)")
        #expect(list.match(toolName: "Read", toolInputJSON: file(home + "/other.txt"), cwd: "/x") == nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: file("/tmp/scratch/x"), cwd: nil) == "Edit(/tmp/scratch/*)")
    }

    @Test func notebookUsesNotebookPath() {
        let list = AllowList(patterns: ["NotebookEdit(nb/*.ipynb)"])
        #expect(list.match(toolName: "NotebookEdit", toolInputJSON: file("/p/nb/a.ipynb", key: "notebook_path"), cwd: "/p") != nil)
        #expect(list.match(toolName: "NotebookEdit", toolInputJSON: file("/p/nb/a.ipynb"), cwd: "/p") == nil)
    }

    @Test func webFetchDomain() {
        let list = AllowList(patterns: ["WebFetch(domain:example.com)"])
        #expect(list.match(toolName: "WebFetch", toolInputJSON: url("https://example.com/a?b=c"), cwd: nil) != nil)
        #expect(list.match(toolName: "WebFetch", toolInputJSON: url("http://EXAMPLE.com"), cwd: nil) != nil)
        #expect(list.match(toolName: "WebFetch", toolInputJSON: url("https://docs.example.com/"), cwd: nil) == nil)
        #expect(list.match(toolName: "WebFetch", toolInputJSON: url("https://example.com.evil.net/"), cwd: nil) == nil)
        #expect(list.match(toolName: "WebFetch", toolInputJSON: url("https://evil.net/?u=example.com"), cwd: nil) == nil)
        #expect(list.match(toolName: "WebFetch", toolInputJSON: url("https://example.com@evil.net/"), cwd: nil) == nil)
        #expect(list.match(toolName: "WebFetch", toolInputJSON: url("ftp://example.com/"), cwd: nil) == nil)

        let sub = AllowList(patterns: ["WebFetch(domain:*.example.com)"])
        #expect(sub.match(toolName: "WebFetch", toolInputJSON: url("https://docs.example.com/"), cwd: nil) != nil)
        #expect(sub.match(toolName: "WebFetch", toolInputJSON: url("https://example.com/"), cwd: nil) == nil)
    }

    @Test func mcpTools() {
        let list = AllowList(patterns: ["mcp__github__get_issue", "mcp__linear__*", "mcp__notion"])
        #expect(list.match(toolName: "mcp__github__get_issue", toolInputJSON: "{}", cwd: nil) == "mcp__github__get_issue")
        #expect(list.match(toolName: "mcp__github__create_pr", toolInputJSON: "{}", cwd: nil) == nil)
        #expect(list.match(toolName: "mcp__linear__create_issue", toolInputJSON: "{}", cwd: nil) == "mcp__linear__*")
        #expect(list.match(toolName: "mcp__linearx__create_issue", toolInputJSON: "{}", cwd: nil) == nil)
        #expect(list.match(toolName: "mcp__notion__search", toolInputJSON: "{}", cwd: nil) == "mcp__notion")
        #expect(list.match(toolName: "mcp__linear__", toolInputJSON: "{}", cwd: nil) == nil)
    }

    @Test func computerToolsNeverMatch() {
        let list = AllowList(patterns: ["mcp__browser__*"])
        #expect(list.match(toolName: "mcp__browser__navigate", toolInputJSON: "{}", cwd: nil) != nil)
        #expect(list.match(toolName: "mcp__browser__computer", toolInputJSON: "{}", cwd: nil) == nil)
    }

    @Test func plainToolNames() {
        let list = AllowList(patterns: ["WebSearch"])
        #expect(list.match(toolName: "WebSearch", toolInputJSON: "{}", cwd: nil) == "WebSearch")
        #expect(list.match(toolName: "WebSearchX", toolInputJSON: "{}", cwd: nil) == nil)
    }

    @Test(arguments: [
        "", "  ", "*", "**", "Bash", "Bash(*)", "Bash(:*)", "Bash()", "Bash( :*)", "Bash(*:*)", "Bash(rm *)",
        "Bash(python3:*)", "Bash(bash -c:*)", "Bash(sh:*)", "Bash(sudo:*)", "Bash(env FOO=1:*)", "Bash(/bin/zsh:*)",
        "Bash(npm test; rm:*)",
        "computer", "Computer", "mcp__computer-use__left_click", "mcp__claude-in-chrome__computer", "mcp__computer-use__*",
        "mcp__*", "mcp__*__*", "mcp__", "mcp*", "mcp__srv__get_*", "mcp__srv__x(y)",
        "Edit", "Edit()", "Edit(/**)", "Edit(//**)", "Edit(~/**)", "Edit(~)", "Edit(/*/x)", "Edit(../x)", "Edit(src/../..)",
        "Write", "Read", "MultiEdit", "NotebookEdit",
        "WebFetch", "WebFetch(example.com)", "WebFetch(domain:)", "WebFetch(domain:*)", "WebFetch(domain:com)",
        "Bash(npm test", "Bash npm test)", "Ba sh(x)", "Foo(bar)", "Bash*", "*Edit", "Bash(echo \u{202E}x)",
    ])
    func validateRejects(_ pattern: String) {
        let err = AllowList.validate(pattern)
        #expect(err != nil, "\(pattern) 는 거절되어야 한다")
        #expect(err?.isEmpty == false)
    }

    @Test(arguments: [
        "Bash(npm test:*)", "Bash(git status)", "Bash(python3 -m pytest:*)", "Bash(sudo rm:*)", "Edit(src/**)", "Edit(**)",
        "Write(docs/*.md)", "Read(~/notes/**)", "Read(//etc/hosts)", "NotebookEdit(nb/*.ipynb)",
        "WebFetch(domain:example.com)", "WebFetch(domain:*.example.com)", "mcp__github__get_issue", "mcp__github__*",
        "mcp__notion", "WebSearch", "TodoWrite",
    ])
    func validateAccepts(_ pattern: String) {
        #expect(AllowList.validate(pattern) == nil, "\(pattern): \(AllowList.validate(pattern) ?? "")")
    }

    @Test func rejectionMessagesAreKorean() {
        #expect(AllowList.validate("Bash")?.contains("Bash 전체") == true)
        #expect(AllowList.validate("mcp__*")?.contains("MCP") == true)
        #expect(AllowList.validate("mcp__computer-use__click")?.contains("컴퓨터 유즈") == true)
    }

    @Test func invalidPatternsNeverMatch() {
        let list = AllowList(patterns: ["Bash", "*", "Bash(*)", "Bash(:*)", "mcp__*", "Edit", "Edit(/**)", "computer"])
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("ls"), cwd: "/") == nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: file("/etc/passwd"), cwd: "/") == nil)
        #expect(list.match(toolName: "mcp__a__b", toolInputJSON: "{}", cwd: nil) == nil)
        #expect(list.match(toolName: "computer", toolInputJSON: "{}", cwd: nil) == nil)
        #expect(list.patterns.count == 8)
    }

    @Test func returnsFirstMatchingOriginalPattern() {
        let list = AllowList(patterns: ["Bash", " Bash(npm test:*) ", "Bash(npm:*)"])
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("npm test"), cwd: nil) == " Bash(npm test:*) ")
        #expect(list.match(toolName: "Bash", toolInputJSON: bash("npm ci"), cwd: nil) == "Bash(npm:*)")
    }
}
