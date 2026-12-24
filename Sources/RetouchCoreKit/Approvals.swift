import AgentBridge
import Foundation
import RetouchIPC
import TouchKit

/// 훅이 보낸 승인 요청. 화면 가운데 패널에 띄운다. 평소에는 한 번에 하나, '쌓인 요청 한꺼번에 승인'을 켜면 기다리는 요청을 모두 띄운다.
/// ✓는 그리기 시작 1초 전부터 보이던 요청에만 적용된다. 그 뒤에 들어온 요청은 패널에 남는다.
/// 60초가 지나면 허용 목록의 요청은 거부하고, 에이전트의 권한 요청은 패널만 내린다 (에이전트의 확인 창은 함께 떠 있다).
/// 사람이 패널에서 '자동 승인'을 고르고 ✓하면 정한 시간 동안 들어오는 요청을 ✓ 없이 허용한다. 멈추면 끝난다.
/// 기다리는 요청이 없을 때는 메뉴에서 시간을 고르면 확인 패널을 띄우고, 사람이 그 패널을 보고 ✓를 그려야 켠다.
final class ApprovalQueue {
    struct Item {
        let id: String
        let request: HookRequest
        let agent: String
        let agentPID: pid_t
        let matched: String
        let received: Date
        let reply: (HookReply) -> Void
        /// 패널에 보이기 시작한 때 (MonoClock)
        var shownAt: Double?
        var deadline: Date
        /// 결정을 기다리는 훅 프로세스. 사라지면(에이전트가 다른 곳에서 답을 받아 훅을 거둠) 요청을 내린다. 0이면 보지 않는다
        var requesterPID: pid_t = 0
        /// 항상 묻기 목록에서 맞은 패턴. 자동 승인 중에도 이 요청은 사람에게 묻는다
        var alwaysAsk: String?
        /// 자동 승인 중이라 항상 묻기 때문에 패널에 올라왔다
        var askedDuringAuto = false
    }

    static let timeout: TimeInterval = 60
    static let showBeforeStroke: Double = 1.0
    /// 이보다 오래 떠 있던 권한 요청만 '에이전트 창에서 답했다'고 본다. 나란히 도는 도구 호출의 훅은 거의 같은 때 온다
    static let answeredElsewhereAfter: TimeInterval = 1
    /// 받아 두는 요청 수 (보이는 것 포함). 한꺼번에 승인할 때는 더 받는다
    static let capacity = 5
    static let batchCapacity = 10
    /// 자동 승인의 최대 시간 (분)
    static let maxAutoMinutes = 7 * 24 * 60
    /// 메뉴에서 고른 자동 승인 켜기를 ✓로 확인할 수 있는 시간
    static let autoOfferTimeout: TimeInterval = 30

    /// 어떻게 정해졌는지. 감사 기록에는 audit을, 활동 목록에는 label을 쓴다
    enum How: Equatable {
        /// 사람이 ✓했다. together는 한꺼번에 허용한 수, autoUntil은 이 ✓로 시작한 자동 승인의 끝
        case check(grantMinutes: Int?, together: Int = 1, autoUntil: Date? = nil)
        /// 사람이 시작한 자동 승인 시간 안에 들어왔다
        case auto(until: Date)
        case cross
        case frozen
        case timedOut
        /// 사람이 패널에서 '에이전트 창에서 답하기'를 눌렀다
        case deferred
        /// 에이전트가 요청을 거뒀다 (훅이 끝났거나 할 일을 마쳤다)
        case withdrawn
        /// 사람이 에이전트 창의 확인에 답했다 (대화 기록에 결과가 적혔거나, 명령이 시작됐거나, 같은 흐름의 다음 호출이 왔다)
        case answeredElsewhere

        var audit: String {
            switch self {
            case .check(let m, let n, let auto):
                var parts: [String] = []
                if n > 1 { parts.append("\(n)개 한꺼번에") }
                if let m { parts.append("\(m)분 허용") }
                if let auto { parts.append("\(Overlays.untilText(auto))까지 자동 승인 시작") }
                return parts.isEmpty ? "✓" : "✓ (\(parts.joined(separator: ", ")))"
            case .auto(let until): return "자동 승인 (\(Overlays.untilText(until))까지)"
            case .cross: return "✗"
            case .frozen: return "멈춤"
            case .timedOut: return "시간 초과"
            case .deferred: return "에이전트 창으로 넘김"
            case .withdrawn: return "에이전트가 거둠"
            case .answeredElsewhere: return "에이전트 창에서 답함"
            }
        }

