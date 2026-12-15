import AgentBridge
import Foundation
import RetouchIPC
import TouchKit

/// 훅이 보낸 승인 요청. 한 번에 하나씩 화면 가운데 패널에 띄운다.
/// ✓는 그리기 시작 1초 전부터 보이던 그 요청에만 적용된다.
/// 60초가 지나면 허용 목록의 요청은 거부하고, 에이전트의 권한 요청은 패널만 내린다 (에이전트의 확인 창은 함께 떠 있다).
final class ApprovalQueue {
    struct Item {
        let id: String
        let request: HookRequest
        let agent: String
        let agentPID: pid_t
        let matched: String
        let received: Date
        let reply: (HookReply) -> Void
        var shownAt: Double?
        var deadline: Date
        /// 결정을 기다리는 훅 프로세스. 사라지면(에이전트가 다른 곳에서 답을 받아 훅을 거둠) 요청을 내린다. 0이면 보지 않는다
        var requesterPID: pid_t = 0
    }

    static let timeout: TimeInterval = 60
    static let showBeforeStroke: Double = 1.0
    /// 이보다 오래 떠 있던 권한 요청만 '에이전트 창에서 답했다'고 본다. 나란히 도는 도구 호출의 훅은 거의 같은 때 온다
    static let answeredElsewhereAfter: TimeInterval = 1

    /// 어떻게 정해졌는지. 감사 기록에는 audit을, 활동 목록에는 label을 쓴다
    enum How: Equatable {
        case check(grantMinutes: Int?)
        case cross
        case frozen
        case timedOut
        /// 사람이 패널에서 '에이전트 창에서 답하기'를 눌렀다
        case deferred
        /// 에이전트가 요청을 거뒀다 (훅이 끝났거나, 같은 흐름의 다음 도구 호출이 시작됐거나, 할 일을 마쳤다)
        case withdrawn

        var audit: String {
            switch self {
            case .check(nil): "✓"
            case .check(let m?): "✓ (\(m)분 허용)"
            case .cross: "✗"
            case .frozen: "멈춤"
            case .timedOut: "시간 초과"
            case .deferred: "에이전트 창으로 넘김"
            case .withdrawn: "에이전트가 거둠"
            }
        }

        var label: String {
            switch self {
            case .check(nil): "✓"
            case .check(let m?): String(localized: "✓ (\(m)분 허용)")
            case .cross: "✗"
            case .frozen: String(localized: "멈춤")
            case .timedOut: String(localized: "시간 초과")
            case .deferred: String(localized: "에이전트 창으로 넘김")
            case .withdrawn: String(localized: "에이전트가 거둠")
            }
        }
    }

    /// 사람이 '같은 요청은 다시 묻지 않기'를 고르고 ✓한 것. 기한 안에는 같은 에이전트의 같은 요청을 ✓ 없이 허용한다
    struct Grant {
        let key: String
        let agentPID: pid_t
        let agent: String
        let what: String
        let until: Date
    }

    private(set) var current: Item?
    private var queue: [Item] = []
    private(set) var grants: [Grant] = []
    /// 묶음 승인 기한(분). 0이면 묶음 승인을 받지 않는다
    var grantMinutes = 10
    /// 지금 패널에서 사람이 '다시 묻지 않기'를 골랐는지
    private(set) var grantChosen = false
    private var approvals: [Date] = []
    private var denyCooldownUntil = Date.distantPast
    private var perAgent: [pid_t: [Date]] = [:]
    private var timer: Timer?

    /// 패널을 띄우고 내린다 (메인 스레드)
    var onShow: ((Item) -> Void)?
    var onHide: (() -> Void)?
    var onDecided: ((Item, HookReply, How) -> Void)?

    var visible: Bool { current != nil }

    enum Admission { case queued, passthrough(String) }

