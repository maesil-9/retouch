import CoreGraphics
import Foundation
@testable import RetouchCoreKit
import RetouchIPC
import Testing
import TouchKit

/// 승인 줄: 한 번에 하나, 1초 전부터 보이던 요청에만 ✓, 거부 뒤 쉼, 도장 찍기 방지
@MainActor
struct ApprovalQueueTests {
    func request(_ tool: String = "Bash") -> HookRequest {
        HookRequest(toolName: tool, toolInputJSON: #"{"command":"npm test"}"#, cwd: "/tmp/p", sessionID: "s", parentPID: 1, parentPath: nil)
    }

    final class Box { var replies: [HookReply] = []; var shown: [String] = []; var hidden = 0 }

    func make() -> (ApprovalQueue, Box) {
        let q = ApprovalQueue()
        let box = Box()
        q.onShow = { box.shown.append($0.request.toolName) }
        q.onHide = { box.hidden += 1 }
        return (q, box)
    }

    @Test func checkTooSoonIsRefusedThenAccepted() throws {
        let (q, box) = make()
        let r = q.submit(request(), agent: "a", agentPID: 10, matched: "Bash(npm test:*)") { box.replies.append($0) }
        guard case .queued = r else { Issue.record("줄에 들어가지 않음"); return }
        #expect(box.shown == ["Bash"])
        let shown = try #require(q.current?.shownAt)
        // 패널이 뜨기 전에 시작한 획, 또는 뜬 지 1초가 안 된 획은 받지 않는다
        #expect(q.approve(strokeBegan: shown + 0.3, occluded: false) != nil)
        #expect(q.approve(strokeBegan: shown + 2, occluded: true) != nil)
        #expect(box.replies.isEmpty)
        #expect(q.approve(strokeBegan: shown + 1.2, occluded: false) == nil)
        #expect(box.replies.map(\.decision) == [.allow])
        #expect(!q.visible)
    }

    @Test func oneAtATime() throws {
        let (q, box) = make()
        _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        _ = q.submit(request("B"), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        #expect(box.shown == ["A"])
        q.deny()
        #expect(box.replies.map(\.decision) == [.deny])
        #expect(box.shown == ["A", "B"])
    }

    @Test func cooldownAfterDenyPassesThrough() {
        let (q, box) = make()
        _ = q.submit(request(), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        q.deny()
        let r = q.submit(request(), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        guard case .passthrough = r else { Issue.record("거부 직후에는 원래 확인 창으로 넘겨야 함"); return }
    }

    @Test func rubberStampingIsLimited() throws {
        let (q, box) = make()
        for _ in 0..<5 {
            _ = q.submit(request(), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
            let shown = try #require(q.current?.shownAt)
            #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        }
        let r = q.submit(request(), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        guard case .passthrough = r else { Issue.record("1분에 ✓ 다섯 번 뒤에는 원래 확인 창으로"); return }
    }

    @Test func freezeDeniesEverything() {
        let (q, box) = make()
        _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        _ = q.submit(request("B"), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        _ = q.submit(permission("C"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        q.denyAll(reason: "Retouch: 사람이 멈춤")
        #expect(box.replies.map(\.decision) == [.deny, .deny, .deny])
        #expect(!q.visible)
    }

    // 에이전트의 권한 요청

    func permission(_ tool: String = "Bash", session: String = "s", thread: String? = nil) -> HookRequest {
        HookRequest(toolName: tool, toolInputJSON: #"{"command":"rm -rf build"}"#, cwd: "/tmp/p", sessionID: session,
                    parentPID: 1, parentPath: nil, stage: .permissionRequest, threadID: thread)
    }

    @Test func permissionRequestIsApprovedOrDeniedByGesture() throws {
        let (q, box) = make()
        _ = q.submit(permission("A"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        let shown = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        _ = q.submit(permission("B", session: "t"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        q.deny()
        #expect(box.replies.map(\.decision) == [.allow, .deny])
    }

    @Test func permissionRequestTimeoutGoesBackToAgent() {
        let (q, box) = make()
        var hows: [ApprovalQueue.How] = []
        q.onDecided = { _, _, how in hows.append(how) }
        _ = q.submit(permission("A"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        _ = q.submit(permission("B", session: "t"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        q.tick(now: Date().addingTimeInterval(ApprovalQueue.timeout + 1))
        // 거부하지 않고 원래 확인 창으로 넘긴다. 줄에서 기다리던 것도
        #expect(box.replies.map(\.decision) == [.passthrough, .passthrough])
        #expect(hows == [.timedOut, .timedOut])
        #expect(!q.visible)
        // 거부가 아니므로 쉬지 않고 다음 요청을 받는다
        let next = q.submit(permission("C"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        guard case .queued = next else { Issue.record("시간 초과 뒤에도 받아야 함"); return }
    }

    @Test func allowListTimeoutStillDenies() {
        let (q, box) = make()
        _ = q.submit(request(), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        q.tick(now: Date().addingTimeInterval(ApprovalQueue.timeout + 1))
        #expect(box.replies.map(\.decision) == [.deny])
    }

    @Test func humanCanDeferPermissionRequestToAgent() {
        let (q, box) = make()
        _ = q.submit(request(), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        // 허용 목록의 요청은 넘길 수 없다
        #expect(q.deferToAgent().isEmpty)
        #expect(box.replies.isEmpty && q.visible)
        q.deny()
        #expect(box.replies.map(\.decision) == [.deny])
        // 거부 직후 5초는 새 요청을 받지 않으므로 새 줄로 본다
        let (q2, box2) = make()
        _ = q2.submit(permission(), agent: "a", agentPID: 10, matched: "") { box2.replies.append($0) }
        // 넘긴 요청의 에이전트를 돌려주어 그 창으로 갈 수 있게 한다
        #expect(q2.deferToAgent().map(\.pid) == [10])
        #expect(box2.replies.map(\.decision) == [.passthrough])
        #expect(!q2.visible)
    }

    @Test func parallelPermissionRequestsInOneSessionWait() {
        let (q, box) = make()
        // 나란히 도는 도구 호출(예: 웹 가져오기 둘)은 같은 대화에서 권한을 함께 묻는다
        _ = q.submit(permission("A"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        _ = q.submit(permission("B"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        #expect(box.replies.isEmpty)
        q.deny()
        #expect(box.shown == ["A", "B"])
    }

    @Test func nextToolCallInSameThreadWithdrawsAnsweredRequest() {
        let (q, box) = make()
        var hows: [ApprovalQueue.How] = []
        q.onDecided = { _, _, how in hows.append(how) }
        _ = q.submit(permission("A", session: "s"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        _ = q.submit(permission("B", session: "s", thread: "sub1"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        _ = q.submit(permission("C", session: "t"), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        let next = request()  // 대화 s의 본 흐름
        // 거의 같은 때 온 도구 실행 전 훅은 나란히 도는 호출이다
        q.toolCallStarted(next, now: Date().addingTimeInterval(0.2))
        #expect(box.replies.isEmpty)
        // 권한 요청 훅은 거두지 않는다
        q.toolCallStarted(permission("D"), now: Date().addingTimeInterval(5))
        #expect(box.replies.isEmpty)
        q.toolCallStarted(next, now: Date().addingTimeInterval(5))
        // 본 흐름의 A만 내린다. 하위 에이전트의 B와 다른 대화의 C는 그대로
        #expect(box.replies.map(\.decision) == [.passthrough])
        #expect(hows == [.answeredElsewhere])
        #expect(box.shown == ["A", "B"])
        var sub = request()
        sub.threadID = "sub1"
        q.toolCallStarted(sub, now: Date().addingTimeInterval(5))
        #expect(box.shown == ["A", "B", "C"])
        #expect(q.current?.request.sessionID == "t")
    }

    @Test func requestIsWithdrawnWhenHookProcessIsGone() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run()
        p.waitUntilExit()
        let gone = p.processIdentifier
        let (q, box) = make()
        var hows: [ApprovalQueue.How] = []
        q.onDecided = { _, _, how in hows.append(how) }
        _ = q.submit(permission(), agent: "a", agentPID: 10, matched: "", requesterPID: getpid()) { box.replies.append($0) }
        _ = q.submit(permission(session: "t"), agent: "a", agentPID: 10, matched: "", requesterPID: gone) { box.replies.append($0) }
        q.tick(now: Date())
        // 살아 있는 훅의 요청은 그대로, 사라진 훅의 요청은 내린다
        #expect(box.replies.map(\.decision) == [.passthrough])
        #expect(hows == [.withdrawn])
        #expect(q.visible && q.current?.requesterPID == getpid())
    }

    @Test func agentFinishingWithdrawsItsPermissionRequests() {
        let (q, box) = make()
        _ = q.submit(request(), agent: "a", agentPID: 10, matched: "m") { box.replies.append($0) }
        _ = q.submit(permission(), agent: "a", agentPID: 10, matched: "") { box.replies.append($0) }
        _ = q.submit(permission(session: "t"), agent: "b", agentPID: 11, matched: "") { box.replies.append($0) }
        q.withdraw { $0.agentPID == 10 && $0.request.isPermissionRequest }
        #expect(box.replies.map(\.decision) == [.passthrough])
        #expect(q.current?.request.isPermissionRequest == false)
    }
}

struct VisibleTextTests {
    @Test func revealsControlAndInvisibleCharacters() {
        let s = "rm\u{200B} -rf\u{202E}txt.exe\u{0007}"
        let r = Visible.reveal(s)
        #expect(r.contains("⟨U+200B⟩"))
        #expect(r.contains("⟨U+202E⟩"))
        #expect(r.contains("⟨U+0007⟩"))
        #expect(Visible.reveal("ok\nnext") == "ok\nnext")
    }

    @Test func truncatesLongArguments() {
        let r = Visible.reveal(String(repeating: "a", count: 1000), limit: 100)
        #expect(r.contains("900자 더"))
    }
}

struct ProcessTests {
    @Test func ancestryAndChildren() {
        let me = getpid()
        let chain = AgentProcesses.ancestry(me, depth: 4)
        #expect(chain.first == me)
        #expect(chain.contains(getppid()) || getppid() == 1)
        #expect(AgentProcesses.alive(me))
        #expect(AgentProcesses.path(of: me) != nil)
    }

    @Test func coreOptions() {
        let o = CoreOptions.parse(["x", "--dry-run", "--no-gate"])
        #expect(o.dryRun && o.noGate && !o.noXPC)
    }
}

struct StopTargetTests {
    @Test func childrenAndStartTime() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["5"]
        try p.run()
        defer { p.terminate() }
        let child = p.processIdentifier
        #expect(AgentProcesses.children(of: getpid()).contains(child))
        #expect(AgentProcesses.descendants(of: getpid()).contains(child))
        #expect(AgentProcesses.startTime(child) != nil)
        #expect(AgentProcesses.startTime(child) != AgentProcesses.startTime(getpid()))
        #expect(!AgentProcesses.isInteractiveShell(child))
    }

    @Test func neverStopsSelfAncestorsOrApple() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["5"]
        try p.run()
        defer { p.terminate() }
        let procs = AgentProcesses()
        // 자기 자신은 등록되지 않는다
        #expect(procs.register(pid: getpid(), via: "시험") == nil)
        #expect(procs.register(pid: p.processIdentifier, via: "시험") != nil)
        let targets = procs.stopTargets(extra: [getpid()])
        #expect(!targets.contains(p.processIdentifier))   // /bin/sleep은 Apple 서명
        #expect(!targets.contains(getpid()))
        #expect(Set(targets).isDisjoint(with: AgentProcesses.ancestry(getpid(), depth: 12)))
    }

    @Test func reusedPIDIsForgotten() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["5"]
        try p.run()
        let pid = p.processIdentifier
        let procs = AgentProcesses()
        _ = procs.register(pid: pid, via: "시험")
        #expect(procs.known[pid] != nil)
        p.terminate(); p.waitUntilExit()
        procs.prune()
        #expect(procs.known[pid] == nil)
    }
}

/// 묶음 승인: 사람이 고르고 ✓한 요청만, 같은 에이전트의 같은 요청에만, 기한 안에만
@MainActor
struct ApprovalGrantTests {
    func request(_ cmd: String, cwd: String = "/tmp/p") -> HookRequest {
        HookRequest(toolName: "Bash", toolInputJSON: #"{"command":"\#(cmd)"}"#, cwd: cwd, sessionID: "s", parentPID: 1, parentPath: nil)
    }

    @Test func grantOnlyWhenChosen() throws {
        let q = ApprovalQueue()
        let me = getpid()
        _ = q.submit(request("swift test"), agent: "a", agentPID: me, matched: "m") { _ in }
        var shown = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        #expect(q.activeGrant(for: request("swift test"), agentPID: me) == nil)

        _ = q.submit(request("swift test"), agent: "a", agentPID: me, matched: "m") { _ in }
        q.setGrantChosen(true)
        shown = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        let g = try #require(q.activeGrant(for: request("swift test"), agentPID: me))
        #expect(g.what == "Bash: swift test")
        #expect(abs(g.until.timeIntervalSinceNow - 600) < 5)
        // 다른 명령, 다른 폴더, 다른 에이전트에는 맞지 않는다
        #expect(q.activeGrant(for: request("swift build"), agentPID: me) == nil)
        #expect(q.activeGrant(for: request("swift test", cwd: "/tmp/q"), agentPID: me) == nil)
        #expect(q.activeGrant(for: request("swift test"), agentPID: me + 100_000) == nil)
        // 다음 요청은 다시 고르지 않으면 묶음 승인을 만들지 않는다
        #expect(!q.grantChosen)
        q.clearGrants()
        #expect(q.activeGrant(for: request("swift test"), agentPID: me) == nil)
    }

    @Test func zeroMinutesIgnoresChoice() throws {
        let q = ApprovalQueue()
        q.grantMinutes = 0
        _ = q.submit(request("swift test"), agent: "a", agentPID: getpid(), matched: "m") { _ in }
        q.setGrantChosen(true)
        #expect(!q.grantChosen)
        let shown = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        #expect(q.grants.isEmpty)
    }

    @Test func unknownAgentNeverGetsGrant() throws {
        let q = ApprovalQueue()
        _ = q.submit(request("swift test"), agent: "a", agentPID: 0, matched: "m") { _ in }
        q.setGrantChosen(true)
        #expect(!q.grantChosen)
        let shown = try #require(q.current?.shownAt)
        #expect(q.approve(strokeBegan: shown + 1.5, occluded: false) == nil)
        #expect(q.grants.isEmpty)
        #expect(q.activeGrant(for: request("swift test"), agentPID: 0) == nil)
    }

    @Test func denyDropsChoice() {
        let q = ApprovalQueue()
        _ = q.submit(request("x"), agent: "a", agentPID: getpid(), matched: "m") { _ in }
        q.setGrantChosen(true)
        q.deny()
        #expect(!q.grantChosen)
        #expect(q.grants.isEmpty)
    }
}

/// 멈춘 순간의 포인터 표시: 이미 눌렀는지, 누르기 전에 멈췄는지
struct PointerMarksTests {
    let a = CGPoint(x: 100, y: 200)
    let b = CGPoint(x: 640, y: 420)

    func kinds(_ m: [PointerMark]) -> [PointerMark.Kind] { m.map(\.kind) }

    @Test func clickedThenMovedAway() {
        let m = PointerMarks.atFreeze(now: 100, since: nil, lastClick: (a, 97), lastMove: (b, 99.5))
        #expect(kinds(m) == [.clicked, .stoppedBefore])
        #expect(m[0].location == a && m[1].location == b)
        #expect(abs(m[0].age - 3) < 1e-9)
    }

    @Test func movedThenClickedSameSpotShowsOnlyClick() {
        let m = PointerMarks.atFreeze(now: 100, since: nil, lastClick: (a, 99), lastMove: (a, 98.9))
        #expect(kinds(m) == [.clicked])
    }

    @Test func smallDriftAfterClickIsTheSameSpot() {
        let m = PointerMarks.atFreeze(now: 100, since: nil, lastClick: (a, 99), lastMove: (CGPoint(x: a.x + 3, y: a.y + 4), 99.5))
        #expect(kinds(m) == [.clicked])
    }

    @Test func movedWithoutClickingIsStoppedBefore() {
        let m = PointerMarks.atFreeze(now: 100, since: nil, lastClick: nil, lastMove: (b, 99))
        #expect(kinds(m) == [.stoppedBefore])
    }

    @Test func oldInputIsNotShown() {
        let m = PointerMarks.atFreeze(now: 100, since: nil, lastClick: (a, 60), lastMove: (b, 69))
        #expect(m.isEmpty)
        // 오래된 클릭 뒤 새 이동만 있으면 누르기 전에 멈춘 곳만 보인다
        let n = PointerMarks.atFreeze(now: 100, since: nil, lastClick: (a, 60), lastMove: (b, 95))
        #expect(kinds(n) == [.stoppedBefore])
    }

    @Test func inputBeforeLastResumeIsNotShown() {
        let m = PointerMarks.atFreeze(now: 100, since: 98, lastClick: (a, 97), lastMove: (b, 97.5))
        #expect(m.isEmpty)
    }

    @Test func labelsSayWhenItWasPressed() {
        #expect(PointerMark(kind: .clicked, location: a, age: 0.4).label == "이미 누름 · 멈추기 직전")
        #expect(PointerMark(kind: .clicked, location: a, age: 2.6).label == "이미 누름 · 멈추기 3초 전")
        #expect(PointerMark(kind: .stoppedBefore, location: b, age: 1).label == "누르기 전에 멈춤")
    }
}
