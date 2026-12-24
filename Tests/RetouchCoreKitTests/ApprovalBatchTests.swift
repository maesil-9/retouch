import Foundation
@testable import RetouchCoreKit
import RetouchIPC
import Testing

/// 쌓인 요청 한꺼번에 승인: 한 패널에 모두, ✓는 1초 전부터 보이던 것만, X는 모두 거부
@MainActor
struct ApprovalBatchTests {
    func request(_ tool: String) -> HookRequest {
        HookRequest(toolName: tool, toolInputJSON: #"{"command":"npm test"}"#, cwd: "/tmp/p", sessionID: "s", parentPID: 1, parentPath: nil)
    }

    final class Box {
        var replies: [String: HookReply] = [:]
        var hows: [String: ApprovalQueue.How] = [:]
        var shown = 0, changed = 0, hidden = 0
    }

    func make(batch: Bool = true) -> (ApprovalQueue, Box) {
        let q = ApprovalQueue()
        q.batch = batch
        let box = Box()
        q.onShow = { _ in box.shown += 1 }
        q.onChange = { box.changed += 1 }
        q.onHide = { box.hidden += 1 }
        q.onDecided = { i, _, how in box.hows[i.request.toolName] = how }
        return (q, box)
    }

    func submit(_ q: ApprovalQueue, _ box: Box, _ tool: String) {
        let r = q.submit(request(tool), agent: "a", agentPID: 10, matched: "m") { box.replies[tool] = $0 }
        guard case .queued = r else { Issue.record("\(tool)가 줄에 들어가지 않음"); return }
    }

    @Test func allPendingShareOnePanel() {
        let (q, box) = make()
        for t in ["A", "B", "C"] { submit(q, box, t) }
        #expect(q.shown.map(\.request.toolName) == ["A", "B", "C"])
        #expect(box.shown == 1 && box.changed == 2)
        #expect(q.summary?.count == 3)
    }

    @Test func checkApprovesOnlyWhatWasVisibleASecondBefore() throws {
        let (q, box) = make()
        submit(q, box, "A")
        submit(q, box, "B")
        usleep(20_000)
        submit(q, box, "C")
        let b = try #require(q.shown.first { $0.request.toolName == "B" }?.shownAt)
        let c = try #require(q.shown.first { $0.request.toolName == "C" }?.shownAt)
        #expect(c > b)
        // A, B는 1초 넘게 보였고 C는 아직 1초가 안 됐다
        #expect(q.approve(strokeBegan: (b + c) / 2 + ApprovalQueue.showBeforeStroke, occluded: false) == nil)
        #expect(box.replies["A"]?.decision == .allow && box.replies["B"]?.decision == .allow)
        #expect(box.replies["C"] == nil)
        #expect(box.hows["A"] == .check(grantMinutes: nil, together: 2))
        // C는 새 패널에 다시 뜨고, 보이기 시작한 때도 새로 잡는다
        #expect(q.shown.map(\.request.toolName) == ["C"])
        #expect(box.shown == 2)
        #expect(try #require(q.current?.shownAt) > c)
    }

    @Test func tooSoonApprovesNothing() throws {
        let (q, box) = make()
        submit(q, box, "A")
        submit(q, box, "B")
        let a = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: a + 0.5, occluded: false) != nil)
        #expect(box.replies.isEmpty && q.shown.count == 2)
    }

    @Test func crossDeniesEverythingShown() {
        let (q, box) = make()
        for t in ["A", "B", "C"] { submit(q, box, t) }
        q.deny()
        #expect(box.replies.values.allSatisfy { $0.decision == .deny } && box.replies.count == 3)
        #expect(!q.visible)
    }

    @Test func withdrawingOneKeepsTheRest() {
        let (q, box) = make()
        for t in ["A", "B"] { submit(q, box, t) }
        let changed = box.changed
        q.withdraw { $0.request.toolName == "A" }
        #expect(box.replies["A"]?.decision == .passthrough)
        #expect(q.shown.map(\.request.toolName) == ["B"])
        #expect(box.changed == changed + 1 && box.hidden == 0)
    }

    @Test func eachRequestTimesOutOnItsOwn() {
        let (q, box) = make()
        submit(q, box, "A")
        submit(q, box, "B")
        q.tick(now: Date().addingTimeInterval(ApprovalQueue.timeout + 1))
        #expect(box.replies.count == 2 && box.replies.values.allSatisfy { $0.decision == .deny })
        #expect(!q.visible)
    }

    @Test func batchHoldsMoreRequests() {
        let (q, box) = make()
        for k in 0..<ApprovalQueue.batchCapacity { submit(q, box, "T\(k)") }
        let r = q.submit(request("over"), agent: "a", agentPID: 10, matched: "m") { _ in }
        guard case .passthrough(.full) = r else { Issue.record("가득 찬 줄"); return }
        let (single, _) = make(batch: false)
        for k in 0..<ApprovalQueue.capacity { _ = single.submit(request("T\(k)"), agent: "a", agentPID: 10, matched: "m") { _ in } }
        guard case .passthrough = single.submit(request("over"), agent: "a", agentPID: 10, matched: "m", reply: { _ in }) else {
            Issue.record("평소에는 다섯 개까지"); return
        }
        #expect(single.shown.count == 1)
    }

    @Test func skippedRequestsSayWhy() throws {
        let (q, box) = make(batch: false)
        submit(q, box, "A")
        q.deny()
        guard case .passthrough(.cooldown) = q.submit(request("B"), agent: "a", agentPID: 10, matched: "m", reply: { _ in }) else {
            Issue.record("거부 직후"); return
        }
        let (r, rbox) = make(batch: false)
        for k in 0..<5 {
            submit(r, rbox, "T\(k)")
            let shown = try #require(r.current?.shownAt)
            #expect(r.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        }
        guard case .passthrough(.rubberStamp) = r.submit(request("C"), agent: "a", agentPID: 10, matched: "m", reply: { _ in }) else {
            Issue.record("1분에 ✓ 다섯 번"); return
        }
        #expect(ApprovalQueue.Skip.rubberStamp.label.contains("✓"))
    }

    @Test func oneCheckForManyCountsOnceAgainstRubberStamping() throws {
        let (q, box) = make()
        for round in 0..<4 {
            for t in ["A\(round)", "B\(round)", "C\(round)"] { submit(q, box, t) }
            let last = try #require(q.shown.last?.shownAt)
            #expect(q.approve(strokeBegan: last + 1.5, occluded: false) == nil)
        }
        #expect(box.replies.count == 12)
        submit(q, box, "after")
    }
}

