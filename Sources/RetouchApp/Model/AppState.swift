import AppKit
import AgentBridge
import Foundation
import GestureEngine
import Observation
import RetouchConfig
import RetouchIPC
import SwiftUI

/// 앱 전체의 상태. 코어 상태를 주기적으로 묻고, 설정의 작업 사본을 들고 있다가 바뀌면 저장한다.
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    // MARK: 코어

    /// 마지막으로 받은 코어 상태. 코어에 닿지 못하면 nil
    var status: CoreStatus?
    /// 첫 질의를 마쳤는지 (그 전에는 '연결 중'으로 보인다)
    var didFirstPoll = false
    var coreReachable: Bool { status != nil }
    /// 이 앱의 손쉬운 사용 권한. 앱과 코어는 권한 항목 하나를 함께 쓴다
    var axTrusted = AXHelper.isTrusted

    // MARK: Claude Code 연결

    var hookState: HookInstallState = .notInstalled
    var mcpInstalled = false
    var integrationError: String?
    /// 훅과 MCP를 함께 본 연결 상태. ~/.claude.json이 클 수 있어 설정 화면을 열 때와 바꾼 뒤에만 읽는다
    var claude: ClaudeConnection?
    /// 방금 연결해서 Claude Code를 다시 시작하라고 알려야 하는지
    var claudeNeedsRestart = false
    /// 다른 에이전트(Codex CLI, Grok Build, Antigravity CLI)의 연결 상태
    var otherAgents: [AgentKind: OtherAgents.Status] = [:]
    /// 방금 연결한 다른 에이전트에서 사람이 할 일
    var otherAgentNotes: [AgentKind: String] = [:]

    // MARK: 로그인 항목

    var mainAppLogin: LoginItems.State = .notRegistered
    var coreAgent: LoginItems.State = .notRegistered
    var loginError: String?

    // MARK: 알림

    /// 메뉴와 설정 창 위쪽에 잠깐 보여 줄 한 줄
    var notice: String?

    // MARK: 설정

    /// 설정의 작업 사본. 바꾸면 잠시 뒤 저장하고 코어에 다시 읽으라고 알린다
    var config: RetouchConfiguration {
        didSet {
            guard !applyingExternal, config != oldValue else { return }
            scheduleSave()
        }
    }

    /// 앱이 설정 파일을 읽거나 쓰다 생긴 오류
    var configFileError: String?
    var settingsPane: SettingsPane = .general

    @ObservationIgnored let store: ConfigStore
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: RetouchConfiguration?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var applyingExternal = false

    private init() {
        let store = ConfigStore()
        self.store = store
        self.config = store.config
        self.configFileError = store.lastError
        store.onChange = { cfg, err in
            Task { @MainActor in AppState.shared.applyExternal(cfg, err) }
        }
        store.watch()
        refreshLoginItems()
    }

    // MARK: 상태 질의

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                await self?.pollOnce(refreshIntegration: tick % 8 == 0)
                tick += 1
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    func pollOnce(refreshIntegration: Bool = false) async {
        axTrusted = AXHelper.isTrusted
        do {
            let reply = try await CoreClient.shared.request(.status, timeout: 1.2)
            if case .status(let s) = reply { setStatus(s) } else { status = nil }
        } catch {
            status = nil
        }
        didFirstPoll = true
        if refreshIntegration { await refreshHookState(includingMCP: false) }
    }

    /// 바뀐 것이 없으면 그대로 두어 화면을 다시 그리지 않는다
    private func setStatus(_ s: CoreStatus) {
        let enc = JSONEncoder()
        if let old = status, let a = try? enc.encode(old), let b = try? enc.encode(s), a == b { return }
        status = s
    }

    /// 요청 하나를 보내고 실패는 조용히 알림 줄로만 보여 준다
    @discardableResult
    func send(_ req: IPCRequest, timeout: TimeInterval = 3, failure: String? = nil) async -> IPCResponse? {
        do {
            let r = try await CoreClient.shared.request(req, timeout: timeout)
            if case .error(let msg) = r { show(notice: msg) }
            Task { await self.pollOnce() }
            return r
        } catch {
            if let failure { show(notice: failure) }
            return nil
        }
    }

    func show(notice text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    // MARK: 메뉴 동작

    var isEnabled: Bool { status?.enabled ?? config.enabled }

    func setEnabled(_ on: Bool) {
        config.enabled = on
        Task { await send(.setEnabled(on)) }
    }

    var pausedUntil: Date? {
        guard let d = status?.pausedUntil, d > Date() else { return nil }
        return d
    }

    func pauseOneHour() { Task { await send(.pause(seconds: 3600), failure: String(localized: "코어에 연결할 수 없어 일시 정지하지 못했습니다")) } }
    func resumeFromPause() { Task { await send(.pause(seconds: nil)) } }

    var isFrozen: Bool { status?.freeze.frozen ?? FreezeFile.isFrozen }

    /// 멈추기는 언제나 안전하므로 코어가 없어도 시도한다
    /// 자동 승인을 끝낸다
    func stopAutoApprove() {
        Task {
            if await send(.stopAutoApprove) == nil { show(notice: String(localized: "코어에 연결할 수 없습니다")) }
        }
    }

    /// 메뉴에서 고른 시간으로 자동 승인을 켜려 한다. 코어가 확인 패널을 띄우고, 트랙패드 ✓를 그려야 켜진다
    func startAutoApprove(minutes: Int) {
        Task {
            if await send(.startAutoApprove(minutes: minutes)) == nil { show(notice: String(localized: "코어에 연결할 수 없습니다")) }
        }
    }

    /// 메뉴의 '자동 승인 켜기'에서 고를 수 있는 시간 (분). 설정의 자동 승인 시간까지
    var autoApproveStartChoices: [Int] {
        let limit = config.agent.autoApproveMinutes
        return AgentSettings.autoApproveChoices.filter { $0 > 0 && $0 <= limit }
    }

    /// 메뉴에서 고른 기다리는 에이전트의 앱으로 간다
    func goToAgent(_ pid: Int32) {
        Task {
            if await send(.goToAgent(pid: pid)) == nil { show(notice: String(localized: "코어에 연결할 수 없습니다")) }
        }
    }

    func freezeAgents() {
        Task {
            if await send(.freeze(reason: "메뉴에서 멈춤")) != nil { return }
            // 코어에 닿지 못하면 멈춤 상태 파일에 적는다. 훅은 이 파일을 읽어 도구 호출을 거부하고, 코어는 다시 뜨면 복원한다
            if FreezeFile.isFrozen { return }
            let fs = FreezeState(frozen: true, since: Date(), reason: "메뉴에서 멈춤 (코어 없음)")
            do {
                try JSONFile.write(fs, to: RetouchPaths.freezeState)
                show(notice: String(localized: "코어에 닿지 못해 멈춤 상태 파일에 적었습니다. 훅은 도구 호출을 거부합니다"))
            } catch {
                show(notice: String(localized: "멈추지 못했습니다: \(error.localizedDescription)"))
            }
        }
    }

    func resumeWithTouchID() {
        // 코어가 Touch ID 창을 띄우고 사람이 답할 때까지 기다린다
        Task {
            let r = await send(.resumeWithTouchID, timeout: 90, failure: String(localized: "Touch ID로 재개하지 못했습니다"))
            if case .ok = r { show(notice: String(localized: "에이전트를 다시 움직이게 했습니다")) }
        }
    }

    // MARK: 코어 등록

    func refreshLoginItems() {
        mainAppLogin = LoginItems.mainAppState
        coreAgent = LoginItems.coreState
    }

    /// 코어를 등록해 띄운다. 승인이 필요하면 시스템 설정의 로그인 항목을 연다
    func startCore() {
        loginError = nil
        CoreLaunch.requestStart()
        do {
            try LoginItems.registerCore()
        } catch {
            loginError = String(localized: "코어를 등록하지 못했습니다: \(error.localizedDescription)")
        }
        refreshLoginItems()
        if coreAgent == .requiresApproval { LoginItems.openSystemSettings() }
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            await pollOnce()
        }
    }

    /// 로그인할 때 코어가 뜨고, 코어가 메뉴 막대 앱을 띄운다
    var openAtLogin: Bool { config.openAtLogin && coreAgent == .enabled }

    /// 코어는 늘 등록해 둔다 (앱이 연결하면 뜬다). 로그인할 때 뜰지는 설정으로 정하고 코어가 시작할 때 읽는다
    func setOpenAtLogin(_ on: Bool) {
        loginError = nil
        config.openAtLogin = on
        if on {
            CoreLaunch.requestStart()
            do { try LoginItems.registerCore() } catch {
                loginError = String(localized: "로그인 항목을 바꾸지 못했습니다: \(error.localizedDescription)")
            }
        }
        // 메뉴 막대 앱은 코어가 띄우므로 따로 로그인 항목에 두지 않는다
        try? LoginItems.unregisterMainApp()
        refreshLoginItems()
        if coreAgent == .requiresApproval { LoginItems.openSystemSettings() }
    }

    /// 메뉴의 Retouch 끄기. 코어가 끝나면 분산 알림을 받아 이 앱도 끝난다
    func quitRetouch() {
        Task {
            guard coreReachable else { NSApp.terminate(nil); return }
            switch await send(.quit) {
            case .quit(let confirmNeeded)?:
                if confirmNeeded {
                    show(notice: String(localized: "30초 안에 트랙패드에 ✓를 그리면 Retouch가 꺼집니다"))
                } else {
                    NSApp.terminate(nil)
                }
            case nil:
                NSApp.terminate(nil)
            default:
                break // 오류는 send가 알림으로 보여 준다
            }
        }
    }

    // MARK: Claude Code 연결

    /// 훅 상태는 작은 파일 두 개만 읽으므로 자주 본다. MCP 등록은 ~/.claude.json(클 수 있다)을 읽으므로 물을 때만 본다
    func refreshHookState(includingMCP: Bool = true) async {
        if includingMCP {
            let c = await Task.detached { ClaudeIntegration.connection() }.value
            claude = c
            hookState = c.hook
            mcpInstalled = c.mcpCommand != nil
            otherAgents = await Task.detached {
                Dictionary(uniqueKeysWithValues: OtherAgents.supported.map { ($0, OtherAgents.status($0)) })
            }.value
        } else {
            let hook = await Task.detached { ClaudeIntegration.hookState() }.value
            hookState = hook
            claude?.hook = hook
        }
    }

    func runIntegration(_ label: String, onSuccess: (() -> Void)? = nil, _ work: @escaping @Sendable () throws -> Void) {
        integrationError = nil
        Task {
            do {
                try await Task.detached { try work() }.value
                show(notice: String(localized: "\(label) 완료"))
                onSuccess?()
            } catch {
                integrationError = String(localized: "\(label) 실패: \(error.localizedDescription)")
            }
            await refreshHookState()
        }
    }

    /// 훅과 MCP를 한 번에 넣는다. 이미 열린 Claude Code는 다시 시작해야 읽는다
    func connectClaude() {
        runIntegration(String(localized: "Claude Code 연결"), onSuccess: { [weak self] in self?.claudeNeedsRestart = true }) {
            try ClaudeIntegration.connect()
        }
    }

    func disconnectClaude() {
        runIntegration(String(localized: "Claude Code 연결 해제"), onSuccess: { [weak self] in self?.claudeNeedsRestart = false }) {
            try ClaudeIntegration.disconnect()
        }
    }

    func connectOther(_ agent: AgentKind) {
        runIntegration(String(localized: "\(agent.displayName) 연결"), onSuccess: { [weak self] in
            self?.otherAgentNotes[agent] = OtherAgents.afterConnectNote(agent)
        }) {
            try OtherAgents.connect(agent)
        }
    }

    func disconnectOther(_ agent: AgentKind) {
        runIntegration(String(localized: "\(agent.displayName) 연결 해제"), onSuccess: { [weak self] in self?.otherAgentNotes[agent] = nil }) {
            try OtherAgents.disconnect(agent)
        }
    }

    // MARK: 언어

    /// 설정에서 고른 화면 언어
    var language: AppLanguage = AppLanguage.chosen

    /// 이 프로세스가 뜰 때의 언어 설정. 이것과 다르면 다시 시작해야 화면에 반영된다
    private let launchLanguage = AppLanguage.chosen

    var languageNeedsRelaunch: Bool { language != launchLanguage }

    func setLanguage(_ l: AppLanguage) {
        language = l
        l.save()
    }

    /// 코어와 메뉴 막대 앱을 다시 띄워 새 언어를 읽게 한다. 코어는 launchd가 곧바로 다시 올리고,
    /// 새 코어가 메뉴 막대 앱을 띄우며, 그 앱이 설정 창을 다시 연다. 코어가 없으면 이 앱만 다시 연다.
    /// 멈춤 중에는 하지 않는다
    func relaunchForLanguage() {
        guard !isFrozen else {
            show(notice: String(localized: "멈춤을 푼 뒤에 다시 시작하세요"))
            return
        }
        flushPendingSave()
        UserDefaults.standard.set(true, forKey: RelaunchFlag.key)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        if coreReachable {
            p.arguments = ["-c", "sleep 0.5; exec /bin/launchctl kickstart -k gui/\(getuid())/\(RetouchIPC.coreLabel)"]
        } else {
            // 코어가 없으면 이 앱만 다시 연다
            p.arguments = ["-c", "sleep 0.5; exec /usr/bin/open -n \"$0\"", Bundle.main.bundlePath]
        }
        do {
            try p.run()
        } catch {
            UserDefaults.standard.removeObject(forKey: RelaunchFlag.key)
            show(notice: String(localized: "다시 시작하지 못했습니다. Retouch를 끄고 다시 여세요"))
            return
        }
        NSApp.terminate(nil)
    }

    /// 메뉴에서 보여 줄 연결 상태. nil이면 아직 연결되지 않았다
    var claudeConnectedSummary: String? {
        switch hookState {
        case .notInstalled: return nil
        case .installed, .managed:
            if let seen = status?.hookSeen { return String(localized: "연결됨 (마지막 호출 \(Fmt.relative(seen)))") }
            return String(localized: "연결됨, 아직 호출 없음")
        }
    }


    // MARK: 설정 저장

    private func scheduleSave() {
        saveTask?.cancel()
        pendingSave = config
        let snapshot = config
        let store = store
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            do {
                try await Task.detached { try store.save(snapshot) }.value
                self?.pendingSave = nil
                self?.configFileError = nil
            } catch {
                self?.configFileError = String(localized: "설정을 저장하지 못했습니다: \(error.localizedDescription)")
                return
            }
            _ = try? await CoreClient.shared.request(.reloadConfig, timeout: 2)
        }
    }

    /// 종료 직전에 아직 저장하지 않은 변경을 쓴다
    func flushPendingSave() {
        guard let c = pendingSave else { return }
        saveTask?.cancel()
        try? store.save(c)
        pendingSave = nil
    }

    private func applyExternal(_ cfg: RetouchConfiguration, _ err: String?) {
        configFileError = err
        guard err == nil || cfg != config else { return }
        if pendingSave != nil {
            saveTask?.cancel()
            pendingSave = nil
            show(notice: String(localized: "설정 파일이 바깥에서 바뀌어 다시 읽었습니다"))
        }
        applyingExternal = true
        config = cfg
        applyingExternal = false
    }

    /// 설정을 기본값으로 되돌린다
    func resetConfig() {
        config = RetouchConfiguration()
    }

    // MARK: 설정 편집 도우미

    /// 제스처 켜기. 카탈로그 기본값과 같으면 사용자 값을 지운다
    func gestureEnabledBinding(_ id: GestureID) -> BindingBox<Bool> {
        BindingBox(get: { [unowned self] in config.isEnabled(id) }, set: { [unowned self] on in
            var s = config.gestures[id.raw] ?? GestureSetting()
            let def = GestureCatalog.info(id)?.defaultEnabled ?? false
            s.enabled = on == def ? nil : on
            config.gestures[id.raw] = (s.enabled == nil && s.action == nil) ? nil : s
        })
    }

    /// 제스처 동작. 카탈로그 기본 동작과 같으면 사용자 값을 지운다
    func gestureActionBinding(_ id: GestureID) -> BindingBox<ActionSpec> {
        BindingBox(get: { [unowned self] in config.action(for: id) ?? ActionSpec.none }, set: { [unowned self] a in
            var s = config.gestures[id.raw] ?? GestureSetting()
            let def = GestureCatalog.info(id)?.defaultSemantic.flatMap(Semantic.init(rawValue:)).map(ActionSpec.semantic)
            s.action = a == def ? nil : a
            config.gestures[id.raw] = (s.enabled == nil && s.action == nil) ? nil : s
        })
    }

    /// 이 제스처에 걸린 앱별 설정 요약. 예: "VS Code ⌥⌘→, Terminal 끔"
    func appOverrideSummary(_ id: GestureID) -> [String] {
        var out: [String] = []
        for (bundle, s) in config.apps.sorted(by: { AppInfo.name($0.key) < AppInfo.name($1.key) }) {
            let name = AppInfo.name(bundle)
            if s.disabled.contains(id) || (s.disabled.contains("*") && !id.raw.hasPrefix("agent.")) {
                out.append(String(localized: "\(name) 끔"))
            } else if let o = s.overrides[id.raw] {
                out.append("\(name) \(o.summary)")
            }
        }
        return out
    }
}

