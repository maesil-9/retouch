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

    private(set) var current: Item?
    private var queue: [Item] = []
    private var approvals: [Date] = []
    private var denyCooldownUntil = Date.distantPast
    private var perAgent: [pid_t: [Date]] = [:]
    private var timer: Timer?

    /// 패널을 띄우고 내린다 (메인 스레드)
    var onShow: ((Item) -> Void)?
    var onHide: (() -> Void)?
    var onDecided: ((Item, HookReply, String) -> Void)?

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
        if occluded { return "다른 창이 승인 패널을 가리고 있어 ✓를 받지 않음" }
        if strokeBegan - shown < Self.showBeforeStroke { return "패널이 뜬 지 1초가 안 되어 ✓를 받지 않음" }
        approvals.append(Date())
        finish(HookReply(decision: .allow, reason: "Retouch: 트랙패드 ✓로 승인"), how: "✓")
        return nil
    }

    func deny(reason: String = "Retouch: 사람이 거부", how: String = "✗") {
        guard current != nil else { return }
        denyCooldownUntil = Date().addingTimeInterval(5)
        finish(HookReply(decision: .deny, reason: reason), how: how)
    }

    func denyAll(reason: String) {
        let all = (current.map { [$0] } ?? []) + queue
        queue.removeAll()
        current = nil
        onHide?()
        for i in all {
            i.reply(HookReply(decision: .deny, reason: reason))
            onDecided?(i, HookReply(decision: .deny, reason: reason), "멈춤")
        }
    }

    var summary: ApprovalSummary? {
        guard let c = current else { return nil }
        return ApprovalSummary(id: c.id, tool: c.request.toolName, agent: c.agent, expires: c.deadline)
    }

    private func finish(_ reply: HookReply, how: String) {
        guard let cur = current else { return }
        current = nil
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
            finish(HookReply(decision: .deny, reason: "Retouch: 60초 동안 응답이 없어 거부"), how: "시간 초과")
        }
        // 줄에서 기다리다 기한이 지난 요청
        let expired = queue.filter { now >= $0.deadline }
        queue.removeAll { now >= $0.deadline }
        for i in expired {
            i.reply(HookReply(decision: .deny, reason: "Retouch: 60초 동안 응답이 없어 거부"))
            onDecided?(i, HookReply(decision: .deny, reason: "시간 초과"), "시간 초과")
        }
        if current == nil && queue.isEmpty { timer?.invalidate(); timer = nil }
    }
}
