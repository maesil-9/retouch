import Foundation
import GestureEngine

/// 제스처에 붙이는 동작. JSON에서는 열쇠 하나짜리 객체다: {"semantic": "tab.next"}, {"keys": "alt+cmd+right"}.
public struct ActionSpec: Codable, Sendable, Equatable, Hashable {
    public var semantic: Semantic?
    /// 단축키, 예: "cmd+shift+t", "ctrl+tab"
    public var keys: String?
    /// "defaultBrowser", "finder", 번들 id, 또는 .app 경로
    public var launch: String?
    public var url: String?
    /// 단축어 앱의 단축어 이름
    public var shortcut: String?
    /// AppleScript 원문
    public var appleScript: String?
    /// "middle", "cmd", "right"
    public var click: String?

    public init(semantic: Semantic? = nil, keys: String? = nil, launch: String? = nil, url: String? = nil,
                shortcut: String? = nil, appleScript: String? = nil, click: String? = nil) {
        self.semantic = semantic; self.keys = keys; self.launch = launch; self.url = url
        self.shortcut = shortcut; self.appleScript = appleScript; self.click = click
    }

    public static func semantic(_ s: Semantic) -> ActionSpec { ActionSpec(semantic: s) }
    public static let none = ActionSpec(semantic: Semantic.none)

    /// 앱 실행, URL, 단축어, 스크립트는 설정 파일만 고쳐서는 켜지지 않는다 (사람의 ✓ 확인 필요)
    public var isSensitive: Bool { launch != nil || url != nil || shortcut != nil || appleScript != nil }

    public var isNone: Bool { semantic == Semantic.none || (semantic == nil && keys == nil && launch == nil && url == nil
        && shortcut == nil && appleScript == nil && click == nil) }

    public var summary: String {
        if let s = semantic { return s.name }
        if let k = keys { return KeyCombo.display(k) }
        if let l = launch { return String(localized: "실행: \(l)") }
        if let u = url { return String(localized: "열기: \(u)") }
        if let s = shortcut { return String(localized: "단축어: \(s)") }
        if appleScript != nil { return "AppleScript" }
        if let c = click { return String(localized: "클릭: \(c)") }
        return String(localized: "없음")
    }
}

public struct GestureSetting: Codable, Sendable, Equatable {
    public var enabled: Bool?
    public var action: ActionSpec?
    public init(enabled: Bool? = nil, action: ActionSpec? = nil) { self.enabled = enabled; self.action = action }
}

public struct AppSetting: Codable, Sendable, Equatable {
    /// 이 앱에서 끌 제스처, 또는 "*" (모든 고전 제스처)
    public var disabled: [GestureID] = []
    public var overrides: [String: ActionSpec] = [:]
    public init(disabled: [GestureID] = [], overrides: [String: ActionSpec] = [:]) {
        self.disabled = disabled; self.overrides = overrides
    }
}

public struct DeviceSettings: Codable, Sendable, Equatable {
    public var trackpad = true
    public var magicMouse = true
    /// 장치별 아래 가장자리 무시 폭 (mm). 열쇠는 DeviceID
    public var edgeZone: [String: Float] = [:]
    public init() {}
}

public struct DrawingSettings: Codable, Sendable, Equatable {
    public var enabled = true
    /// 궤적 오버레이
    public var showTrail = true
    /// 1위 점수 최소값과 2위와의 최소 차이 (일반 글자)
    public var minScore: Double = 0.80
    public var minMargin: Double = 0.06
    public init() {}

    /// ✓는 승인과 재개에 쓰이므로 일반 기준을 낮춰도 0.82 밑으로 내려가지 않는다
    public var checkMinScore: Double { max(minScore, 0.82) }
    /// 첫 팔이 아주 짧은 ✓ (/ 위로에 갈고리가 붙은 획과 구별이 어렵다)
    public var shortArmCheckMinScore: Double { max(minScore, 0.88) }
}

public enum HumanFirst: String, Codable, Sendable, CaseIterable {
    case freeze, off
}

