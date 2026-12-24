import AgentBridge
import Foundation
import RetouchConfig
@testable import RetouchCoreKit
import RetouchIPC
import Testing

/// 자동 승인 중에도 항상 묻기 목록에 맞는 요청은 사람에게 묻는다
@MainActor
struct ApprovalAlwaysAskTests {
    func request(_ tool: String) -> HookRequest {
        HookRequest(toolName: tool, toolInputJSON: #"{"command":"git push"}"#, cwd: "/tmp/p", sessionID: "s", parentPID: 1, parentPath: nil)
    }

    @Test func startingAutoApproveLeavesAlwaysAskRequestsWaiting() throws {
        let q = ApprovalQueue()
        q.autoMinutes = 60
        var hows: [String: ApprovalQueue.How] = [:]
        q.onDecided = { i, _, how in hows[i.request.toolName] = how }
        _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { _ in }
        _ = q.submit(request("B"), agent: "a", agentPID: 10, matched: "m", alwaysAsk: "Bash(git push:*)") { _ in }
        _ = q.submit(request("C"), agent: "a", agentPID: 10, matched: "m") { _ in }
        q.setAutoChosen(true)
        let shown = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        let until = try #require(q.activeAuto())
        #expect(hows["C"] == .auto(until: until))
        // B는 자동 승인되지 않고 패널에 올라온다. 자동 승인 중에 묻는다는 표시와 함께
        #expect(hows["B"] == nil)
        let b = try #require(q.current)
        #expect(b.request.toolName == "B" && b.askedDuringAuto && b.alwaysAsk == "Bash(git push:*)")
        #expect(ApprovalContent.chips(b).contains { $0.strong && $0.text.contains("Bash(git push:*)") })
        #expect(ApprovalContent.tone(b) == .alert)
    }

    @Test func requestsDuringAutoApproveAreMarked() throws {
        let q = ApprovalQueue()
        q.autoMinutes = 60
        _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { _ in }
        q.setAutoChosen(true)
        let shown = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        #expect(q.activeAuto() != nil)
        _ = q.submit(request("B"), agent: "a", agentPID: 10, matched: "m", alwaysAsk: "Bash(git push:*)") { _ in }
        #expect(q.current?.askedDuringAuto == true)
        // 자동 승인 중이 아닐 때 들어온 요청에는 표시하지 않는다
        let r = ApprovalQueue()
        _ = r.submit(request("C"), agent: "a", agentPID: 10, matched: "m", alwaysAsk: "Bash(git push:*)") { _ in }
        #expect(r.current?.askedDuringAuto == false)
        #expect(!ApprovalContent.chips(try #require(r.current)).contains { $0.text.contains("Bash(git push:*)") })
    }

    @Test func defaultListIsValidAndCatchesTheUsualSuspects() {
        for p in AgentSettings.defaultAlwaysAsk { #expect(AskList.validate(p) == nil, "\(p)") }
        let list = AskList(patterns: AgentSettings.defaultAlwaysAsk)
        func bash(_ c: String) -> String? {
            let j = String(data: try! JSONSerialization.data(withJSONObject: ["command": c]), encoding: .utf8)!
            return list.match(toolName: "Bash", toolInputJSON: j, cwd: "/w")
        }
        for c in ["cd repo && git push origin main", "rm -rf build", "sudo launchctl list", "security find-generic-password -s x",
                  "git reset --hard HEAD~1", "gh release create v1", "npm publish"] {
            #expect(bash(c) != nil, "\(c)")
        }
        for c in ["npm test", "git status", "swift build", "ls -la", "git commit -m 'x'"] {
            #expect(bash(c) == nil, "\(c)")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(list.match(toolName: "Write", toolInputJSON: #"{"file_path":"\#(home)/.claude/settings.json"}"#, cwd: "/w") != nil)
        #expect(list.match(toolName: "Edit", toolInputJSON: #"{"file_path":"/w/src/a.swift"}"#, cwd: "/w") == nil)
    }

    @Test func panelWordingSaysWhatIsExcepted() {
        var s = Overlays.ApprovalHintState(autoOn: true, autoMinutes: 1440)
        #expect(Overlays.hintText(s).contains(Overlays.durationText(minutes: 1440)))
        s.autoExcept = true
        #expect(Overlays.hintText(s) != Overlays.hintText(Overlays.ApprovalHintState(autoOn: true, autoMinutes: 1440)))
    }
}