    /// 요청을 받을지 정한다. 받으면 결정이 날 때 reply가 불린다.
    func submit(_ req: HookRequest, agent: String, agentPID: pid_t, matched: String, requesterPID: pid_t = 0,
                reply: @escaping (HookReply) -> Void) -> Admission {
        let now = Date()
        if now < denyCooldownUntil { return .passthrough("거부 직후 잠시 쉼") }
        approvals.removeAll { now.timeIntervalSince($0) > 60 }
        // 도장 찍기 방지: 1분에 다섯 번 넘게 ✓하면 원래 확인 창으로
        if approvals.count >= 5 { return .passthrough("1분에 ✓ 다섯 번 넘음") }
        var recent = (perAgent[agentPID] ?? []).filter { now.timeIntervalSince($0) < 60 }
        if recent.count >= 20 { return .passthrough("에이전트별 요청 수 제한") }
        if queue.count >= 4 { return .passthrough("대기 줄이 가득 참") }
        recent.append(now)
        perAgent[agentPID] = recent
        let item = Item(id: UUID().uuidString, request: req, agent: agent, agentPID: agentPID, matched: matched, received: now,
                        reply: reply, shownAt: nil, deadline: now.addingTimeInterval(Self.timeout), requesterPID: requesterPID)
        queue.append(item)
        advance()
        ensureTimer()
        return .queued
    }

    /// 도구 실행 전 훅이 왔다. 같은 흐름에서 권한을 묻던 호출은 그동안 막혀 있으므로, 다음 호출이 시작됐다면
    /// 사람이 에이전트 창에서 이미 답한 것이다 (Claude Code는 확인 창의 답을 받아도 훅을 끝내지 않는다)
    func toolCallStarted(_ req: HookRequest, now: Date = Date()) {
        guard !req.isPermissionRequest, req.sessionID != nil else { return }
        withdraw {
            $0.request.isPermissionRequest && $0.request.sameThread(as: req)
                && now.timeIntervalSince($0.received) >= Self.answeredElsewhereAfter
        }
    }

    /// ✓ 처리. 그리기를 시작한 시각(MonoClock)이 패널을 띄운 뒤 1초 이상이어야 한다.
    func approve(strokeBegan: Double, occluded: Bool) -> String? {
        guard let cur = current, let shown = cur.shownAt else { return nil }
        if occluded { return String(localized: "다른 창이 승인 패널을 가리고 있어 ✓를 받지 않음") }
        if strokeBegan - shown < Self.showBeforeStroke { return String(localized: "패널이 뜬 지 1초가 안 되어 ✓를 받지 않음") }
        approvals.append(Date())
        // 어느 에이전트인지 모르면(pid 0) 묶음 승인을 만들지 않는다
        if grantChosen && grantMinutes > 0 && cur.agentPID > 0 {
            let g = Self.grantKey(cur.request)
            grants.removeAll { $0.key == g.key && $0.agentPID == cur.agentPID }
            grants.append(Grant(key: g.key, agentPID: cur.agentPID, agent: cur.agent, what: g.what,
                                until: Date().addingTimeInterval(Double(grantMinutes) * 60)))
            finish(HookReply(decision: .allow, reason: String(localized: "Retouch: 트랙패드 ✓로 승인 (\(grantMinutes)분 동안 같은 요청 허용)")),
                   how: .check(grantMinutes: grantMinutes))
        } else {
            finish(HookReply(decision: .allow, reason: String(localized: "Retouch: 트랙패드 ✓로 승인")), how: .check(grantMinutes: nil))
        }
        return nil
    }

    /// 사람이 패널의 '다시 묻지 않기'를 바꿨다
    func setGrantChosen(_ on: Bool) {
        guard let cur = current, cur.agentPID > 0, grantMinutes > 0 else { return }
        grantChosen = on
    }

    /// 기한 안의 묶음 승인이 이 요청에 맞는지
    func activeGrant(for req: HookRequest, agentPID: pid_t) -> Grant? {
        guard agentPID > 0 else { return nil }
        let now = Date()
        grants.removeAll { $0.until <= now || !AgentProcesses.alive($0.agentPID) }
        let key = Self.grantKey(req).key
        return grants.first { $0.key == key && $0.agentPID == agentPID }
    }

    /// 멈추면 묶음 승인을 모두 거둔다
    func clearGrants() { grants.removeAll() }