public struct AgentSettings: Codable, Sendable, Equatable {
    /// 에이전트 안전 기능 전체. 끄려면 ✓ 확인이 필요하다
    public var safetyEnabled = true
    public var freezeOnPalm = true
    public var freezeShortcut = "ctrl+opt+cmd+period"
    public var humanFirst: HumanFirst = .freeze
    /// 사람 우선과 울타리에서 뺄 자동화 앱 (멈춤에는 예외가 없다)
    public var notAgents: [String] = ["com.stairways.keyboardmaestro.engine", "com.hegenberg.BetterTouchTool",
                                      "com.logi.optionsplus.agent", "org.pqrs.Karabiner-Elements"]
    /// 합성 입력을 보내면 에이전트로 보는 앱 (번들 id나 실행 파일 이름). 훅과 MCP로 연결한 프로세스는 자동으로 더해진다
    public var knownAgents: [String] = ["com.anthropic.claudefordesktop", "com.openai.chat", "com.openai.atlas"]
    /// 트랙패드 ✓로 승인할 수 있는 도구 패턴. 기본값은 비어 있다
    public var gestureApproval: [String] = []
    /// 에이전트가 사람에게 권한을 물을 때(Claude Code의 권한 확인 창) 승인 패널에 띄워 ✓로 허용, X로 거부한다.
    /// 답이 없거나 사람이 패널에서 '에이전트 창에서 답하기'를 누르면 에이전트의 원래 확인 창으로 넘긴다
    public var approvePermissionRequests = true
    public var contextClipboardFallback = false
    public var logDays = 30
    /// 멈출 때 확인된 에이전트 프로세스를 SIGSTOP으로 세운다
    public var stopProcesses = true
    public var touchIDResume = true
    /// 물어보기가 여는 에이전트 앱
    public var askApp = "com.anthropic.claudefordesktop"
    public var watchOverlay = true
    /// 승인 패널에서 '같은 요청은 다시 묻지 않기'를 고르면 이 시간(분) 동안 같은 요청을 ✓ 없이 허용한다. 0이면 이 선택지를 숨긴다
    public var approvalGrantMinutes = 10
    /// 승인 요청이 여럿 쌓이면 한 패널에 모두 띄우고 ✓ 한 번으로 모두 허용, X 한 번으로 모두 거부한다
    public var approveAllPending = false
    /// 승인 패널에서 '자동 승인'을 고르고 ✓하면 이 시간(분, 최대 7일) 동안 모든 승인 요청을 ✓ 없이 허용한다. 0이면 이 선택지를 숨긴다.
    /// 메뉴 막대의 '자동 승인 켜기'는 이 시간 안에서 고른다
    public var autoApproveMinutes = 0
    /// 자동 승인 중에도 alwaysAsk 목록에 맞는 요청은 승인 패널에 띄워 묻는다
    public var alwaysAskEnabled = true
    /// 자동 승인 중에도 묻는 도구 패턴 (AgentBridge.AskList). 비우면 비운 채로 둔다
    public var alwaysAsk: [String] = AgentSettings.defaultAlwaysAsk
    public init() {}

    /// 항상 묻기의 기본 목록: 되돌리기 어렵거나 밖으로 나가는 일, 열쇠와 에이전트 설정에 손대는 일
    public static let defaultAlwaysAsk = [
        "Bash(git push:*)",
        "Bash(git reset --hard:*)",
        "Bash(git clean:*)",
        "Bash(rm:*)",
        "Bash(sudo:*)",
        "Bash(security:*)",
        "Bash(npm publish:*)",
        "Bash(gh release:*)",
        "Bash(gh pr merge:*)",
        "Edit(~/.claude/settings*.json)",
        "Edit(**/.claude/settings*.json)",
        "Edit(~/.claude.json)",
        "Edit(~/.ssh/**)",
        "Read(~/.ssh/**)",
    ]

