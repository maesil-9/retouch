import ActionKit
import AgentBridge
import AppKit
import Carbon
import CharacterRecognizer
import EventGate
import Foundation
import GestureEngine
import LocalAuthentication
import os
import RetouchConfig
import RetouchIPC
import TouchKit

public struct CoreOptions: Sendable {
    /// 관찰만 한다: 이벤트를 막지 않고, 동작을 보내지 않고, 프로세스를 세우지 않는다
    public var dryRun = false
    /// 이벤트 탭을 쓰지 않는다
    public var noGate = false
    /// XPC 서비스를 열지 않는다 (launchd 밖에서 시험할 때)
    public var noXPC = false
    /// 시험용: 이 시간(초)이 지나면 스스로 끝낸다. 이벤트 탭이 잘못 동작해도 저절로 풀린다
    public var exitAfter: Double?
    /// 시험용: 설정과 상태를 이 폴더 아래에 둔다 (실제 설정을 건드리지 않게)
    public var home: String?
    public init() {}

    public static func parse(_ args: [String]) -> CoreOptions {
        var o = CoreOptions()
        o.dryRun = args.contains("--dry-run")
        o.noGate = args.contains("--no-gate")
        o.noXPC = args.contains("--no-xpc")
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        o.exitAfter = value("--exit-after").flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil }
        o.home = value("--home")
        return o
    }
}

/// 코어 본체. 메인 스레드에서 쓴다.
public final class Core: NSObject {
    public let options: CoreOptions
    let log = Logger(subsystem: "local.retouch", category: "core")
    let store = ConfigStore()
    let hub = TouchHub.shared
    let gate = EventGate.shared
    let host = EngineHost()
    let runner = ActionRunner()
    /// 기본 템플릿과 저장한 내 글씨. 내 글씨를 바꾸면 새로 만든다
    var recognizer = CharacterRecognizer()
    var handwriting = HandwritingBook()
    let trainer = HandwritingTrainer()
    let overlays = Overlays()
    let approvals = ApprovalQueue()
    let processes = AgentProcesses()
    let audit = AuditLog()
    var xpc: XPCServer?

    /// 실제로 쓰는 설정 (확인 안 된 안전 변경은 빠져 있다)
    private(set) var config = RetouchConfiguration()
    private var confirmed: RetouchConfiguration.SafetySnapshot
    private var pendingSafety: [String] = []
    private var freezeState = FreezeState()
    private var pausedUntil: Date?
    private var recent: RecentGesture?
    private var hookSeen: Date?
    private var mcpClients: [pid_t: String] = [:]
    private var steps: [pid_t: (String, Double?)] = [:]
    private var pointed: (ctx: PointedContext, pid: pid_t, expires: Date)?
    private var strokeBegan: Double = 0
    private var strokeCursor = CGPoint.zero
    private var mover: WindowMover?
    private var moverTimer: Timer?
    private var secureInput = false
    private var axTrusted = false
    private var timers: [Timer] = []
    private var lastLog: [String] = []
    private var tick = 0
    /// 메뉴에서 끄기를 눌러 ✓를 기다리는 중
    private var pendingQuitUntil: Date?
    var quitConfirmPending: Bool { (pendingQuitUntil ?? .distantPast) > Date() }
    var isFrozen: Bool { freezeState.frozen }
    private var quitting = false
    private var sessionEnding = false
    private var menuLaunches: [Date] = []
    private var runningAppsObservation: NSKeyValueObservation?
    /// 에이전트가 한 일 (도구 호출, 합성 클릭과 키 입력). 멈춤 화면에 보인다
    private var activity: [ActivityItem] = []
    private var inputRun: (agent: String, label: String, count: Int, at: Date)?
    private var lastResume: Date?
    /// 마지막 재개와 멈춤 시각, 에이전트의 마지막 클릭 (MonoClock 초). 멈춘 화면의 포인터 표시에 쓴다
    private var lastResumeClock: Double?
    private var freezeClock: Double?
    private var lastAgentClick: (CGPoint, Double)?
    private var freezeMove: (CGPoint, Double)?
    /// 사람을 기다리는 에이전트 (훅을 부른 부모 PID)
    private var waitingAgents: [pid_t: WaitingAgent] = [:]
    /// 다시 알린 기다림: 에이전트 → 그 기다림의 시작 시각
    private var reminded: [pid_t: Date] = [:]
    private var tour = AgentTour()
    /// 에이전트마다 마지막 도구 호출 시각
    private var agentLastHook: [pid_t: Date] = [:]
    /// 채널 알림을 기다리는 MCP 서버 (에이전트 PID → MCP 서버 PID와 답할 곳)
    private var channelWaiters: [pid_t: [(peer: pid_t, respond: (IPCResponse) -> Void, work: DispatchWorkItem)]] = [:]
    private var channelQueue: [pid_t: [(event: ChannelEvent, at: Date)]] = [:]
    private var channelSeen: [pid_t: Date] = [:]

    public init(options: CoreOptions) {
        if let h = options.home { RetouchPaths.overrideHome = URL(fileURLWithPath: h, isDirectory: true) }
        self.options = options
        confirmed = JSONFile.read(RetouchConfiguration.SafetySnapshot.self, from: RetouchPaths.confirmedSafety)
            ?? RetouchConfiguration().safetySnapshot
        super.init()
    }

    // MARK: 시작