        var label: String {
            switch self {
            case .check(let m, let n, let auto):
                var parts: [String] = []
                if n > 1 { parts.append(String(localized: "\(n)개 한꺼번에")) }
                if let m { parts.append(String(localized: "\(m)분 허용")) }
                if let auto { parts.append(String(localized: "\(Overlays.untilText(auto))까지 자동 승인 시작")) }
                return parts.isEmpty ? "✓" : "✓ (\(parts.joined(separator: ", ")))"
            case .auto(let until): return String(localized: "자동 승인, \(Overlays.untilText(until))까지")
            case .cross: return "✗"
            case .frozen: return String(localized: "멈춤")
            case .timedOut: return String(localized: "시간 초과")
            case .deferred: return String(localized: "에이전트 창으로 넘김")
            case .withdrawn: return String(localized: "에이전트가 거둠")
            case .answeredElsewhere: return String(localized: "에이전트 창에서 답함")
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

    /// 패널에 보이는 요청 (평소에는 하나)
    private(set) var shown: [Item] = []
    var current: Item? { shown.first }
    private var queue: [Item] = []
    private(set) var grants: [Grant] = []
    /// 같은 요청 묶음 승인 기한(분). 0이면 묶음 승인을 받지 않는다
    var grantMinutes = 10
    /// 기다리는 요청을 모두 한 패널에 띄우고 ✓ 한 번으로 허용한다
    var batch = false
    /// 자동 승인 시간(분). 0이면 패널에 자동 승인 상자를 두지 않는다
    var autoMinutes = 0
    /// 지금 패널에서 사람이 '다시 묻지 않기'를 골랐는지
    private(set) var grantChosen = false
    /// 지금 패널에서 사람이 '자동 승인'을 골랐는지
    private(set) var autoChosen = false
    /// 자동 승인이 끝나는 때. nil이면 자동 승인 중이 아니다
    private(set) var autoUntil: Date?

    /// 메뉴에서 자동 승인 켜기를 골라 확인 패널에 띄운 것. 사람이 패널을 보고 ✓를 그려야 켠다
    struct AutoOffer: Equatable {
        /// 켤 시간 (분). 설정의 자동 승인 시간 안으로 줄여 둔다
        let minutes: Int
        /// 확인 패널이 뜬 때 (MonoClock)
        let shownAt: Double
        let deadline: Date
    }

    /// 확인 패널을 보고 그린 ✓의 결과
    enum AutoOfferResult: Equatable {
        case started(until: Date, minutes: Int)
        /// 받지 않았다. 확인 패널은 그대로 둔다
        case refused(String)
    }

    private(set) var autoOffer: AutoOffer?
    private var approvals: [Date] = []
    private var denyCooldownUntil = Date.distantPast
    private var perAgent: [pid_t: [Date]] = [:]
    private var timer: Timer?
    /// 권한 요청마다 에이전트 창에서 답했는지 살피는 것 (요청 id로)
    private var watches: [String: AnswerWatch] = [:]
    /// 최근 도구 실행 전 훅의 tool_use_id. 권한 확인 훅에는 이 id가 없어 같은 흐름의 같은 호출에서 찾는다
    private var recentCalls: [(at: Date, request: HookRequest)] = []

    /// 패널을 띄우고 내린다 (메인 스레드). onShow에는 첫 요청이 오고, 보이는 요청 전체는 shown에 있다
    var onShow: ((Item) -> Void)?
    var onHide: (() -> Void)?
    /// 패널이 떠 있는 채로 보이는 요청이 늘거나 줄었다
    var onChange: (() -> Void)?
    var onDecided: ((Item, HookReply, How) -> Void)?

    var visible: Bool { !shown.isEmpty }

    enum Admission { case queued, passthrough(Skip) }

    /// 패널을 띄우지 않고 에이전트의 원래 확인 창으로 넘기는 까닭
    enum Skip: Equatable {
        case cooldown, rubberStamp, perAgent, full

        var audit: String {
            switch self {
            case .cooldown: "거부 직후 잠시 쉼"
            case .rubberStamp: "1분에 ✓ 다섯 번 넘음"
            case .perAgent: "에이전트별 요청 수 제한"
            case .full: "대기 줄이 가득 참"
            }
        }

        var label: String {
            switch self {
            case .cooldown: String(localized: "거부한 직후 5초 동안은 패널을 띄우지 않습니다")
            case .rubberStamp: String(localized: "1분 안에 ✓를 다섯 번 넘게 했습니다")
            case .perAgent: String(localized: "이 에이전트가 1분에 요청을 너무 많이 보냈습니다")
            case .full: String(localized: "기다리는 승인 요청이 너무 많습니다")
            }
        }
    }

    /// 요청을 받을지 정한다. 받으면 결정이 날 때 reply가 불린다.
    func submit(_ req: HookRequest, agent: String, agentPID: pid_t, matched: String, requesterPID: pid_t = 0,
                alwaysAsk: String? = nil, reply: @escaping (HookReply) -> Void) -> Admission {
        let now = Date()
        if now < denyCooldownUntil { return .passthrough(.cooldown) }
        approvals.removeAll { now.timeIntervalSince($0) > 60 }
        // 도장 찍기 방지: 1분에 다섯 번 넘게 ✓하면 원래 확인 창으로
        if approvals.count >= 5 { return .passthrough(.rubberStamp) }
        var recent = (perAgent[agentPID] ?? []).filter { now.timeIntervalSince($0) < 60 }
        if recent.count >= 20 { return .passthrough(.perAgent) }
        if shown.count + queue.count >= (batch ? Self.batchCapacity : Self.capacity) { return .passthrough(.full) }
        recent.append(now)
        perAgent[agentPID] = recent
        let item = Item(id: UUID().uuidString, request: req, agent: agent, agentPID: agentPID, matched: matched, received: now,
                        reply: reply, shownAt: nil, deadline: now.addingTimeInterval(Self.timeout), requesterPID: requesterPID,
                        alwaysAsk: alwaysAsk, askedDuringAuto: alwaysAsk != nil && activeAuto(now: now) != nil)
        if req.isPermissionRequest, req.agentKind == nil,
           let w = AnswerWatch(request: req, toolUseID: req.toolUseID ?? toolUseID(for: req, now: now), agentPID: agentPID) {
            watches[item.id] = w
        }
        queue.append(item)
        advance()
        ensureTimer()
        return .queued
    }

    /// 도구 실행 전 훅이 왔다. 같은 흐름에서 권한을 묻던 호출은 그동안 막혀 있으므로, 다음 호출이 시작됐다면
    /// 사람이 에이전트 창에서 이미 답한 것이다 (Claude Code는 확인 창의 답을 받아도 훅을 끝내지 않는다)
    func toolCallStarted(_ req: HookRequest, now: Date = Date()) {
        guard !req.isPermissionRequest, req.sessionID != nil else { return }
        if req.toolUseID != nil {
            recentCalls.removeAll { now.timeIntervalSince($0.at) > 120 }
            recentCalls.append((now, req))
            if recentCalls.count > 64 { recentCalls.removeFirst(recentCalls.count - 64) }
        }
        withdraw(how: .answeredElsewhere) {
            $0.request.isPermissionRequest && $0.request.sameThread(as: req)
                && now.timeIntervalSince($0.received) >= Self.answeredElsewhereAfter
        }
    }

    /// 권한 확인 바로 앞에 온, 같은 흐름의 같은 호출의 tool_use_id
    func toolUseID(for req: HookRequest, now: Date = Date()) -> String? {
        recentCalls.last {
            now.timeIntervalSince($0.at) < 120 && $0.request.sameThread(as: req) && $0.request.toolName == req.toolName
                && Self.sameInput($0.request.toolInputJSON, req.toolInputJSON)
        }?.request.toolUseID
    }

    static func sameInput(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let da = a.data(using: .utf8), let db = b.data(using: .utf8),
              let oa = try? JSONSerialization.jsonObject(with: da), let ob = try? JSONSerialization.jsonObject(with: db) else { return false }
        return (oa as AnyObject).isEqual(ob)
    }

    /// ✓ 처리. 그리기를 시작한 시각(MonoClock)보다 1초 이상 먼저 보이던 요청만 허용한다.
    /// 자동 승인을 골랐으면 자동 승인을 시작하고, 아직 1초가 안 된 요청과 줄에서 기다리는 요청도 함께 허용한다
    func approve(strokeBegan: Double, occluded: Bool, now: Date = Date()) -> String? {
        guard !shown.isEmpty else { return nil }
        if occluded { return String(localized: "다른 창이 승인 패널을 가리고 있어 ✓를 받지 않음") }
        let ready = shown.filter { ($0.shownAt ?? .infinity) <= strokeBegan - Self.showBeforeStroke }
        if ready.isEmpty { return String(localized: "패널이 뜬 지 1초가 안 되어 ✓를 받지 않음") }
        approvals.append(now)
        var grantMade: Int?
        // 어느 에이전트인지 모르면(pid 0) 묶음 승인을 만들지 않는다
        if grantChosen && grantMinutes > 0 {
            for item in ready where item.agentPID > 0 {
                let g = Self.grantKey(item.request)
                grants.removeAll { $0.key == g.key && $0.agentPID == item.agentPID }
                grants.append(Grant(key: g.key, agentPID: item.agentPID, agent: item.agent, what: g.what,
                                    until: now.addingTimeInterval(Double(grantMinutes) * 60)))
                grantMade = grantMinutes
            }
        }
        var started: Date?
        if autoChosen && autoMinutes > 0 {
            let until = now.addingTimeInterval(Double(min(autoMinutes, Self.maxAutoMinutes)) * 60)
            autoUntil = until
            started = until
        }
        let reason = if let started {
            String(localized: "Retouch: 트랙패드 ✓로 승인 (\(Overlays.untilText(started))까지 자동 승인)")
        } else if let grantMade {
            String(localized: "Retouch: 트랙패드 ✓로 승인 (\(grantMade)분 동안 같은 요청 허용)")
        } else {
            String(localized: "Retouch: 트랙패드 ✓로 승인")
        }
        // 자동 승인을 시작하면 기다리던 요청도 허용한다. 항상 묻기 목록에 맞는 요청은 남겨 사람에게 묻는다
        let rest = started == nil ? [] : (shown.filter { r in !ready.contains { $0.id == r.id } } + queue).filter { $0.alwaysAsk == nil }
        decide(ready, HookReply(decision: .allow, reason: reason), how: .check(grantMinutes: grantMade, together: ready.count, autoUntil: started))
        if let started, !rest.isEmpty { decide(rest, Self.autoReply(until: started), how: .auto(until: started)) }
        if started != nil {
            for k in shown.indices where shown[k].alwaysAsk != nil { shown[k].askedDuringAuto = true }
            for k in queue.indices where queue[k].alwaysAsk != nil { queue[k].askedDuringAuto = true }
        }
        settle()
        return nil
    }

    /// 사람이 패널의 '다시 묻지 않기'를 바꿨다
    func setGrantChosen(_ on: Bool) {
        guard shown.contains(where: { $0.agentPID > 0 }), grantMinutes > 0 else { return }
        grantChosen = on
    }

    /// 사람이 패널의 '자동 승인'을 바꿨다
    func setAutoChosen(_ on: Bool) {
        guard !shown.isEmpty, autoMinutes > 0 else { return }
        autoChosen = on
    }

    /// 자동 승인 중이면 끝나는 때
    func activeAuto(now: Date = Date()) -> Date? {
        guard let u = autoUntil else { return nil }
        if u <= now { autoUntil = nil; return nil }
        return u
    }

    /// 자동 승인을 끝낸다. 끝낸 것이 있으면 true
    @discardableResult
    func stopAuto() -> Bool {
        defer { autoUntil = nil }
        return autoUntil != nil
    }

    /// 설정에서 자동 승인 시간을 줄이면 이미 시작한 자동 승인도 그 안으로 줄인다
    func limitAuto(minutes: Int, now: Date = Date()) {
        autoMinutes = max(0, min(minutes, Self.maxAutoMinutes))
        guard let u = autoUntil else { return }
        if autoMinutes == 0 { autoUntil = nil; return }
        autoUntil = min(u, now.addingTimeInterval(Double(autoMinutes) * 60))
    }

    /// 메뉴에서 자동 승인 켜기를 골랐다. 확인 패널을 띄울 수 있으면 nil, 아니면 까닭을 돌려준다.
    /// 승인 패널이 떠 있으면 그 패널의 '자동 승인' 상자로 켜게 한다 (두 패널이 화면 가운데에 겹치지 않게)
    func offerAuto(minutes: Int, now: Date = Date(), mono: Double = MonoClock.now()) -> String? {
        guard autoMinutes > 0 else { return String(localized: "설정 > 에이전트에서 자동 승인 시간을 먼저 정하세요") }
        guard minutes > 0 else { return String(localized: "자동 승인 시간을 고르세요") }
        guard activeAuto(now: now) == nil else { return String(localized: "이미 자동 승인 중입니다") }
        guard shown.isEmpty else { return String(localized: "승인 패널의 '자동 승인' 상자를 누르고 ✓를 그리세요") }
        autoOffer = AutoOffer(minutes: min(minutes, autoMinutes, Self.maxAutoMinutes), shownAt: mono,
                              deadline: now.addingTimeInterval(Self.autoOfferTimeout))
        return nil
    }

    /// 확인 패널이 떠 있는지 (기한이 지났으면 아니다)
    func autoOfferPending(now: Date = Date()) -> Bool {
        guard let o = autoOffer else { return false }
        return o.deadline > now
    }

    /// 확인 패널을 보고 ✓를 그렸다. 그리기 시작 1초 전부터 패널이 보였어야 받는다. 확인 패널이 없으면 nil
    func acceptAutoOffer(strokeBegan: Double, occluded: Bool, now: Date = Date()) -> AutoOfferResult? {
        guard let o = autoOffer, o.deadline > now else { return nil }
        if occluded { return .refused(String(localized: "다른 창이 확인 패널을 가리고 있어 ✓를 받지 않음")) }
        if o.shownAt > strokeBegan - Self.showBeforeStroke { return .refused(String(localized: "패널이 뜬 지 1초가 안 되어 ✓를 받지 않음")) }
        autoOffer = nil
        // 패널이 떠 있는 동안 설정에서 시간을 줄였거나 껐을 수 있다
        let minutes = min(o.minutes, autoMinutes, Self.maxAutoMinutes)
        guard minutes > 0 else { return .refused(String(localized: "자동 승인이 설정에서 꺼져 있습니다")) }
        let until = now.addingTimeInterval(Double(minutes) * 60)
        autoUntil = until
        return .started(until: until, minutes: minutes)
    }

    /// 확인 패널을 거둔다 (X, 멈춤, 승인 요청이 옴). 거둔 것이 있으면 true
    @discardableResult
    func cancelAutoOffer() -> Bool {
        defer { autoOffer = nil }
        return autoOffer != nil
    }

    /// 기한이 지난 확인 패널을 거둔다. 거둔 것이 있으면 true
    func expireAutoOffer(now: Date = Date()) -> Bool {
        guard let o = autoOffer, o.deadline <= now else { return false }
        autoOffer = nil
        return true
    }

    static func autoReply(until: Date) -> HookReply {
        HookReply(decision: .allow, reason: String(localized: "Retouch: 사람이 \(Overlays.untilText(until))까지 자동 승인을 켬"))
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

    /// X 처리. 패널에 보이는 요청을 모두 거부한다
    func deny(reason: String = String(localized: "Retouch: 사람이 거부"), how: How = .cross) {
        guard !shown.isEmpty else { return }
        denyCooldownUntil = Date().addingTimeInterval(5)
        decide(shown, HookReply(decision: .deny, reason: reason), how: how)
        settle()
    }

    /// 사람이 패널에서 '에이전트 창에서 답하기'를 눌렀다. 에이전트의 권한 요청만 넘길 수 있다
    /// 보이는 권한 확인을 에이전트 창으로 넘긴다. 넘긴 요청의 에이전트를 보인 차례대로 돌려준다
    @discardableResult
    func deferToAgent() -> [(pid: pid_t, agent: String)] {
        let permissions = shown.filter(\.request.isPermissionRequest)
        guard !permissions.isEmpty else { return [] }
        decide(permissions, HookReply(decision: .passthrough), how: .deferred)
        settle()
        return permissions.map { ($0.agentPID, $0.agent) }
    }

    /// 보이는 것이든 줄에서 기다리는 것이든 조건에 맞는 요청이 있는지
    func has(where match: (Item) -> Bool) -> Bool {
        shown.contains(where: match) || queue.contains(where: match)
    }

    /// 조건에 맞는 요청을 결정 없이 내린다. 훅에는 원래 흐름으로 답한다
    func withdraw(how: How = .withdrawn, where match: (Item) -> Bool) {
        let gone = shown.filter(match) + queue.filter(match)
        guard !gone.isEmpty else { return }
        let before = shown.count
        decide(gone, HookReply(decision: .passthrough), how: how)
        afterRemoval(shownBefore: before)
    }

    func denyAll(reason: String) {
        let all = shown + queue
        let wasVisible = visible
        queue.removeAll()
        shown.removeAll()
        grantChosen = false
        autoChosen = false
        autoOffer = nil
        if wasVisible { onHide?() }
        for i in all {
            i.reply(HookReply(decision: .deny, reason: reason))
            onDecided?(i, HookReply(decision: .deny, reason: reason), .frozen)
        }
    }

    var summary: ApprovalSummary? {
        guard let c = current else { return nil }
        return ApprovalSummary(id: c.id, tool: c.request.toolName, agent: c.agent, expires: c.deadline, count: shown.count + queue.count)
    }

    /// 요청들을 줄과 패널에서 빼고 답한다. 패널은 settle이나 afterRemoval이 맞춘다
    private func decide(_ items: [Item], _ reply: HookReply, how: How) {
        let ids = Set(items.map(\.id))
        shown.removeAll { ids.contains($0.id) }
        queue.removeAll { ids.contains($0.id) }
        for id in ids { watches[id] = nil }
        for i in items {
            i.reply(reply)
            onDecided?(i, reply, how)
        }
    }

    /// 사람이 정한 뒤: 패널을 내리고, 남은 요청이 있으면 새로 띄운다 (상자의 선택은 다음 결정에 이어지지 않는다)
    private func settle() {
        grantChosen = false
        autoChosen = false
        onHide?()
        queue.insert(contentsOf: shown.map { var i = $0; i.shownAt = nil; return i }, at: 0)
        shown.removeAll()
        advance()
    }

    /// 사람의 결정 없이 요청이 빠진 뒤 (거둠, 시간 초과)
    private func afterRemoval(shownBefore: Int) {
        if shown.count == shownBefore { return }
        if shown.isEmpty {
            grantChosen = false
            autoChosen = false
            onHide?()
            advance()
        } else {
            onChange?()
        }
    }

    private func advance() {
        guard !queue.isEmpty else { return }
        let now = MonoClock.now()
        if batch {
            let fresh = shown.isEmpty
            for var i in queue {
                i.shownAt = now
                shown.append(i)
            }
            queue.removeAll()
            if fresh { onShow?(shown[0]) } else { onChange?() }
        } else {
            guard shown.isEmpty else { return }
            var next = queue.removeFirst()
            next.shownAt = now
            shown = [next]
            onShow?(next)
        }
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
        // 사람이 에이전트 창의 확인에 답했으면 패널을 내린다
        if !watches.isEmpty {
            var answered = Set<String>()
            for id in Array(watches.keys) where watches[id]?.answered() == true { answered.insert(id) }
            if !answered.isEmpty { withdraw(how: .answeredElsewhere) { answered.contains($0.id) } }
        }
        // 기한이 지난 요청이 줄에서 올라와도 같은 번에 처리한다
        while true {
            let expired = (shown + queue).filter { now >= $0.deadline }
            if expired.isEmpty { break }
            let before = shown.count
            if expired.contains(where: { !$0.request.isPermissionRequest }) { denyCooldownUntil = now.addingTimeInterval(2) }
            for i in expired { decide([i], Self.timeoutReply(i), how: .timedOut) }
            afterRemoval(shownBefore: before)
        }
        if shown.isEmpty && queue.isEmpty { timer?.invalidate(); timer = nil }
    }
}