    /// 승인 패널의 자동 승인 시간으로 고를 수 있는 값 (분). 가장 긴 것은 7일
    public static let autoApproveChoices = [0, 15, 30, 60, 120, 240, 480, 720, 1440, 2 * 1440, 3 * 1440, 7 * 1440]

    enum CodingKeys: String, CodingKey {
        case safetyEnabled, freezeOnPalm, freezeShortcut, humanFirst, notAgents, knownAgents, gestureApproval, approvePermissionRequests,
             contextClipboardFallback, logDays, stopProcesses, touchIDResume, askApp, watchOverlay, approvalGrantMinutes,
             approveAllPending, autoApproveMinutes, alwaysAskEnabled, alwaysAsk
    }

    /// 빠진 열쇠는 기본값으로 둔다. 확인된 안전 설정 파일은 예전 버전이 쓴 것일 수 있다
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AgentSettings()
        safetyEnabled = try c.decodeIfPresent(Bool.self, forKey: .safetyEnabled) ?? d.safetyEnabled
        freezeOnPalm = try c.decodeIfPresent(Bool.self, forKey: .freezeOnPalm) ?? d.freezeOnPalm
        freezeShortcut = try c.decodeIfPresent(String.self, forKey: .freezeShortcut) ?? d.freezeShortcut
        humanFirst = try c.decodeIfPresent(HumanFirst.self, forKey: .humanFirst) ?? d.humanFirst
        notAgents = try c.decodeIfPresent([String].self, forKey: .notAgents) ?? d.notAgents
        knownAgents = try c.decodeIfPresent([String].self, forKey: .knownAgents) ?? d.knownAgents
        gestureApproval = try c.decodeIfPresent([String].self, forKey: .gestureApproval) ?? d.gestureApproval
        approvePermissionRequests = try c.decodeIfPresent(Bool.self, forKey: .approvePermissionRequests) ?? d.approvePermissionRequests
        contextClipboardFallback = try c.decodeIfPresent(Bool.self, forKey: .contextClipboardFallback) ?? d.contextClipboardFallback
        logDays = try c.decodeIfPresent(Int.self, forKey: .logDays) ?? d.logDays
        stopProcesses = try c.decodeIfPresent(Bool.self, forKey: .stopProcesses) ?? d.stopProcesses
        touchIDResume = try c.decodeIfPresent(Bool.self, forKey: .touchIDResume) ?? d.touchIDResume
        askApp = try c.decodeIfPresent(String.self, forKey: .askApp) ?? d.askApp
        watchOverlay = try c.decodeIfPresent(Bool.self, forKey: .watchOverlay) ?? d.watchOverlay
        approvalGrantMinutes = try c.decodeIfPresent(Int.self, forKey: .approvalGrantMinutes) ?? d.approvalGrantMinutes
        approveAllPending = try c.decodeIfPresent(Bool.self, forKey: .approveAllPending) ?? d.approveAllPending
        autoApproveMinutes = try c.decodeIfPresent(Int.self, forKey: .autoApproveMinutes) ?? d.autoApproveMinutes
        alwaysAskEnabled = try c.decodeIfPresent(Bool.self, forKey: .alwaysAskEnabled) ?? d.alwaysAskEnabled
        alwaysAsk = try c.decodeIfPresent([String].self, forKey: .alwaysAsk) ?? d.alwaysAsk
    }
}

/// 안전과 상관없는 에이전트 편의 설정. 바꿀 때 ✓ 확인이 필요 없다
public struct AgentAssistSettings: Codable, Sendable, Equatable {
    /// 에이전트가 사람의 입력이나 허락을 기다리면 알린다 (트랙패드 진동, 화면 알림, 메뉴 막대 표시)
    public var notifyWaiting = true
    /// 사람을 기다린 지 이만큼(분) 지나도 그 에이전트로 가지 않았으면 한 번 더 알린다. 0이면 끔
    public var remindWaitingMinutes = 5
    /// 에이전트가 할 일을 마치면 알린다
    public var notifyDone = true
    /// 물어보기를 에이전트 앱 대신 실행 중인 Claude Code 세션으로 보낸다 (채널)
    public var askViaChannel = false
    public init() {}
}

