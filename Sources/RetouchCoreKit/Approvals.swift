import AgentBridge
import Foundation
import RetouchIPC
import TouchKit

/// 훅이 보낸 승인 요청. 한 번에 하나씩 화면 가운데 패널에 띄운다.
/// ✓는 그리기 시작 1초 전부터 보이던 그 요청에만 적용된다. 60초가 지나면 거부한다.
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
    }

    static let timeout: TimeInterval = 60
    static let showBeforeStroke: Double = 1.0

    /// 어떻게 정해졌는지. 감사 기록에는 audit을, 활동 목록에는 label을 쓴다
    enum How: Equatable {
        case check(grantMinutes: Int?)
        case cross
        case frozen
        case timedOut

        var audit: String {
            switch self {
            case .check(nil): "✓"
            case .check(let m?): "✓ (\(m)분 허용)"
            case .cross: "✗"
            case .frozen: "멈춤"
            case .timedOut: "시간 초과"
            }
        }

        var label: String {
            switch self {
            case .check(nil): "✓"
            case .check(let m?): String(localized: "✓ (\(m)분 허용)")
            case .cross: "✗"
            case .frozen: String(localized: "멈춤")
            case .timedOut: String(localized: "시간 초과")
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
    func submit(_ req: HookRequest, agent: String, agentPID: pid_t, matched: String, reply: @escaping (HookReply) -> Void) -> Admission {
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
                        reply: reply, shownAt: nil, deadline: now.addingTimeInterval(Self.timeout))
        queue.append(item)
        advance()
        ensureTimer()
        return .queued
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
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        let now = Date()
        if let cur = current, now >= cur.deadline {
            denyCooldownUntil = now.addingTimeInterval(2)
            finish(HookReply(decision: .deny, reason: String(localized: "Retouch: 60초 동안 응답이 없어 거부")), how: .timedOut)
        }
        // 줄에서 기다리다 기한이 지난 요청
        let expired = queue.filter { now >= $0.deadline }
        queue.removeAll { now >= $0.deadline }
        for i in expired {
            i.reply(HookReply(decision: .deny, reason: String(localized: "Retouch: 60초 동안 응답이 없어 거부")))
            onDecided?(i, HookReply(decision: .deny, reason: "시간 초과"), .timedOut)
        }
        if current == nil && queue.isEmpty { timer?.invalidate(); timer = nil }
    }
}