    static func grantKey(_ req: HookRequest) -> (key: String, what: String) {
        ToolSummary.grantKey(toolName: req.toolName, inputJSON: req.toolInputJSON, cwd: req.cwd)
    }

    func deny(reason: String = String(localized: "Retouch: 사람이 거부"), how: How = .cross) {
        guard current != nil else { return }
        denyCooldownUntil = Date().addingTimeInterval(5)
        finish(HookReply(decision: .deny, reason: reason), how: how)
    }

    /// 사람이 패널에서 '에이전트 창에서 답하기'를 눌렀다. 에이전트의 권한 요청만 넘길 수 있다
    func deferToAgent() {
        guard let cur = current, cur.request.isPermissionRequest else { return }
        finish(HookReply(decision: .passthrough), how: .deferred)
    }

    /// 보이는 것이든 줄에서 기다리는 것이든 조건에 맞는 요청이 있는지
    func has(where match: (Item) -> Bool) -> Bool {
        (current.map(match) ?? false) || queue.contains(where: match)
    }

    /// 조건에 맞는 요청을 결정 없이 내린다 (보고 있던 것이면 패널도 내린다). 훅에는 원래 흐름으로 답한다
    func withdraw(where match: (Item) -> Bool) {
        let gone = queue.filter(match)
        queue.removeAll(where: match)
        for i in gone {
            i.reply(HookReply(decision: .passthrough))
            onDecided?(i, HookReply(decision: .passthrough), .withdrawn)
        }
        if let cur = current, match(cur) { finish(HookReply(decision: .passthrough), how: .withdrawn) }
    }

    func denyAll(reason: String) {
        let all = (current.map { [$0] } ?? []) + queue
        queue.removeAll()
        current = nil
        grantChosen = false
        onHide?()
        for i in all {
            i.reply(HookReply(decision: .deny, reason: reason))
            onDecided?(i, HookReply(decision: .deny, reason: reason), .frozen)
        }
    }

    var summary: ApprovalSummary? {
        guard let c = current else { return nil }
        return ApprovalSummary(id: c.id, tool: c.request.toolName, agent: c.agent, expires: c.deadline)
    }

    private func finish(_ reply: HookReply, how: How) {
        guard let cur = current else { return }
        current = nil
        grantChosen = false
        onHide?()
        cur.reply(reply)
        onDecided?(cur, reply, how)
        advance()
    }

    private func advance() {
        guard current == nil, !queue.isEmpty else { return }
        var next = queue.removeFirst()
        next.shownAt = MonoClock.now()
        current = next
        onShow?(next)
    }

    private func ensureTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick(now: Date()) }
    }

    /// 기한이 지났을 때의 답. 에이전트의 권한 요청은 원래 확인 창으로, 허용 목록의 요청은 거부
    static func timeoutReply(_ i: Item) -> HookReply {
        i.request.isPermissionRequest ? HookReply(decision: .passthrough)
            : HookReply(decision: .deny, reason: String(localized: "Retouch: 60초 동안 응답이 없어 거부"))
    }

    /// 0.5초마다 기한과 훅 프로세스를 본다 (시험은 시각을 넘겨 부른다)
    func tick(now: Date) {
        // 훅이 사라진 요청은 답할 곳이 없다
        withdraw { $0.requesterPID > 0 && !AgentProcesses.alive($0.requesterPID) }
        // 기한이 지난 요청이 줄에서 올라와도 같은 번에 처리한다
        while let cur = current, now >= cur.deadline {
            if !cur.request.isPermissionRequest { denyCooldownUntil = now.addingTimeInterval(2) }
            finish(Self.timeoutReply(cur), how: .timedOut)
        }
        // 줄에서 기다리다 기한이 지난 요청
        let expired = queue.filter { now >= $0.deadline }
        queue.removeAll { now >= $0.deadline }
        for i in expired {
            let r = Self.timeoutReply(i)
            i.reply(r)
            onDecided?(i, r, .timedOut)
        }
        if current == nil && queue.isEmpty { timer?.invalidate(); timer = nil }
    }
}