public struct AdvancedSettings: Codable, Sendable, Equatable {
    /// 타이밍 매개변수를 바꿀 때만 쓴다. 비워 두면 기본값
    public var params: Params?
    public var debugLogging = false
    public init() {}
}

public struct RetouchConfiguration: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version = RetouchConfiguration.currentVersion
    /// 마스터 스위치. 고전 제스처만 멈춘다 (에이전트 안전 기능은 그대로)
    public var enabled = true
    /// 로그인할 때 코어(와 코어가 띄우는 메뉴 막대 앱)를 연다
    public var openAtLogin = true
    public var devices = DeviceSettings()
    public var sensitivity: Double = 1.0
    public var hud = true
    public var drawing = DrawingSettings()
    /// 제스처 열쇠 → 사용자 설정 (카탈로그 기본값을 덮는 것만 적는다)
    public var gestures: [String: GestureSetting] = [:]
    /// 번들 id → 앱별 설정
    public var apps: [String: AppSetting] = [:]
    public var agent = AgentSettings()
    public var agentAssist = AgentAssistSettings()
    public var advanced = AdvancedSettings()

    public init() {}

    // MARK: 해석

    public func isEnabled(_ g: GestureID, app: String? = nil) -> Bool {
        if let app, let a = apps[app], a.disabled.contains(g) || (a.disabled.contains("*") && !g.raw.hasPrefix("agent.")) {
            return false
        }
        if let e = gestures[g.raw]?.enabled { return e }
        return GestureCatalog.info(g)?.defaultEnabled ?? false
    }

    public func action(for g: GestureID, app: String? = nil) -> ActionSpec? {
        if let app, let o = apps[app]?.overrides[g.raw] { return o }
        if let a = gestures[g.raw]?.action { return a }
        if let s = GestureCatalog.info(g)?.defaultSemantic, let sem = Semantic(rawValue: s) { return .semantic(sem) }
        return nil
    }

    /// 앱을 가리지 않고 켜진 제스처 (엔진에 넘길 집합)
    public func enabledGestures() -> Set<GestureID> {
        var set = Set<GestureID>()
        for info in GestureCatalog.all {
            switch info.family {
            case .trackpad: guard enabled && devices.trackpad else { continue }
            case .magicMouse: guard enabled && devices.magicMouse else { continue }
            case .character: guard enabled && drawing.enabled else { continue }
            case .agent: guard agent.safetyEnabled else { continue }
            }
            if info.id == GestureIDs.palm && !agent.freezeOnPalm { continue }
            if isEnabled(info.id) { set.insert(info.id) }
        }
        return set
    }

    public var effectiveParams: Params {
        (advanced.params ?? Params()).scaled(by: sensitivity)
    }

    // MARK: 안전 설정 (사람의 ✓ 확인 전에는 적용하지 않는 부분)

    public struct SafetySnapshot: Codable, Sendable, Equatable {
        public var agent: AgentSettings
        /// "제스처" 또는 "번들id/제스처" → 민감한 동작
        public var sensitiveActions: [String: ActionSpec]
        public init(agent: AgentSettings, sensitiveActions: [String: ActionSpec]) {
            self.agent = agent; self.sensitiveActions = sensitiveActions
        }
    }

    public var safetySnapshot: SafetySnapshot {
        var acts: [String: ActionSpec] = [:]
        for (k, v) in gestures { if let a = v.action, a.isSensitive { acts[k] = a } }
        for (app, s) in apps { for (k, a) in s.overrides where a.isSensitive { acts["\(app)/\(k)"] = a } }
        return SafetySnapshot(agent: agent, sensitiveActions: acts)
    }

    /// 확인된 안전 설정만 남긴 설정. 확인되지 않은 민감한 동작은 '없음'으로 바꾼다
    public func applyingConfirmed(_ confirmed: SafetySnapshot) -> RetouchConfiguration {
        var c = self
        c.agent = confirmed.agent
        for (k, v) in c.gestures {
            if let a = v.action, a.isSensitive, confirmed.sensitiveActions[k] != a { c.gestures[k]?.action = ActionSpec.none }
        }
        for (app, s) in c.apps {
            for (k, a) in s.overrides where a.isSensitive && confirmed.sensitiveActions["\(app)/\(k)"] != a {
                c.apps[app]?.overrides[k] = ActionSpec.none
            }
        }
        return c
    }

    /// 확인된 것과 다른 안전 설정 항목 (확인 패널에 보여 준다)
    public func safetyChanges(from confirmed: SafetySnapshot) -> [String] {
        var out: [String] = []
        let now = safetySnapshot
        if now.agent != confirmed.agent { out.append(String(localized: "에이전트 설정이 바뀌었습니다")) }
        for (k, a) in now.sensitiveActions where confirmed.sensitiveActions[k] != a { out.append("\(k): \(a.summary)") }
        for k in confirmed.sensitiveActions.keys where now.sensitiveActions[k] == nil { out.append(String(localized: "\(k): 삭제")) }
        return out.sorted()
    }

    // MARK: 직렬화 (빠진 열쇠는 기본값으로 채운다)

    public static func decode(_ data: Data) throws -> RetouchConfiguration {
        let user = try JSONSerialization.jsonObject(with: data)
        guard let userDict = user as? [String: Any] else { throw ConfigError.notAnObject }
        let migrated = try Migration.migrate(userDict)
        let defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(RetouchConfiguration())) as! [String: Any]
        let merged = deepMerge(defaults, migrated, mapKeys: ["gestures", "apps", "edgeZone", "overrides"])
        let mergedData = try JSONSerialization.data(withJSONObject: merged)
        return try JSONDecoder().decode(RetouchConfiguration.self, from: mergedData)
    }

    public func encoded() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }
}