/// 클로저 한 쌍을 SwiftUI Binding으로 바꾸기 쉽게 묶어 둔다
struct BindingBox<Value> {
    let get: () -> Value
    let set: (Value) -> Void
}

enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general, trackpad, magicMouse, characters, agent, apps, advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "일반")
        case .trackpad: String(localized: "트랙패드")
        case .magicMouse: "Magic Mouse"
        case .characters: String(localized: "문자 인식")
        case .agent: String(localized: "에이전트")
        case .apps: String(localized: "앱별 설정")
        case .advanced: String(localized: "고급")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .trackpad: "rectangle.and.hand.point.up.left"
        case .magicMouse: "magicmouse"
        case .characters: "signature"
        case .agent: "hand.raised"
        case .apps: "square.grid.2x2"
        case .advanced: "slider.horizontal.3"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .trackpad: .blue
        case .magicMouse: .indigo
        case .characters: .purple
        case .agent: .red
        case .apps: .teal
        case .advanced: .gray
        }
    }
}

extension BindingBox {
    var binding: Binding<Value> { Binding(get: get, set: set) }
}

/// 코어가 죽어 있어도 멈춤 여부는 상태 파일로 안다 (훅과 같은 방식)
enum FreezeFile {
    static var isFrozen: Bool {
        JSONFile.read(FreezeState.self, from: RetouchPaths.freezeState)?.frozen ?? false
    }
}