/// 자동 승인: 사람이 패널에서 고르고 ✓해야 시작, 정한 시간만, 끝내면 끝
@MainActor
struct ApprovalAutoTests {
    func request(_ tool: String) -> HookRequest {
        HookRequest(toolName: tool, toolInputJSON: #"{"command":"npm test"}"#, cwd: "/tmp/p", sessionID: "s", parentPID: 1, parentPath: nil)
    }

    @Test func startsOnlyWhenChosenAndEnabled() throws {
        let q = ApprovalQueue()
        _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { _ in }
        q.setAutoChosen(true)
        #expect(!q.autoChosen)   // 설정에서 꺼져 있으면 고를 수 없다
        var shown = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        #expect(q.activeAuto() == nil)

        q.autoMinutes = 60
        _ = q.submit(request("B"), agent: "a", agentPID: 10, matched: "m") { _ in }
        shown = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        #expect(q.activeAuto() == nil)   // 고르지 않고 ✓만 했다
    }

    @Test func checkWithChoiceStartsAndApprovesWaitingRequests() throws {
        let q = ApprovalQueue()
        q.autoMinutes = 120
        var hows: [String: ApprovalQueue.How] = [:]
        var replies: [String: HookReply] = [:]
        q.onDecided = { i, r, how in hows[i.request.toolName] = how; replies[i.request.toolName] = r }
        _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { _ in }
        _ = q.submit(request("B"), agent: "b", agentPID: 11, matched: "m") { _ in }
        q.setAutoChosen(true)
        #expect(q.autoChosen)
        let shown = try #require(q.current?.shownAt)
        let now = Date()
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false, now: now) == nil)
        let until = try #require(q.activeAuto(now: now))
        #expect(abs(until.timeIntervalSince(now) - 7200) < 1)
        #expect(hows["A"] == .check(grantMinutes: nil, together: 1, autoUntil: until))
        // 줄에서 기다리던 다른 에이전트의 요청도 자동 승인으로 허용한다
        #expect(hows["B"] == .auto(until: until) && replies["B"]?.decision == .allow)
        #expect(!q.visible && !q.autoChosen)
    }

    @Test func choiceDoesNotCarryOverAfterDeny() throws {
        let q = ApprovalQueue()
        q.autoMinutes = 60
        _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { _ in }
        q.setAutoChosen(true)
        q.deny()
        #expect(!q.autoChosen && q.activeAuto() == nil)
    }

    @Test func endsByTimeStopOrSettings() throws {
        let q = ApprovalQueue()
        q.autoMinutes = 60
        func start(at now: Date) throws {
            _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { _ in }
            q.setAutoChosen(true)
            let shown = try #require(q.current?.shownAt)
            #expect(q.approve(strokeBegan: shown + 1.5, occluded: false, now: now) == nil)
        }
        let now = Date()
        try start(at: now)
        #expect(q.activeAuto(now: now.addingTimeInterval(3599)) != nil)
        #expect(q.activeAuto(now: now.addingTimeInterval(3601)) == nil)

        try start(at: Date())
        #expect(q.stopAuto())
        #expect(q.activeAuto() == nil && !q.stopAuto())

        // 설정에서 시간을 줄이면 이미 시작한 것도 줄고, 끄면 끝난다
        try start(at: Date())
        q.limitAuto(minutes: 15)
        #expect(try #require(q.activeAuto()).timeIntervalSinceNow < 15 * 60 + 1)
        q.limitAuto(minutes: 0)
        #expect(q.activeAuto() == nil)
    }

    @Test func neverLongerThanAWeek() throws {
        let q = ApprovalQueue()
        q.limitAuto(minutes: 20_000)
        #expect(q.autoMinutes == ApprovalQueue.maxAutoMinutes)
        q.autoMinutes = 20_000
        _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { _ in }
        q.setAutoChosen(true)
        let shown = try #require(q.current?.shownAt)
        let now = Date()
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false, now: now) == nil)
        #expect(try #require(q.activeAuto(now: now)).timeIntervalSince(now) <= 7 * 24 * 3600 + 1)
    }

    @Test func auditText() {
        let until = Date()
        #expect(ApprovalQueue.How.check(grantMinutes: nil).audit == "✓")
        #expect(ApprovalQueue.How.check(grantMinutes: 10, together: 3).audit == "✓ (3개 한꺼번에, 10분 허용)")
        #expect(ApprovalQueue.How.check(grantMinutes: nil, autoUntil: until).audit.contains("자동 승인 시작"))
        #expect(ApprovalQueue.How.auto(until: until).audit.hasPrefix("자동 승인"))
    }
}
