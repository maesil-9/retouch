import AppKit
import Foundation
@testable import RetouchCoreKit
import RetouchIPC
import Testing

/// 승인 패널의 내용: 읽기 쉽게 보이되, 에이전트가 준 인자를 빠뜨리거나 감추지 않는다
@MainActor
struct ApprovalContentTests {
    func request(_ tool: String, _ input: [String: Any], cwd: String = "/w/p", permission: Bool = true) -> HookRequest {
        let json = String(data: try! JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]), encoding: .utf8)!
        return HookRequest(toolName: tool, toolInputJSON: json, cwd: cwd, sessionID: "s", parentPID: 1, parentPath: nil,
                           stage: permission ? .permissionRequest : .preToolUse)
    }

    func item(_ r: HookRequest) -> ApprovalQueue.Item {
        ApprovalQueue.Item(id: "i", request: r, agent: "Claude Code", agentPID: 10, matched: "Bash(npm test:*)", received: Date(),
                           reply: { _ in }, shownAt: nil, deadline: Date().addingTimeInterval(30), requesterPID: 0)
    }

    func body(_ r: HookRequest) -> String { ApprovalContent.detail(r, compact: false).string }

    @Test func bashShowsCommandAndEveryOtherArgument() {
        let r = request("Bash", ["command": "npm test", "description": "Run tests", "timeout": 600000, "extra": ["a": 1]])
        let b = body(r)
        #expect(b.contains("npm test") && b.contains("Run tests"))
        #expect(b.contains("에이전트가 붙인 설명"))
        #expect(b.contains("timeout") && b.contains("600000") && b.contains("extra") && b.contains("\"a\":1"))
        #expect(ApprovalContent.headline(r).symbol == "terminal.fill")
    }

    @Test func dangerousFlagsBecomeWarningsAndFalseFlagsStayQuiet() {
        let on = request("Bash", ["command": "ls", "dangerouslyDisableSandbox": true, "run_in_background": true])
        let chips = ApprovalContent.warnings(on).map(\.text)
        #expect(chips.contains("샌드박스 밖에서 실행") && chips.contains("백그라운드로 실행"))
        #expect(ApprovalContent.warnings(on).first?.strong == true)
        let off = request("Bash", ["command": "ls", "dangerouslyDisableSandbox": false])
        #expect(ApprovalContent.warnings(off).isEmpty)
        #expect(!body(off).contains("dangerouslyDisableSandbox"))
        // 다른 도구에서는 같은 이름의 인자도 숨기지 않는다
        let mcp = request("mcp__x__y", ["dangerouslyDisableSandbox": false, "replace_all": true])
        #expect(body(mcp).contains("dangerouslyDisableSandbox") && body(mcp).contains("replace_all"))
    }

    @Test func editShowsRemovedAndAddedLines() {
        let r = request("Edit", ["file_path": "/w/p/a.swift", "old_string": "let x = 1\nprint(x)", "new_string": "let x = 2", "replace_all": true])
        let b = body(r)
        #expect(b.contains("− let x = 1") && b.contains("− print(x)") && b.contains("+ let x = 2"))
        #expect(!b.contains("replace_all"))
        #expect(ApprovalContent.warnings(r).map(\.text).contains("모두 바꾸기"))
    }

    @Test func multiEditWithUnexpectedKeysFallsBackToRaw() {
        let ok = request("MultiEdit", ["file_path": "/w/p/a", "edits": [["old_string": "a", "new_string": "b"]]])
        #expect(body(ok).contains("+ b") && !body(ok).contains("edits"))
        let odd = request("MultiEdit", ["file_path": "/w/p/a", "edits": [["old_string": "a", "new_string": "b", "sneaky": "x"]]])
        #expect(body(odd).contains("edits") && body(odd).contains("sneaky"))
    }

    @Test func writeWarnsAboutOverwriteAndOutsideTheProject() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("retouch-content-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: dir.appendingPathComponent("a.txt"))
        let over = request("Write", ["file_path": "a.txt", "content": "1\n2\n3"], cwd: dir.path)
        #expect(ApprovalContent.warnings(over).map(\.text).contains("이미 있는 파일을 덮어씀"))
        #expect(!ApprovalContent.warnings(over).map(\.text).contains("작업 폴더 밖"))
        #expect(body(over).contains("쓸 내용 · 3줄"))
        let fresh = request("Write", ["file_path": "new.txt", "content": "x"], cwd: dir.path)
        #expect(ApprovalContent.warnings(fresh).isEmpty)
        let outside = request("Write", ["file_path": "../escape.txt", "content": "x"], cwd: dir.path)
        #expect(ApprovalContent.warnings(outside).map(\.text).contains("작업 폴더 밖"))
        #expect(body(outside).contains("../escape.txt"))   // 경로를 고쳐 보이지 않는다
    }

    @Test func invisibleCharactersAreRevealedEverywhere() {
        let r = request("Bash", ["command": "echo safe\u{202E}fdp.exe", "description": "a\u{200B}b", "x\u{2060}": "y"])
        let b = body(r)
        #expect(b.contains("⟨U+202E⟩") && b.contains("⟨U+200B⟩") && b.contains("⟨U+2060⟩"))
    }

    @Test func urlHostStandsOut() {
        let r = request("WebFetch", ["url": "https://evil.example.net/login", "prompt": "find it"])
        let s = ApprovalContent.detail(r, compact: false)
        let range = (s.string as NSString).range(of: "evil.example.net")
        let font = s.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
        #expect(font?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(s.string.contains("find it"))
    }

    @Test func unparsableInputIsShownAsIs() {
        let r = HookRequest(toolName: "Bash", toolInputJSON: "not json", cwd: nil, sessionID: nil, parentPID: 1, parentPath: nil)
        #expect(body(r).contains("not json"))
    }

    @Test func batchListsEveryRequestWithItsSource() {
        let a = item(request("Bash", ["command": "npm test"]))
        let b = item(request("Edit", ["file_path": "/w/p/x", "old_string": "a", "new_string": "b"], permission: false))
        let s = ApprovalContent.body([a, b]).string
        #expect(s.contains("1  명령을 실행하려고 합니다") && s.contains("2  파일을 고치려고 합니다"))
        #expect(s.contains("에이전트의 권한 확인") && s.contains("허용 목록 · Bash(npm test:*)"))
        #expect(!s.hasSuffix("\n"))
    }

    @Test func countdownSaysWhatHappensAtTheEnd() {
        var i = item(request("Bash", ["command": "ls"]))
        i.deadline = Date(timeIntervalSince1970: 100)
        #expect(Overlays.countdownText(i, now: Date(timeIntervalSince1970: 58.5)) == "42초 뒤 패널만 내립니다")
        i = item(request("Bash", ["command": "ls"], permission: false))
        i.deadline = Date(timeIntervalSince1970: 100)
        #expect(Overlays.countdownText(i, now: Date(timeIntervalSince1970: 200)) == "0초 뒤 거부합니다")
    }

    @Test func panelFitsItsContent() {
        let short = item(request("Bash", ["command": "ls"]))
        let (small, _) = Overlays.approvalView([short], width: 700, maxHeight: 1000, grantable: false, grantMinutes: 0, target: nil)
        let long = item(request("Write", ["file_path": "/w/p/a", "content": (1...200).map(String.init).joined(separator: "\n")]))
        let (big, _) = Overlays.approvalView([long], width: 700, maxHeight: 600, grantable: true, grantMinutes: 10, target: nil)
        #expect(small.frame.height < 400)
        #expect(big.frame.height <= 600 && big.frame.height > small.frame.height)
    }

    @Test func sendPanelOrdersAndLabelsTargets() {
        let now = Date()
        let t = Overlays.PointTarget(name: "Claude Code", folder: "~/code/a", lastActive: now.addingTimeInterval(-125), send: {})
        #expect(Overlays.targetTitle(t, now: now).string == "Claude Code   ~/code/a   ·   2분 전 움직임")
        #expect(Overlays.activityText(now.addingTimeInterval(-5), now: now) == "방금 움직임")
        let ctx = PointedContext(app: "Safari", bundleID: nil, windowTitle: "T", element: .init(role: "AXLink", label: "Go\u{202E}", value: nil),
                                 url: "https://a.example/x", screenshotPNG: nil)
        #expect(Overlays.pointInfo(ctx).string.contains("⟨U+202E⟩"))
        #expect(Overlays.pointChips(ctx, hasImage: false).count == 2)
        #expect(AgentProcesses.workingDirectory(getpid()) == FileManager.default.currentDirectoryPath)
    }
}