    public func start() {
        RetouchPaths.ensure()
        if let t = options.exitAfter {
            // 메인 스레드가 막혀도 끝나도록 따로 센다
            DispatchQueue.global().asyncAfter(deadline: .now() + t) { [weak self] in
                self?.gate.stop()
                FileHandle.standardError.write("Retouch 코어: 시험 시간이 끝나 종료\n".data(using: .utf8)!)
                exit(0)
            }
        }
        overlays.muted = options.dryRun
        note("Retouch 코어 시작 \(RetouchVersion.current) pid \(getpid())\(options.dryRun ? " (관찰만)" : "")")
        if !FileManager.default.fileExists(atPath: RetouchPaths.confirmedSafety.path) {
            try? JSONFile.write(confirmed, to: RetouchPaths.confirmedSafety)
        }
        loadHandwriting()
        applyConfig(store.config, error: store.lastError)
        store.onChange = { [weak self] c, err in DispatchQueue.main.async { self?.applyConfig(c, error: err) } }
        store.watch()

        // 멈춤 복원: 코어가 죽었다 다시 떠도 멈춤은 유지된다
        if let s = JSONFile.read(FreezeState.self, from: RetouchPaths.freezeState), s.frozen {
            freezeState = s
            restoreFreeze()
        } else if FreezeFile.frozenFlag(at: RetouchPaths.freezeState) == true {
            freezeState = FreezeState(frozen: true, since: Date(), reason: "멈춤 상태 파일", stoppedPIDs: [])
            restoreFreeze()
        }

        // 터치
        hub.onLog = { [weak self] s in DispatchQueue.main.async { self?.note(s) } }
        hub.onFrame = { [weak self] f in self?.host.process(f) }
        hub.onDevicesChanged = { [weak self] ds in self?.devicesChanged(ds) }
        host.onHints = { [weak self] h in self?.gate.update(hints: h) }
        host.onEvents = { [weak self] es in self?.handle(es) }
        if !hub.start() { note("터치 장치를 열지 못함: \(hub.loadError ?? "")") }

        // 입력 경로
        gate.dryRun = options.dryRun
        gate.onLog = { [weak self] s in self?.note(s) }
        gate.onHumanTookOver = { [weak self] in self?.humanTookOver() }
        gate.onUnknownSource = { [weak self] pid in
            guard let self else { return }
            self.gate.setClass(self.processes.classify(pid), for: pid)
        }
        gate.onAgentInput = { [weak self] input in self?.agentInput(input) }
        gate.onFenceLost = { [weak self] in self?.freeze(reason: "울타리 창이 닫힘") }
        gate.onFreezeHotkey = { [weak self] in self?.freeze(reason: "멈춤 단축키") }
        gate.onPermissionLost = { [weak self] in
            guard let self else { return }
            self.note("손쉬운 사용 권한이 회수됨")
            self.startGateIfTrusted()
        }
        startGateIfTrusted()

        approvals.onShow = { [weak self] _ in
            guard let self else { return }
            // 메뉴에서 고른 자동 승인 켜기는 거둔다. 승인 패널의 '자동 승인' 상자로 켤 수 있다
            if self.approvals.cancelAutoOffer() {
                self.overlays.hideAutoOffer()
                self.note("자동 승인 켜기 확인을 거둠: 승인 요청이 옴")
            }
            let items = self.approvals.shown
            // 상자는 합성 클릭을 버리는 이벤트 탭이 돌 때만 둔다
            let clickable = self.gate.isRunning && !self.options.dryRun
            // 어느 에이전트인지 모르면 같은 요청 묶음 승인 상자를 두지 않는다
            let grantable = clickable && self.approvals.grantMinutes > 0 && items.contains { $0.agentPID > 0 }
            // 이미 자동 승인 중이면 (멈춤 직후 등) 다시 묻지 않는다
            let autoable = clickable && self.approvals.autoMinutes > 0 && self.approvals.activeAuto() == nil
            let deferrable = items.contains { $0.request.isPermissionRequest }
            self.overlays.showApproval(items, grantMinutes: grantable ? self.approvals.grantMinutes : 0,
                                       autoMinutes: autoable ? self.approvals.autoMinutes : 0,
                                       autoExcept: self.config.agent.alwaysAskEnabled && !self.config.agent.alwaysAsk.isEmpty,
                                       onGrantToggle: grantable ? { [weak self] on in self?.approvals.setGrantChosen(on) } : nil,
                                       onAutoToggle: autoable ? { [weak self] on in self?.approvals.setAutoChosen(on) } : nil,
                                       onDefer: deferrable ? { [weak self] in self?.deferToAgentWindow() } : nil)
            self.host.setContext { $0.approvalVisible = true }
            self.haptic()
        }
        approvals.onChange = { [weak self] in
            guard let self else { return }
            self.overlays.updateApproval(self.approvals.shown)
            self.haptic()
        }
        approvals.onHide = { [weak self] in
            self?.overlays.hideApproval()
            self?.host.setContext { $0.approvalVisible = false }
        }
        approvals.onDecided = { [weak self] item, reply, how in
            self?.audit("approval", ["decision": reply.decision.rawValue, "how": how.audit, "tool": item.request.toolName,
                                     "agent": item.agent, "matched": item.matched, "cwd": item.request.cwd ?? "",
                                     "input": String(item.request.toolInputJSON.prefix(2000))])
            let summary = ToolSummary.summarize(toolName: item.request.toolName, inputJSON: item.request.toolInputJSON)
            let text = switch reply.decision {
            case .allow: String(localized: "\(summary) · 허용 (\(how.label))")
            case .deny: String(localized: "\(summary) · 거부 (\(how.label))")
            case .passthrough: String(localized: "\(summary) · 에이전트 창에 맡김 (\(how.label))")
            }
            self?.record((item.request.agentKind ?? .claude).displayName, text)
        }

        if !options.noXPC {
            xpc = XPCServer(core: self)
            xpc?.start()
        }
        startMenuAppKeeper()

        timers.append(Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.everySecond() })
        timers.append(Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.heartbeat() })
        timers.append(Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.pruneAudit() })
        heartbeat()
        pruneAudit()
    }

    // MARK: 권한

    /// 손쉬운 사용 권한이 없으면 기다렸다가, 허용되면 launchd 아래에서는 스스로 다시 뜬다.
    /// (M0: 허용 순간 이미 떠 있던 프로세스의 CGPreflightPostEventAccess는 다시 뜰 때까지 false였다)
    private func startGateIfTrusted() {
        axTrusted = AXIsProcessTrusted()
        guard !options.noGate else { return }
        if axTrusted {
            if !gate.start() { note("이벤트 탭을 켜지 못함") }
            return
        }
        note("손쉬운 사용 권한을 기다림")
        let underLaunchd = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == RetouchIPC.coreLabel
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            guard let self, AXIsProcessTrusted() else { return }
            t.invalidate()
            self.axTrusted = true
            if underLaunchd {
                self.note("손쉬운 사용 권한이 허용됨. 다시 시작함")
                self.heartbeat()
                // 0이 아닌 값으로 끝내야 launchd가 다시 띄운다 (KeepAlive는 실패로 끝날 때만)
                exit(EX_TEMPFAIL)
            }
            self.gate.start()
        }
    }

    // MARK: 설정

    func applyConfig(_ c: RetouchConfiguration, error: String?) {
        pendingSafety = c.safetyChanges(from: confirmed)
        config = c.applyingConfirmed(confirmed)
        if !pendingSafety.isEmpty { note("확인을 기다리는 안전 설정 변경 \(pendingSafety.count)개") }
        let cfg = config
        refreshEngineContext()
        let p = cfg.effectiveParams
        gate.holdWindow = p.gateHold
        gate.pressWindow = p.pressHold
        approvals.grantMinutes = max(0, min(cfg.agent.approvalGrantMinutes, 120))
        approvals.batch = cfg.agent.approveAllPending
        let wasAuto = approvals.activeAuto()
        approvals.limitAuto(minutes: cfg.agent.autoApproveMinutes)
        if let was = wasAuto, approvals.activeAuto() != was {
            autoApproveEnded(why: approvals.activeAuto() == nil ? "설정에서 끔" : "설정에서 시간을 줄임")
        }
        gate.setHumanFirst(cfg.agent.safetyEnabled && cfg.agent.humanFirst == .freeze)
        if let k = KeyCombo(cfg.agent.freezeShortcut), cfg.agent.safetyEnabled {
            gate.setFreezeHotkey(keyCode: k.keyCode, flags: KeySender.flags(k.modifiers))
        } else {
            gate.setFreezeHotkey(keyCode: nil, flags: [])
        }
        processes.settings = cfg.agent
        gate.forgetClasses()
        if error != nil { note(error!) }
    }

    /// 엔진 설정. 멈춤 중에는 설정과 상관없이 ✓를 그릴 수 있어야 한다 (안전 기능이나 그리기를 꺼 둔 채
    /// 메뉴나 명령줄로 멈췄을 때 풀 방법이 없어지지 않게)
    private func refreshEngineContext() {
        let cfg = config
        let frozen = freezeState.frozen
        let tap = SystemPrefs.tapToClick
        host.setContext { ctx in
            ctx.params = cfg.effectiveParams
            var enabled = cfg.enabledGestures()
            if frozen { enabled.insert(GestureIDs.check) }
            ctx.enabled = enabled
            ctx.drawingEnabled = cfg.drawing.enabled || cfg.agent.safetyEnabled || frozen
            ctx.palmFreezeEnabled = cfg.agent.safetyEnabled && cfg.agent.freezeOnPalm
            ctx.tapToClick = tap
        }
    }

    private var knownDevices = Set<DeviceID>()

    private func devicesChanged(_ ds: [TouchDevice]) {
        let now = Set(ds.map(\.id))
        for gone in knownDevices.subtracting(now) {
            host.removed(device: gone)
            note("장치 빠짐: \(gone.raw)")
        }
        knownDevices = now
        note("장치 목록 바뀜 (\(ds.count)개)")
    }

    /// 사람이 ✓로 확인한 안전 설정을 적용한다
    private func confirmSafety() {
        if options.dryRun { note("(관찰만) 안전 설정 확인"); return }
        let latest = store.config
        confirmed = latest.safetySnapshot
        try? JSONFile.write(confirmed, to: RetouchPaths.confirmedSafety)
        audit("safety_confirmed", ["changes": pendingSafety.joined(separator: "; ")])
        applyConfig(latest, error: store.lastError)
        overlays.showHUD(String(localized: "안전 설정 변경을 적용했습니다"))
    }

    // MARK: 제스처 처리

    private var classicActive: Bool {
        config.enabled && (pausedUntil.map { $0 < Date() } ?? true)
    }

    func handle(_ events: [GestureEvent]) {
        for e in events {
            switch e.gesture {
            case GestureIDs.drawStroke: stroke(e)
            case GestureIDs.palm: palm(e)
            default:
                guard e.phase == .fired || e.gesture == GestureIDs.mouseTwoFingerMove else { continue }
                gesture(e.gesture, event: e)
            }
        }
    }

    private func gesture(_ g: GestureID, event: GestureEvent) {
        let front = NSWorkspace.shared.frontmostApplication
        let bundle = front?.bundleIdentifier
        // 에이전트 제스처는 일시 정지와 마스터 스위치의 영향을 받지 않는다
        if g.raw.hasPrefix("agent.") {
            guard config.agent.safetyEnabled, config.isEnabled(g, app: nil) else { return }
            let s = config.action(for: g, app: nil)?.semantic ?? GestureCatalog.info(g)?.defaultSemantic.flatMap { Semantic(rawValue: $0) }
            if let s { agentAction(s, event: event) }
            return
        }
        // 창 이동 모드 중에는 제스처가 모드를 바꾸거나 끝낸다
        if mover != nil {
            if g == GestureIDs.mouseTwoFingerMove {
                if event.phase == .changed { mover?.toggle(cursor: cursor()) } else if event.phase == .ended { endMover() }
                return
            }
            if g == GestureIDs.indexFixMiddleSlideDown { endMover(); return }
            if g == GestureIDs.oneFixTapRight || g == GestureIDs.oneFixTapLeft { mover?.toggle(cursor: cursor()); showRecent(String(localized: "창 크기 조절 ↔ 이동"), app: nil); return }
        }
        guard classicActive, config.isEnabled(g, app: bundle) else { return }
        if g == GestureIDs.mouseTwoFingerMove {
            if event.phase == .began { startMover(mode: .move) }
            return
        }
        guard let spec = config.action(for: g, app: bundle), !spec.isNone else { return }
        perform(spec, gesture: g, app: front?.localizedName, info: event.info)
    }

    private func perform(_ spec: ActionSpec, gesture g: GestureID, app: String?, info: String?) {
        let name = GestureCatalog.info(g)?.name ?? g.raw
        if options.dryRun {
            showRecent(name, app: app)
            note("(관찰만) \(name) → \(spec.summary)")
            return
        }
        switch runner.perform(spec, .current(info: info)) {
        case .done(let what):
            showRecent(name, app: app)
            if config.hud { overlays.showHUD(what == name ? name : "\(name) · \(what)") }
        case .agent(let s):
            agentAction(s, event: nil)
        case .startMoveResize:
            showRecent(name, app: app)
            startMover(mode: .move)
        case .nothing:
            break
        case .failed(let why):
            note("\(name): \(why)")
            if config.hud { overlays.showHUD("\(name): \(why)") }
        }
    }

    private func showRecent(_ name: String, app: String?) {
        recent = RecentGesture(name: name, app: app, at: Date())
    }

    // MARK: 그리기

    private func stroke(_ e: GestureEvent) {
        switch e.phase {
        case .began:
            strokeBegan = e.time
            strokeCursor = cursor()
            if config.drawing.showTrail, let first = e.stroke.first {
                overlays.beginTrail(at: strokeCursor, first: first)
                overlays.extendTrail(Array(e.stroke.dropFirst()))
            }
        case .changed:
            overlays.extendTrail(e.stroke)
        case .cancelled:
            overlays.endTrail(accepted: false)
        case .ended:
            recognizeStroke(e)
        case .fired:
            break
        }
    }

    private func recognizeStroke(_ e: GestureEvent) {
        // 학습 창이 열려 있으면 사람이 그린 획을 실행하지 않고 내 글씨 후보로 모은다 (멈춤, 승인, 끄기 확인 중에는 평소대로)
        if e.fromRawTouch, trainer.active(), trainingPausedReason == nil {
            let ok = trainer.capture(e.stroke, recognizer: recognizer, drawing: config.drawing)
            overlays.endTrail(accepted: ok)
            return
        }
        // 승인 패널이나 자동 승인 켜기 확인 패널이 떠 있으면 ✓와 비슷한 획의 원래 동작을 꺼 둔다
        let excluded: Set<String> = approvals.visible || approvals.autoOfferPending() ? ["char.V", "stroke.slashUp", "char.L"] : []
        let r = recognizer.recognize(e.stroke, drawing: config.drawing, excluded: excluded)
        if config.advanced.debugLogging { saveStroke(e, r) }
        guard let r, r.accepted else {
            overlays.endTrail(accepted: false)
            if let r { note(String(format: "그리기 인식 안 됨: %@ %.2f (2위 %@ %.2f)", r.id, r.score, r.runnerUpID ?? "-", r.runnerUpScore)) }
            return
        }
        overlays.endTrail(accepted: true)
        let g = GestureID(r.id)
        if r.id.hasPrefix("agent.") {
            // 원시 접촉으로 그린 획만 여기 온다 (마우스 버튼으로 그린 획은 엔진에 들어오지 않는다)
            guard e.fromRawTouch else { return }
            agentStroke(g)
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        guard classicActive, config.drawing.enabled, config.isEnabled(g, app: front?.bundleIdentifier),
              let spec = config.action(for: g, app: front?.bundleIdentifier), !spec.isNone else { return }
        perform(spec, gesture: g, app: front?.localizedName, info: nil)
    }

    /// 디버그 기록을 켜면 그린 획과 인식 결과를 남긴다 (템플릿을 맞출 때 쓴다)
    private func saveStroke(_ e: GestureEvent, _ r: RecognitionResult?) {
        var line: [String: Any] = ["time": ISO8601DateFormatter().string(from: Date()), "device": e.device.raw,
                                   "points": e.stroke.map { [Double(($0.x * 10).rounded() / 10), Double(($0.y * 10).rounded() / 10)] }]
        if let r {
            line["result"] = ["id": r.id, "score": r.score, "runnerUp": r.runnerUpID ?? "", "runnerUpScore": r.runnerUpScore,
                              "accepted": r.accepted] as [String: Any]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: line), var text = String(data: data, encoding: .utf8) else { return }
        text += "\n"
        let url = RetouchPaths.logs.appendingPathComponent("strokes.jsonl")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); try? h.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func agentStroke(_ g: GestureID) {
        switch g {
        case GestureIDs.check:
            if approvals.visible {
                let pending = approvals.summary?.count ?? 1
                let autoBefore = approvals.activeAuto()
                if let why = approvals.approve(strokeBegan: strokeBegan, occluded: overlays.approvalOccluded()) {
                    overlays.showHUD(why)
                } else if let until = approvals.activeAuto(), until != autoBefore {
                    audit("auto_approve_start", ["until": ISO8601DateFormatter().string(from: until),
                                                 "minutes": "\(approvals.autoMinutes)", "how": "트랙패드 ✓"])
                    note("자동 승인 시작: \(Overlays.untilText(until))까지")
                    overlays.showHUD(String(localized: "승인. \(Overlays.untilText(until))까지 자동 승인"))
                } else {
                    let n = pending - (approvals.summary?.count ?? 0)
                    overlays.showHUD(n > 1 ? String(localized: "\(n)개 승인") : String(localized: "승인"))
                }
            } else if freezeState.frozen {
                resume(how: "트랙패드 ✓", shown: String(localized: "트랙패드 ✓"))
            } else if let r = approvals.acceptAutoOffer(strokeBegan: strokeBegan, occluded: overlays.autoOfferOccluded()) {
                switch r {
                case .refused(let why):
                    overlays.showHUD(why)
                case .started(let until, let minutes):
                    overlays.hideAutoOffer()
                    audit("auto_approve_start", ["until": ISO8601DateFormatter().string(from: until),
                                                 "minutes": "\(minutes)", "how": "메뉴에서 고르고 트랙패드 ✓"])
                    note("자동 승인 시작 (메뉴): \(Overlays.untilText(until))까지")
                    overlays.showHUD(String(localized: "\(Overlays.untilText(until))까지 자동 승인"), symbol: "checkmark.shield.fill", tone: .alert,
                                     duration: 2)
                }
            } else if let until = pendingQuitUntil, until > Date() {
                quitNow(how: "트랙패드 ✓")
            } else if !pendingSafety.isEmpty {
                confirmSafety()
            } else {
                overlays.showHUD(String(localized: "✓: 확인할 것이 없음"))
            }
        case GestureIDs.cross:
            if approvals.visible {
                approvals.deny(); overlays.showHUD(String(localized: "거부"))
            } else if approvals.autoOfferPending() {
                approvals.cancelAutoOffer()
                overlays.hideAutoOffer()
                note("자동 승인 켜기를 X로 거둠")
                overlays.showHUD(String(localized: "자동 승인을 켜지 않았습니다"))
            }
        case GestureIDs.question:
            guard config.agent.safetyEnabled, config.isEnabled(g) else { return }
            ask()
        case GestureIDs.rect:
            guard config.agent.safetyEnabled, config.isEnabled(g) else { return }
            fence()
        default:
            break
        }
    }

    // MARK: 에이전트 동작

    private func agentAction(_ s: Semantic, event: GestureEvent?) {
        switch s {
        case .agentFreeze: freeze(reason: "제스처")
        case .agentResume:
            // 원시 접촉으로만 재개한다
            if event?.fromRawTouch == true && freezeState.frozen { resume(how: "트랙패드", shown: String(localized: "트랙패드")) }
        case .agentDeny: approvals.deny()
        case .agentPoint: point()
        case .agentWatch: toggleWatch()
        case .agentAsk: ask()
        case .agentFence: fence()
        case .focusWaitingAgent: goToAgent(pid: nil)
        default: break
        }
    }

    private func palm(_ e: GestureEvent) {
        guard config.agent.safetyEnabled, config.agent.freezeOnPalm else { return }
        if e.phase == .fired { freeze(reason: "손바닥") }
    }

    func freeze(reason: String) {
        guard config.agent.safetyEnabled || reason.hasPrefix("메뉴") || reason.hasPrefix("명령줄") else { return }
        guard !freezeState.frozen else { return }
        if options.dryRun { note("(관찰만) 멈춤: \(reason)"); return }
        gate.setFrozen(true)
        // 승인 요청과 함께 메뉴에서 고른 자동 승인 켜기 확인도 거둔다
        approvals.denyAll(reason: String(localized: "Retouch: 사람이 멈춤"))
        overlays.hideAutoOffer()
        approvals.clearGrants()
        if approvals.activeAuto() != nil {
            approvals.stopAuto()
            autoApproveEnded(why: "멈춤")
        }
        let targets = config.agent.stopProcesses ? processes.stopTargets(extra: []) : []
        // 세우기 전에 먼저 적어 둔다. 세운 직후 코어가 죽어도 깨울 목록이 남게
        freezeState = FreezeState(frozen: true, since: Date(), reason: reason, stoppedPIDs: targets)
        saveFreeze()
        let stopped = AgentProcesses.signal(targets, SIGSTOP)
        if stopped.count != targets.count {
            freezeState.stoppedPIDs = stopped
            saveFreeze()
        }
        refreshEngineContext()
        let since = lastResume ?? Date().addingTimeInterval(-30 * 60)
        let title = lastResume.map { String(localized: "마지막 재개(\(Overlays.clock.string(from: $0))) 뒤 에이전트가 한 일") }
            ?? String(localized: "최근 30분 동안 에이전트가 한 일")
        overlays.showFreeze(reason: FreezeState.displayReason(reason), touchID: config.agent.touchIDResume,
                            activity: activity.filter { $0.at >= since }, activityTitle: title)
        // 이미 눌렀는지, 누르기 전에 멈췄는지 보여 준다
        freezeClock = MonoClock.now()
        freezeMove = gate.agentLastMove.map { ($0.location, $0.time) }
        showFreezeMarks()
        haptic()
        note("멈춤: \(reason), 세운 프로세스 \(stopped.count)개")
        audit("freeze", ["reason": reason, "stopped": stopped.map(String.init).joined(separator: ","),
                         "signers": stopped.map { self.processes.signer($0).display }.joined(separator: "; ")])
    }

    /// 코어가 다시 떴을 때 멈춤을 되살린다
    private func restoreFreeze() {
        gate.setFrozen(true)
        refreshEngineContext()
        overlays.showFreeze(reason: freezeState.reason.map(FreezeState.displayReason) ?? String(localized: "복원"),
                            touchID: config.agent.touchIDResume)
        note("멈춤 복원 (\(freezeState.reason ?? ""))")
        audit("freeze_restored", ["reason": freezeState.reason ?? ""])
    }

    /// 재개는 원시 접촉 ✓나 Touch ID로만 부른다. how는 기록에, shown은 화면에 쓴다
    private func resume(how: String, shown: String) {
        guard freezeState.frozen else { return }
        let stopped = freezeState.stoppedPIDs
        // 세울 때는 부모부터, 깨울 때는 자식부터 (부모가 먼저 깨어나 멈춘 자식을 보지 않게)
        if !stopped.isEmpty { AgentProcesses.signal(stopped.reversed(), SIGCONT) }
        freezeState = FreezeState()
        saveFreeze()
        lastResume = Date()
        lastResumeClock = MonoClock.now()
        freezeClock = nil
        freezeMove = nil
        gate.setFrozen(false)
        refreshEngineContext()
        overlays.hideFreeze()
        overlays.showHUD(String(localized: "계속 (\(shown))"))
        haptic()
        note("재개: \(how)")
        audit("resume", ["how": how, "continued": stopped.map(String.init).joined(separator: ",")])
    }

    private func saveFreeze() {
        do { try JSONFile.write(freezeState, to: RetouchPaths.freezeState) } catch { note("멈춤 상태를 저장하지 못함: \(error)") }
    }

    func resumeWithTouchID(_ done: @escaping (IPCResponse) -> Void) {
        guard freezeState.frozen else { done(.ok); return }
        guard config.agent.touchIDResume else { done(.error(String(localized: "Touch ID 재개가 꺼져 있습니다"))); return }
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        var err: NSError?
        var policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
        if !ctx.canEvaluatePolicy(policy, error: &err) {
            // 생체 인증도 트랙패드도 없으면 ✓를 그릴 수 없어 풀 방법이 없다. 이때만 암호를 받는다.
            // 멈춤 중에는 EventGate가 합성 키 입력을 막는다 (탭이 돌고 있을 때만 허용)
            let hasTrackpad = hub.devices.contains { $0.kind.isTrackpad }
            guard !hasTrackpad, gate.isRunning else {
                done(.error(String(localized: "Touch ID를 쓸 수 없습니다. 트랙패드에 ✓를 그려 주세요")))
                return
            }
            policy = .deviceOwnerAuthentication
        }
        ctx.evaluatePolicy(policy, localizedReason: String(localized: "에이전트 멈춤을 풉니다")) { ok, _ in
            DispatchQueue.main.async {
                if ok {
                    if policy == .deviceOwnerAuthentication {
                        self.resume(how: "암호", shown: String(localized: "암호"))
                    } else {
                        self.resume(how: "Touch ID", shown: "Touch ID")
                    }
                    done(.ok)
                } else {
                    done(.error(String(localized: "Touch ID 인증이 취소되었거나 실패했습니다")))
                }
            }
        }
    }

    private func humanTookOver() {
        guard config.agent.safetyEnabled, config.agent.humanFirst == .freeze, !freezeState.frozen else { return }
        freeze(reason: "사람 우선")
    }

    private func agentInput(_ input: AgentInput) {
        if input.kind == .click, overlays.watching { overlays.watchClick(input.location, blocked: input.blocked) }
        if input.kind == .click { notePointerClick(input) }
        if processes.known[input.pid] == nil, processes.classify(input.pid) == .agent {
            _ = processes.register(pid: input.pid, via: "합성 입력")
        }
        guard input.kind == .click || input.kind == .key else { return }
        guard input.blocked || processes.classify(input.pid) == .agent else { return }
        let name = NSRunningApplication(processIdentifier: input.pid)?.localizedName
            ?? AgentProcesses.path(of: input.pid).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "pid \(input.pid)"
        let label = input.kind == .click
            ? (input.blocked ? String(localized: "클릭 (막음)") : String(localized: "클릭"))
            : (input.blocked ? String(localized: "키 입력 (막음)") : String(localized: "키 입력"))
        let front = NSWorkspace.shared.frontmostApplication?.localizedName.map { " · \($0)" } ?? ""
        let now = Date()
        // 잇달아 온 같은 종류의 입력은 한 줄로 센다
        if let run = inputRun, run.agent == name, run.label == label, now.timeIntervalSince(run.at) < 3,
           let last = activity.last, last.agent == name {
            inputRun = (name, label, run.count + 1, now)
            let count = run.count + 1
            activity[activity.count - 1] = ActivityItem(at: last.at, agent: name, text: String(localized: "\(label) \(count)번") + front)
            return
        }
        inputRun = (name, label, 1, now)
        record(name, label + front)
    }

    /// 에이전트의 클릭을 포인터 표시에 반영한다
    private func notePointerClick(_ input: AgentInput) {
        if input.blocked {
            // 멈춘 뒤에도 누르려 했지만 막은 곳
            if freezeState.frozen { overlays.addPointerMark(PointerMark(kind: .blocked, location: input.location, age: 0)) }
            return
        }
        guard processes.classify(input.pid) == .agent else { return }
        lastAgentClick = (input.location, input.time)
        // 멈추기 직전에 통과한 클릭이 멈춘 뒤에야 여기 닿으면 표시를 다시 셈한다
        if freezeState.frozen, let f = freezeClock, input.time <= f { showFreezeMarks() }
    }

    private func showFreezeMarks() {
        guard let f = freezeClock else { return }
        overlays.showPointerMarks(PointerMarks.atFreeze(now: f, since: lastResumeClock, lastClick: lastAgentClick, lastMove: freezeMove))
    }

    private func record(_ agent: String, _ text: String) {
        activity.append(ActivityItem(at: Date(), agent: agent, text: text))
        if activity.count > 120 { activity.removeFirst(activity.count - 120) }
    }

    // MARK: 기다림 알리기

    func agentNotice(_ n: AgentNotice, peerPID: pid_t) {
        let parent = agentParent(peerPID: peerPID, claimed: n.parentPID)
        guard parent > 0 else { return }
        _ = processes.register(pid: parent, via: "훅")
        // 할 일을 마쳤으면 그 에이전트의 권한 요청은 이미 다른 곳에서 답을 받은 것이다
        if n.kind == .done { approvals.withdraw(how: .answeredElsewhere) { $0.agentPID == parent && $0.request.isPermissionRequest } }
        let name = n.agent.displayName
        let text = n.kind == .waiting
            ? (n.message.map { String(localized: "사람을 기다림: \($0)") } ?? String(localized: "사람을 기다림"))
            : String(localized: "할 일을 마침")
        record(name, text)
        switch n.kind {
        case .waiting: guard config.agentAssist.notifyWaiting else { return }
        case .done: guard config.agentAssist.notifyDone else { return }
        }
        // 사람이 그 에이전트가 도는 앱을 보고 있으면 알리지 않는다
        if hostIsFront(parent) { return }
        waitingAgents[parent] = WaitingAgent(id: parent, name: name, kind: n.kind, message: n.message, since: Date(),
                                             folder: AgentProcesses.workingDirectory(parent).map(ApprovalContent.abbreviate))
        guard !options.dryRun else { return }
        // 그 에이전트의 권한 요청을 이미 승인 패널에 띄웠으면 따로 알리지 않는다
        if n.kind == .waiting, approvals.has(where: { $0.agentPID == parent && $0.request.isPermissionRequest }) { return }
        haptic()
        overlays.showHUD(n.kind == .waiting ? String(localized: "\(name) · 사람을 기다립니다") : String(localized: "\(name) · 할 일을 마쳤습니다"),
                         symbol: n.kind == .waiting ? "ellipsis.bubble.fill" : "checkmark.circle.fill",
                         tone: n.kind == .waiting ? .permission : .done, duration: 2.5)
    }

    /// 맨 앞 앱이 이 에이전트의 조상(터미널, Claude 앱 등)인지
    private func hostIsFront(_ pid: pid_t) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        return AgentProcesses.ancestry(pid, depth: 16).contains(front)
    }

    /// 사람이 그 에이전트의 앱으로 가거나, 에이전트가 끝나거나, 30분이 지나면 기다림 표시를 지운다
    private func pruneWaiting() {
        guard !waitingAgents.isEmpty else { return }
        let now = Date()
        for (pid, w) in waitingAgents where !AgentProcesses.alive(pid) || now.timeIntervalSince(w.since) > 1800 || hostIsFront(pid) {
            waitingAgents[pid] = nil
        }
    }

    // MARK: 채널 (실행 중인 Claude Code 세션에 바로 보내기)

    func mcpWaitEvent(peerPID: pid_t, respond: @escaping (IPCResponse) -> Void) {
        let parent = agentParent(peerPID: peerPID, claimed: 0)
        guard parent > 0 else { respond(.channelEvent(nil)); return }
        channelSeen[parent] = Date()
        if var q = channelQueue[parent] {
            q.removeAll { Date().timeIntervalSince($0.at) > 60 }
            if !q.isEmpty {
                let e = q.removeFirst()
                channelQueue[parent] = q.isEmpty ? nil : q
                respond(.channelEvent(e.event))
                return
            }
            channelQueue[parent] = nil
        }
        // 같은 MCP 서버가 다시 기다리면 앞의 기다림은 빈 답으로 끝낸다
        if var list = channelWaiters[parent], let i = list.firstIndex(where: { $0.peer == peerPID }) {
            let old = list.remove(at: i)
            channelWaiters[parent] = list.isEmpty ? nil : list
            old.work.cancel()
            old.respond(.channelEvent(nil))
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, var list = self.channelWaiters[parent], let i = list.firstIndex(where: { $0.peer == peerPID }) else { return }
            let w = list.remove(at: i)
            self.channelWaiters[parent] = list.isEmpty ? nil : list
            w.respond(.channelEvent(nil))
        }
        channelWaiters[parent, default: []].append((peerPID, respond, work))
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: work)
    }

    /// 그 에이전트의 MCP 서버가 채널 알림을 기다리고 있는지
    private func channelListening(_ pid: pid_t) -> Bool {
        guard AgentProcesses.alive(pid) else { return false }
        if channelWaiters[pid]?.isEmpty == false { return true }
        return channelSeen[pid].map { Date().timeIntervalSince($0) < 40 } ?? false
    }

    /// 보냈으면(기다리는 서버가 있었거나 곧 가져갈 것이면) true
    @discardableResult
    private func pushChannel(_ e: ChannelEvent, to pid: pid_t) -> Bool {
        if var list = channelWaiters[pid], !list.isEmpty {
            let w = list.removeFirst()
            channelWaiters[pid] = list.isEmpty ? nil : list
            w.work.cancel()
            w.respond(.channelEvent(e))
            return true
        }
        guard channelListening(pid) else { return false }
        var q = channelQueue[pid] ?? []
        q.append((e, Date()))
        channelQueue[pid] = Array(q.suffix(3))
        return true
    }

    /// 물어보기를 받을 세션: 채널을 기다리는 에이전트 가운데 가장 최근에 도구를 쓴 것
    private func channelTarget() -> pid_t? {
        let candidates = Set(channelWaiters.keys).union(channelSeen.keys).filter(channelListening)
        return candidates.max { a, b in
            (agentLastHook[a] ?? channelSeen[a] ?? .distantPast) < (agentLastHook[b] ?? channelSeen[b] ?? .distantPast)
        }
    }

    /// 에이전트가 도는 앱(터미널, Claude 앱 등)을 앞으로 가져온다. 그 앱의 창 가운데 제목에 작업 폴더 이름이 든 창이 하나뿐이면
    /// 그 창을 맨 앞에 둔다. 사람이 제스처, 메뉴, 패널 단추로 부른 때만
    @discardableResult
    private func activateHost(of pid: pid_t) -> Bool {
        guard !options.dryRun else { return false }
        for p in AgentProcesses.ancestry(pid, depth: 16) {
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular {
                if let dir = AgentProcesses.workingDirectory(pid) { HostWindow.raise(app: p, folder: dir) }
                app.activate()
                return true
            }
        }
        return false
    }

    /// 알림에 쓰는 에이전트 이름: 이름과 작업 폴더
    private func agentLabel(_ pid: pid_t, name: String? = nil) -> String {
        let n = name ?? waitingAgents[pid]?.name ?? mcpClients[pid] ?? String(localized: "에이전트")
        let folder = waitingAgents[pid]?.folder ?? AgentProcesses.workingDirectory(pid).map(ApprovalContent.abbreviate)
        return folder.map { "\(n) · \($0)" } ?? n
    }

    /// 승인 패널의 '에이전트 창에서 답하기': 패널을 내리고 그 에이전트의 창으로 간다
    private func deferToAgentWindow() {
        guard let first = approvals.deferToAgent().first else { return }
        let label = agentLabel(first.pid, name: first.agent)
        guard activateHost(of: first.pid) else {
            overlays.showHUD(String(localized: "\(label)이(가) 도는 앱을 찾지 못했습니다"), symbol: "questionmark.app", tone: .info, duration: 2)
            return
        }
        overlays.showHUD(String(localized: "에이전트 창에서 답하세요 · \(label)"), symbol: "arrow.up.forward.app.fill", tone: .permission, duration: 2)
    }

    /// 기다리는 에이전트의 앱으로 간다. pid가 없으면 가장 오래 사람을 기다린 에이전트, 없으면 가장 최근에 할 일을 마친 에이전트,
    /// 그것도 없으면 가장 최근에 움직인 에이전트로. 잇달아 부르면 다음 에이전트로 간다 (AgentTour).
    /// pid가 있으면(메뉴) 기다리는 목록에 있는 것만 받는다
    func goToAgent(pid: pid_t?) {
        pruneWaiting()
        var position = 1, count = 1
        let target: pid_t?
        if let pid {
            target = waitingAgents[pid] == nil ? nil : pid
        } else {
            let recent = agentLastHook.filter { AgentProcesses.alive($0.key) }.max { $0.value < $1.value }?.key
            let stop = tour.next(waiting: Array(waitingAgents.values), fallback: recent, now: Date(), alive: AgentProcesses.alive)
            target = stop?.pid
            position = stop?.position ?? 1
            count = stop?.count ?? 1
        }
        guard let target, AgentProcesses.alive(target) else {
            overlays.showHUD(String(localized: "기다리는 에이전트가 없습니다"), symbol: "checkmark.circle", tone: .info)
            return
        }
        let label = agentLabel(target)
        guard activateHost(of: target) else {
            overlays.showHUD(String(localized: "\(label)이(가) 도는 앱을 찾지 못했습니다"), symbol: "questionmark.app", tone: .info, duration: 2)
            return
        }
        waitingAgents[target] = nil
        if count > 1 {
            overlays.showHUD(String(localized: "에이전트로 가기 · \(label) (\(position)/\(count))") + "\n" + String(localized: "다시 하면 다음 에이전트로 갑니다"),
                             symbol: "arrow.up.forward.app.fill", tone: .send, duration: 2.5)
        } else {
            overlays.showHUD(String(localized: "에이전트로 가기 · \(label)"), symbol: "arrow.up.forward.app.fill", tone: .send, duration: 1.8)
        }
    }

    /// 사람을 오래 기다린 에이전트를 한 번 더 알린다. 멈춘 동안에는 미루고, 승인 패널에 그 에이전트의 요청이 떠 있으면 알리지 않는다
    private func remindWaiting() {
        reminded = reminded.filter { waitingAgents[$0.key]?.since == $0.value }
        guard !options.dryRun, !freezeState.frozen,
              let w = AgentTour.dueReminder(Array(waitingAgents.values), reminded: reminded,
                                            minutes: config.agentAssist.remindWaitingMinutes, now: Date()) else { return }
        let pid = pid_t(w.id)
        reminded[pid] = w.since
        if approvals.has(where: { $0.agentPID == pid && $0.request.isPermissionRequest }) { return }
        haptic()
        let minutes = Int(Date().timeIntervalSince(w.since) / 60)
        overlays.showHUD(String(localized: "\(agentLabel(pid)) · \(minutes)분째 사람을 기다립니다"), symbol: "ellipsis.bubble.fill",
                         tone: .permission, duration: 3)
    }

    private func toggleWatch() {
        guard config.agent.watchOverlay else { return }
        if overlays.watching {
            overlays.hideWatch()
            overlays.showHUD(String(localized: "지켜보기 끔"))
        } else {
            overlays.showWatch()
            if let last = steps.values.first { overlays.watchStep(last.0, progress: last.1) }
            overlays.showHUD(String(localized: "지켜보기"))
        }
    }

    private func point() {
        let at = cursor()
        var ctx = PointCapture.context(at: at)
        PointCapture.screenshot(around: at) { [weak self] png in
            DispatchQueue.main.async {
                guard let self else { return }
                ctx.screenshotPNG = png?.base64EncodedString()
                self.processes.prune()
                let targets = self.mcpClients.filter { AgentProcesses.alive($0.key) }.map { pid, name in
                    Overlays.PointTarget(name: name, folder: AgentProcesses.workingDirectory(pid).map(ApprovalContent.abbreviate),
                                         lastActive: [self.agentLastHook[pid], self.channelSeen[pid]].compactMap { $0 }.max(), send: { [weak self] in
                        guard let self else { return }
                        self.pointed = (ctx, pid, Date().addingTimeInterval(30))
                        // 채널을 켠 Claude Code 세션이면 바로 받는다. 아니면 30초 안에 get_pointed_context로 가져간다
                        let live = self.pushChannel(ChannelMessages.point(ctx), to: pid)
                        self.overlays.showHUD(live ? String(localized: "\(name)에게 보냄") : String(localized: "\(name)이(가) 30초 안에 가져갈 수 있습니다"))
                        self.audit("point_shared", ["to": name, "app": ctx.bundleID ?? "", "url": ctx.url ?? "",
                                                    "channel": live ? "yes" : "no"])
                    })
                }.sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
                self.overlays.showPoint(ctx, imageData: png, targets: targets, cancel: {})
            }
        }
    }

    /// 물어보기: 에이전트 앱을 앞으로 가져오고 '이거' 묶음을 그 에이전트가 가져갈 수 있게 한다.
    /// 입력창에 글을 대신 타이핑하지 않는다.
    private func ask() {
        let ctx = PointCapture.context(at: cursor())
        if config.agentAssist.askViaChannel, let target = channelTarget() {
            let name = mcpClients[target] ?? String(localized: "에이전트")
            pointed = (ctx, target, Date().addingTimeInterval(30))
            pushChannel(ChannelMessages.ask(ctx), to: target)
            activateHost(of: target)
            overlays.showHUD(String(localized: "물어보기: \(name) 세션으로 보냄"))
            audit("ask", ["via": "channel", "to": name, "context_app": ctx.bundleID ?? ""])
            return
        }
        let askBundle = config.agent.askApp
        if let pid = mcpClients.keys.first(where: { AgentProcesses.alive($0) }) {
            pointed = (ctx, pid, Date().addingTimeInterval(30))
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: askBundle), !options.dryRun {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in }
            let app = url.deletingPathExtension().lastPathComponent
            overlays.showHUD(String(localized: "물어보기: \(app)"))
        } else {
            overlays.showHUD(String(localized: "물어보기: 에이전트 앱을 찾지 못함 (\(askBundle))"))
        }
        audit("ask", ["app": askBundle, "context_app": ctx.bundleID ?? ""])
    }

    private func fence() {
        if gate.fence != nil {
            gate.setFence(nil)
            overlays.showHUD(String(localized: "울타리 걷음"))
            audit("fence_off", [:])
            return
        }
        let at = strokeCursor == .zero ? cursor() : strokeCursor
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
        for w in list {
            guard let n = w[kCGWindowNumber as String] as? Int, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard r.contains(at), pid != getpid() else { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            gate.setFence(Fence(pid: pid, windowNumber: n, title: owner))
            overlays.showHUD(String(localized: "울타리: \(owner) 창 안에서만"))
            audit("fence_on", ["app": owner, "window": String(n)])
            return
        }
        overlays.showHUD(String(localized: "울타리: 커서 아래에 창이 없음"))
    }

    // MARK: 창 이동 모드

    private func startMover(mode: WindowMover.Mode) {
        guard !options.dryRun, let m = WindowMover(at: cursor(), ops: runner.windows, mode: mode) else { return }
        mover = m
        overlays.showHUD(String(localized: "창 이동: \(m.title)"))
        moverTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self, let m = self.mover else { return }
            m.update(cursor: self.cursor())
            // 클릭하면 끝낸다
            if CGEventSource.buttonState(.combinedSessionState, button: .left) { self.endMover() }
        }
        // 오래 잊고 있지 않게 30초 뒤 끝낸다
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in if self?.mover === m { self?.endMover() } }
    }

    private func endMover() {
        moverTimer?.invalidate(); moverTimer = nil
        if mover != nil { overlays.showHUD(String(localized: "창 이동 끝")) }
        mover = nil
    }

    // MARK: 자동 승인

    /// 메뉴에서 자동 승인 켜기를 골랐다. 화면 가운데에 확인 패널을 띄우고 ✓를 기다린다.
    /// 에이전트가 메뉴를 눌러 자동 승인을 켜지 못하게, 켜는 것은 사람이 그 패널을 보고 그린 트랙패드 ✓로만 한다
    func offerAutoApprove(minutes: Int) -> IPCResponse {
        if freezeState.frozen { return .error(String(localized: "에이전트가 멈춰 있습니다. ✓로 재개한 뒤 켜세요")) }
        guard config.agent.safetyEnabled else { return .error(String(localized: "에이전트 안전 기능이 꺼져 있어 자동 승인을 켤 수 없습니다")) }
        guard !knownDevices.isEmpty else { return .error(String(localized: "트랙패드가 없어 ✓로 확인할 수 없습니다")) }
        if options.dryRun { note("(관찰만) 자동 승인 켜기 \(minutes)분"); return .ok }
        if let why = approvals.offerAuto(minutes: minutes) { return .error(why) }
        guard let offer = approvals.autoOffer else { return .ok }
        // 끄기 확인을 기다리던 중이면 거둔다. ✓ 하나가 무엇을 확인하는지 하나로 정해 둔다
        pendingQuitUntil = nil
        overlays.showAutoOffer(minutes: offer.minutes, deadline: offer.deadline,
                               autoExcept: config.agent.alwaysAskEnabled && !config.agent.alwaysAsk.isEmpty)
        audit("auto_approve_offer", ["minutes": "\(offer.minutes)", "how": "메뉴"])
        note("자동 승인 켜기: ✓를 기다림 (\(offer.minutes)분)")
        haptic()
        return .ok
    }

    /// 사람이 메뉴나 설정에서 자동 승인을 끝냈다 (누구나 끝낼 수 있다)
    func stopAutoApprove(by who: String) {
        guard approvals.stopAuto() else { return }
        autoApproveEnded(why: who)
    }

    private func autoApproveEnded(why: String) {
        audit("auto_approve_end", ["why": why])
        note("자동 승인 끝: \(why)")
        overlays.showHUD(String(localized: "자동 승인을 끝냈습니다"))
    }

    // MARK: 훅과 MCP (XPCServer가 부른다)

    func hook(_ req: HookRequest, peerPID: pid_t, reply: @escaping (HookReply) -> Void) {
        hookSeen = Date()
        // 훅 명령을 띄운 진짜 부모 (요청에 적힌 값보다 커널이 아는 값을 쓴다)
        let parent = agentParent(peerPID: peerPID, claimed: req.parentPID)
        let known = processes.register(pid: parent, via: "훅")
        let agent = known?.signer.display ?? "pid \(parent)"
        let who = (req.agentKind ?? .claude).displayName
        let summary = ToolSummary.summarize(toolName: req.toolName, inputJSON: req.toolInputJSON)
        if parent > 0 {
            agentLastHook[parent] = Date()
            // 에이전트가 다시 움직이면 기다림 표시를 지운다. 권한 요청은 사람을 기다리는 중이므로 두고
            if !req.isPermissionRequest { waitingAgents[parent] = nil }
        }
        approvals.toolCallStarted(req)
        if freezeState.frozen {
            audit("hook_denied_frozen", ["tool": req.toolName, "agent": agent])
            record(who, String(localized: "\(summary) · 거부 (멈춤 중)"))
            reply(HookReply(decision: .deny, reason: String(localized: "Retouch: 사람이 멈춤")))
            return
        }
        let matched: String
        if req.isPermissionRequest {
            // 같은 호출을 도구 실행 전 훅이 이미 활동 목록에 적었다
            guard config.agent.safetyEnabled, config.agent.approvePermissionRequests else { reply(HookReply(decision: .passthrough)); return }
            matched = ""
        } else {
            guard config.agent.safetyEnabled else { record(who, summary); reply(HookReply(decision: .passthrough)); return }
            guard let m = AllowList(patterns: config.agent.gestureApproval).match(toolName: req.toolName,
                                                                                  toolInputJSON: req.toolInputJSON, cwd: req.cwd) else {
                record(who, summary)
                reply(HookReply(decision: .passthrough))
                return
            }
            matched = m
        }
        // 자동 승인 중에도 사람에게 묻는 요청 (항상 묻기 목록). 자동 승인을 시작할 때 기다리던 요청에도 쓰므로 늘 따져 둔다
        let alwaysAsk = config.agent.alwaysAskEnabled
            ? AskList(patterns: config.agent.alwaysAsk).match(toolName: req.toolName, toolInputJSON: req.toolInputJSON, cwd: req.cwd)
            : nil
        if let until = approvals.activeAuto() {
            if let alwaysAsk {
                note("자동 승인 중이지만 항상 묻기 목록에 맞아 패널에 띄움: \(alwaysAsk)")
            } else {
                audit("approval", ["decision": "allow", "how": ApprovalQueue.How.auto(until: until).audit, "tool": req.toolName, "agent": agent,
                                   "matched": matched, "cwd": req.cwd ?? "", "input": String(req.toolInputJSON.prefix(2000))])
                record(who, String(localized: "\(summary) · 허용 (\(ApprovalQueue.How.auto(until: until).label))"))
                reply(ApprovalQueue.autoReply(until: until))
                return
            }
        }
        if let g = approvals.activeGrant(for: req, agentPID: parent) {
            audit("approval", ["decision": "allow", "how": "묶음 승인", "tool": req.toolName, "agent": agent, "matched": matched,
                               "cwd": req.cwd ?? "", "until": ISO8601DateFormatter().string(from: g.until)])
            let until = Overlays.clock.string(from: g.until)
            record(who, String(localized: "\(summary) · 허용 (\(until)까지 묶음 승인)"))
            reply(HookReply(decision: .allow, reason: String(localized: "Retouch: 사람이 \(until)까지 허용한 같은 요청")))
            return
        }
        switch approvals.submit(req, agent: agent, agentPID: parent, matched: matched, requesterPID: peerPID, alwaysAsk: alwaysAsk, reply: reply) {
        case .queued:
            var fields = ["tool": req.toolName, "agent": agent,
                          req.isPermissionRequest ? "source" : "matched": req.isPermissionRequest ? "권한 확인" : matched]
            if let alwaysAsk, approvals.activeAuto() != nil { fields["always_ask"] = alwaysAsk }
            audit("approval_requested", fields)
        case .passthrough(let why):
            // 패널이 뜨지 않은 까닭을 알린다. 사람은 에이전트 창의 확인에 답하면 된다
            note("승인 요청을 원래 확인 창으로 넘김: \(why.audit)")
            audit("approval_skipped", ["why": why.audit, "tool": req.toolName, "agent": agent])
            overlays.showHUD(String(localized: "승인 패널 대신 에이전트 창에서 답하세요. \(why.label)"), duration: 4)
            record(who, String(localized: "\(summary) · 에이전트 창에 맡김 (\(why.label))"))
            reply(HookReply(decision: .passthrough))
        }
    }

    func mcpHello(name: String, parentPID: pid_t, peerPID: pid_t) {
        let parent = agentParent(peerPID: peerPID, claimed: parentPID)
        let k = processes.register(pid: parent, via: "MCP")
        mcpClients[parent] = name.isEmpty ? (k?.signer.display ?? String(localized: "에이전트")) : String(name.prefix(40))
        audit("mcp_hello", ["client": name, "agent": k?.signer.display ?? ""])
    }

    /// 명령줄 도구를 띄운 에이전트. 커널이 아는 조상 사슬로 정하고, 요청에 적힌 값은 기록에만 쓴다.
    /// 훅은 `sh -c`를 거쳐 뜨므로 셸은 건너뛴다. 대화형 셸에 닿으면 사람이 터미널에서 직접 부른 것이므로
    /// 아무것도 에이전트로 등록하지 않는다 (터미널 앱 전체를 세우지 않게).
    func agentParent(peerPID: pid_t, claimed: pid_t) -> pid_t {
        let chain = AgentProcesses.ancestry(peerPID, depth: 8)
        var i = 1
        while i < chain.count {
            let p = chain[i]
            if AgentProcesses.isInteractiveShell(p) { return 0 }
            let name = AgentProcesses.path(of: p).map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
            guard AgentProcesses.shells.contains(name) || name == "env" else { break }
            i += 1
        }
        let found = i < chain.count ? chain[i] : 0
        if claimed > 1 && claimed != found { note("명령줄 도구가 밝힌 부모(\(claimed))와 커널의 답(\(found))이 다름") }
        return found
    }

    func mcpPointed(peerPID: pid_t) -> PointedContext? {
        let parent = agentParent(peerPID: peerPID, claimed: 0)
        guard let p = pointed, p.expires > Date(), p.pid == parent else { return nil }
        pointed = nil
        audit("point_taken", ["by": mcpClients[parent] ?? String(parent)])
        return p.ctx
    }

    func mcpStep(peerPID: pid_t, text: String, progress: Double?) {
        let parent = agentParent(peerPID: peerPID, claimed: 0)
        let clean = String(text.prefix(200))
        steps[parent] = (clean, progress)
        if overlays.watching { overlays.watchStep(clean, progress: progress) }
    }

    var controlState: ControlState {
        if freezeState.frozen { return freezeState.reason == "사람 우선" ? .human : .frozen }
        return .agent
    }

    // MARK: 상태

    func status() -> CoreStatus {
        let now = MonoClock.now()
        let frames = hub.lastFrames
        let devices = hub.devices.map { d -> DeviceStatus in
            let ago = frames[d.id].map { now - $0 }
            return DeviceStatus(id: d.id.raw, kind: d.kind.rawValue, name: d.name, transport: d.transport, familyID: d.familyID,
                                surfaceMM: [d.surfaceMM.x, d.surfaceMM.y], alive: true, lastFrameAgo: ago)
        }
        let grants = approvals.grants.filter { $0.until > Date() }.map { GrantSummary(agent: $0.agent, what: $0.what, until: $0.until) }
        let listeners = Set(channelWaiters.keys).union(channelSeen.keys).filter(channelListening)
            .map { mcpClients[$0] ?? "pid \($0)" }.sorted()
        return CoreStatus(version: RetouchVersion.current, pid: getpid(), axTrusted: AXIsProcessTrusted(), eventTapActive: gate.isRunning,
                          enabled: config.enabled, pausedUntil: pausedUntil.flatMap { $0 > Date() ? $0 : nil }, control: controlState,
                          freeze: freezeState, devices: devices, recent: recent, hookSeen: hookSeen,
                          mcpClients: mcpClients.filter { AgentProcesses.alive($0.key) }.map(\.value).sorted(),
                          pendingApproval: approvals.summary, pendingSafetyChanges: pendingSafety, configError: store.lastError,
                          secureInput: secureInput, recording: host.isRecording ? String(localized: "녹화 중") : nil,
                          waiting: waitingAgents.values.sorted { $0.since < $1.since }, activity: Array(activity.suffix(20)),
                          grants: grants, channelListeners: listeners, autoApproveUntil: approvals.activeAuto())
    }

    func visualizer() -> VisualizerSnapshot { host.visualizer(devices: hub.devices) }

    func pause(seconds: Double?) {
        // 하루를 넘지 않게 자른다 (터무니없는 값으로 코어가 죽지 않게)
        let secs = seconds.flatMap { $0.isFinite && $0 > 0 ? min($0, 86_400) : nil }
        pausedUntil = secs.map { Date().addingTimeInterval($0) }
        note(secs == nil ? "일시 정지 해제" : "고전 제스처 일시 정지 \(Int(secs!))초")
    }

    // MARK: 끄기

    /// 메뉴에서 Retouch 끄기. 에이전트가 메뉴를 눌러 안전 기능을 끄지 못하게, 안전 기능이 켜져 있으면 사람이 ✓로 확인한다
    func requestQuit(_ respond: (IPCResponse) -> Void) {
        if freezeState.frozen {
            respond(.error(String(localized: "에이전트가 멈춰 있습니다. ✓로 재개한 뒤 끄세요")))
            return
        }
        // 그릴 장치가 없으면 확인할 길이 없으니 바로 끈다
        if config.agent.safetyEnabled && !options.dryRun && !knownDevices.isEmpty {
            if approvals.cancelAutoOffer() { overlays.hideAutoOffer() }
            pendingQuitUntil = Date().addingTimeInterval(30)
            overlays.showHUD(String(localized: "Retouch를 끄려면 30초 안에 트랙패드에 ✓를 그리세요"))
            note("끄기: ✓를 기다림")
            respond(.quit(confirmNeeded: true))
            return
        }
        respond(.quit(confirmNeeded: false))
        quitNow(how: "메뉴")
    }

    private func quitNow(how: String) {
        guard !quitting else { return }
        quitting = true
        pendingQuitUntil = nil
        note("Retouch 끔: \(how)")
        audit("quit", ["how": how])
        if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == RetouchIPC.coreLabel { CoreLaunch.markQuit() }
        gate.stop()
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(RetouchIPC.didQuitNotification), object: nil, userInfo: nil, deliverImmediately: true)
        // 응답이 앱에 닿을 시간을 준다. 0으로 끝나면 launchd는 다시 띄우지 않는다
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }

    // MARK: 메뉴 막대 앱

    /// 코어가 도는 동안 메뉴 막대 아이콘이 늘 보이게, 앱 번들 안에서 돌 때 메뉴 막대 앱을 띄워 둔다
    private var menuAppURL: URL? {
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? app : nil
    }

    private func startMenuAppKeeper() {
        guard !options.noXPC, !options.dryRun, menuAppURL != nil else { return }
        let nc = NSWorkspace.shared.notificationCenter
        // 메뉴 막대 앱은 LSUIElement라 NSWorkspace의 didTerminateApplication 알림이 오지 않는다.
        // 실행 중인 앱 목록을 KVO로 보고, 어떤 앱이든 빠지면 2초 뒤 메뉴 막대 앱이 떠 있는지 본다.
        // 빠진 앱은 이미 끝나 실행 파일 경로와 번들 ID가 비어 있을 수 있어 그것으로 거르지 않는다 (1.0.2)
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, change in
            guard change.kind == .removal else { return }
            DispatchQueue.main.async { self?.scheduleMenuAppCheck() }
        }
        nc.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sessionEnding = true
        }
        ensureMenuApp()
    }

    /// 메뉴 막대 앱이 떠 있는지. 먼저 메뉴 막대 앱이 쥐는 잠금 파일의 PID를 본다. 오래 도는 코어 안에서는 앱이 한꺼번에
    /// 켜지고 꺼질 때 실행 중인 앱 목록이 메뉴 막대 앱을 빠뜨려서, 떠 있는데도 새로 띄우곤 했다 (1.0.11까지).
    /// 목록은 잠금을 모르는 앞 버전의 메뉴 막대 앱을 위해 함께 본다.
    /// 코어도 Retouch.app 안의 NSApplication이라 같은 번들 ID로 올라 있으므로 실행 파일 이름으로 가른다 (1.0.2)
    var menuAppRunning: Bool {
        if MenuAppLock.holderAlive() { return true }
        return NSRunningApplication.runningApplications(withBundleIdentifier: RetouchIPC.menuAppBundleID).contains {
            $0.processIdentifier != getpid() && !$0.isTerminated
                && $0.executableURL?.lastPathComponent == RetouchIPC.menuAppExecutable
        }
    }

    /// Finder에서 Retouch를 열었는데 LaunchServices가 코어에 다시 열기를 보냈을 때: 메뉴 막대 앱에 설정 창을 열게 한다.
    /// 메뉴 막대 앱이 없으면 설정 창을 연 채로 띄운다. 사람이 연 것이므로 다시 띄우기 한도를 비운다
    public func showSettingsInMenuApp() {
        if menuAppRunning {
            DistributedNotificationCenter.default().postNotificationName(
                .init(RetouchIPC.showSettingsNotification), object: nil, userInfo: nil, deliverImmediately: true)
        } else {
            menuLaunches.removeAll()
            ensureMenuApp(arguments: ["--settings"], activates: true)
        }
    }

    private var menuCheckScheduled = false

    private func scheduleMenuAppCheck() {
        guard !menuCheckScheduled else { return }
        menuCheckScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.menuCheckScheduled = false
            self?.ensureMenuApp()
        }
    }

    private func ensureMenuApp(arguments: [String] = ["--background"], activates: Bool = false) {
        guard !quitting, !sessionEnding, let url = menuAppURL else { return }
        guard !menuAppRunning else { return }
        let now = Date()
        menuLaunches = menuLaunches.filter { now.timeIntervalSince($0) < 60 }
        guard menuLaunches.count < 3 else { note("메뉴 막대 앱이 자꾸 끝나 다시 띄우지 않음"); return }
        menuLaunches.append(now)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = activates
        cfg.addsToRecentItems = false
        cfg.arguments = arguments
        // 코어가 같은 번들로 이미 떠 있어서, 이것이 없으면 LaunchServices가 새로 띄우지 않고 코어를 가리킨다
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { [weak self] _, err in
            if let err { DispatchQueue.main.async { self?.note("메뉴 막대 앱을 띄우지 못함: \(err.localizedDescription)") } }
        }
    }

    func setEnabled(_ on: Bool) {
        var c = store.config
        c.enabled = on
        try? store.save(c)
        applyConfig(c, error: nil)
    }

    func reloadConfig() {
        store.reload()
        applyConfig(store.config, error: store.lastError)
    }

    func startRecording(expect: [String], note n: String?) { host.startRecording(expect: expect, note: n) }
    func stopRecording() -> String? { host.stopRecording(devices: hub.devices) }

    // MARK: 주기 작업

    private func everySecond() {
        let s = IsSecureEventInputEnabled()
        if s != secureInput {
            secureInput = s
            note(s ? "보안 입력이 켜짐: 그동안 키보드 이벤트를 볼 수 없음" : "보안 입력이 꺼짐")
        }
        if !axTrusted && AXIsProcessTrusted() { axTrusted = true }
        pruneWaiting()
        remindWaiting()
        if approvals.autoUntil != nil && approvals.activeAuto() == nil { autoApproveEnded(why: "시간이 다 됨") }
        if approvals.expireAutoOffer() {
            overlays.hideAutoOffer()
            note("자동 승인 켜기: 30초 안에 ✓가 없어 거둠")
            overlays.showHUD(String(localized: "자동 승인을 켜지 않았습니다 (30초 지남)"), duration: 2)
        }
        tick += 1
        // 시스템의 '탭하여 클릭하기'가 바뀌었을 수 있다
        if tick % 5 == 0 { refreshEngineContext() }
    }

    private func heartbeat() {
        struct Beat: Codable {
            var time: Date; var pid: Int32; var version: String; var tap: Bool; var ax: Bool; var frozen: Bool; var devices: [String: Double]
            var gate: [String: Int]
        }
        let now = MonoClock.now()
        var devs: [String: Double] = [:]
        for (k, v) in hub.lastFrames { devs[k.raw] = (now - v).rounded() }
        let b = Beat(time: Date(), pid: getpid(), version: RetouchVersion.current, tap: gate.isRunning, ax: AXIsProcessTrusted(),
                     frozen: freezeState.frozen, devices: devs, gate: {
                         let c = gate.counters
                         return ["held": c.held, "replayed": c.replayed, "droppedClicks": c.droppedClicks,
                                 "droppedScroll": c.droppedScroll, "blockedSynthetic": c.blockedSynthetic, "reenabled": c.reenabled]
                     }())
        try? JSONFile.write(b, to: RetouchPaths.heartbeat)
    }

    private func pruneAudit() {
        _ = try? audit.prune(olderThanDays: max(1, config.agent.logDays))
    }

    // MARK: 잡일

    func cursor() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

    private func haptic() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    func audit(_ event: String, _ fields: [String: String]) {
        _ = audit.append(event: event, fields: fields)
    }

    func note(_ s: String) {
        log.info("\(s, privacy: .public)")
        lastLog.append(s)
        if lastLog.count > 300 { lastLog.removeFirst(100) }
        if config.advanced.debugLogging {
            let line = ISO8601DateFormatter().string(from: Date()) + " " + s + "\n"
            let url = RetouchPaths.logs.appendingPathComponent("core.log")
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        if ProcessInfo.processInfo.environment["RETOUCH_STDERR"] != nil {
            FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
        }
    }
}