public enum ConfigError: Error, LocalizedError {
    case notAnObject
    case newerVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .notAnObject: String(localized: "설정 파일의 맨 위가 JSON 객체가 아닙니다")
        case .newerVersion(let v): String(localized: "더 새 버전(\(v))의 설정 파일입니다")
        }
    }
}

/// 기본값 위에 사용자 값을 덮는다. mapKeys에 든 열쇠는 사용자 지정 사전이라 기본값과 섞지 않고 사용자 것을 그대로 쓴다.
func deepMerge(_ base: [String: Any], _ over: [String: Any], mapKeys: Set<String>) -> [String: Any] {
    var out = base
    for (k, v) in over {
        if let b = base[k] as? [String: Any], let o = v as? [String: Any], !mapKeys.contains(k) {
            out[k] = deepMerge(b, o, mapKeys: mapKeys)
        } else if k == "params", let o = v as? [String: Any] {
            let p = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(Params())) as! [String: Any]
            out[k] = deepMerge(p, o, mapKeys: [])
        } else if k == "gestures" || k == "apps", let o = v as? [String: Any] {
            // 사용자 사전 안의 항목도 빠진 열쇠를 채워 둔다
            out[k] = o.mapValues { item -> Any in
                guard var d = item as? [String: Any] else { return item }
                if k == "apps" {
                    if d["disabled"] == nil { d["disabled"] = [String]() }
                    if d["overrides"] == nil { d["overrides"] = [String: Any]() }
                }
                return d
            }
        } else {
            out[k] = v
        }
    }
    return out
}

enum Migration {
    static func migrate(_ dict: [String: Any]) throws -> [String: Any] {
        let v = dict["version"] as? Int ?? 1
        if v > RetouchConfiguration.currentVersion { throw ConfigError.newerVersion(v) }
        var d = dict
        // 버전 1이 첫 버전이다. 이후 버전이 생기면 여기서 한 단계씩 올린다.
        d["version"] = RetouchConfiguration.currentVersion
        return d
    }
}
