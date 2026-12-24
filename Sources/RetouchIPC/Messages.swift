import Foundation
import RetouchConfig

/// 코어(RetouchCore)와 앱, 명령줄 도구 사이의 XPC 메시지. 모두 JSON으로 오간다.
public enum RetouchIPC {
    /// LaunchAgent plist의 MachServices 열쇠와 같아야 한다
    public static let machServiceName = "local.retouch.core"
    public static let appBundleID = "local.retouch.Retouch"
    public static let coreLabel = "local.retouch.core"
    public static let menuAppBundleID = "local.retouch.Retouch"
    /// 메뉴 막대 앱의 실행 파일 이름. 코어도 같은 번들 안의 NSApplication이라 번들 ID가 같으므로 이것으로 가른다
    public static let menuAppExecutable = "RetouchApp"
    /// 메뉴 막대 앱에 설정 창을 열라는 분산 알림 (Finder에서 연 것이 코어로 갔을 때)
    public static let showSettingsNotification = "local.retouch.showSettings"
    /// 코어가 사람의 요청으로 끝날 때 보내는 분산 알림. 메뉴 막대 앱도 따라 끝난다
    public static let didQuitNotification = "local.retouch.didQuit"
}

@objc public protocol RetouchCoreProtocol {
    func send(_ request: Data, reply: @escaping (Data) -> Void)
}

public enum ControlState: String, Codable, Sendable {
    /// 에이전트가 조작할 수 있다
    case agent
    /// 사람이 넘겨받았다 (사람 우선)
    case human
    /// 멈춤
    case frozen
}

/// 멈춤 상태 파일. 코어가 죽어 있어도 훅이 이것을 읽는다.
public struct FreezeState: Codable, Sendable, Equatable {
    public var frozen: Bool
    public var since: Date?
    public var reason: String?
    /// SIGSTOP으로 세운 프로세스
    public var stoppedPIDs: [Int32]
    public init(frozen: Bool = false, since: Date? = nil, reason: String? = nil, stoppedPIDs: [Int32] = []) {
        self.frozen = frozen; self.since = since; self.reason = reason; self.stoppedPIDs = stoppedPIDs
    }

    /// 멈춘 이유를 화면에 보일 글로 바꾼다. 이유 값은 감사 기록과 판단(사람 우선, 메뉴, 명령줄)에 쓰므로
    /// 한국어 그대로 오가고, 보일 때만 현지화한다. 모르는 이유(사람이 적은 글)는 그대로 둔다
    public static func displayReason(_ reason: String) -> String {
        if reason.hasPrefix("명령줄: ") {
            let rest = displayReason(String(reason.dropFirst("명령줄: ".count)))
            return String(localized: "명령줄: \(rest)")
        }
        if reason.hasPrefix("메뉴: ") {
            let rest = displayReason(String(reason.dropFirst("메뉴: ".count)))
            return String(localized: "메뉴: \(rest)")
        }
        switch reason {
        case "제스처": return String(localized: "제스처")
        case "손바닥": return String(localized: "손바닥")
        case "멈춤 단축키": return String(localized: "멈춤 단축키")
        case "울타리 창이 닫힘": return String(localized: "울타리 창이 닫힘")
        case "사람 우선": return String(localized: "사람 우선")
        case "멈춤 상태 파일": return String(localized: "멈춤 상태 파일")
        case "명령줄에서 멈춤": return String(localized: "명령줄에서 멈춤")
        case "메뉴에서 멈춤": return String(localized: "메뉴에서 멈춤")
        case "메뉴에서 멈춤 (코어 없음)": return String(localized: "메뉴에서 멈춤 (코어 없음)")
        default: return reason
        }
    }
}

public struct DeviceStatus: Codable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var name: String
    public var transport: String
    public var familyID: Int
    public var surfaceMM: [Float]
    public var alive: Bool
    public var lastFrameAgo: Double?
    public init(id: String, kind: String, name: String, transport: String, familyID: Int, surfaceMM: [Float], alive: Bool,
                lastFrameAgo: Double?) {
        self.id = id; self.kind = kind; self.name = name; self.transport = transport; self.familyID = familyID
        self.surfaceMM = surfaceMM; self.alive = alive; self.lastFrameAgo = lastFrameAgo
    }
}

public struct RecentGesture: Codable, Sendable {
    public var name: String
    public var app: String?
    public var at: Date
    public init(name: String, app: String?, at: Date) { self.name = name; self.app = app; self.at = at }
}

/// 훅과 MCP로 붙는 에이전트 종류. 훅 입출력 형식이 저마다 다르다
public enum AgentKind: String, Codable, Sendable, CaseIterable {
    case claude, codex, cursor, antigravity

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        case .cursor: "Grok Build"
        case .antigravity: "Antigravity CLI"
        }
    }

    /// 이름이 바뀐 에이전트의 예전 이름. 설정에서 새 이름 옆에 적어 찾기 쉽게 한다
    public var formerName: String? {
        switch self {
        case .cursor: "Cursor"
        default: nil
        }
    }
}

/// 에이전트 훅이 알려 온 상태 (입력을 기다림, 할 일을 마침)
public struct AgentNotice: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// 사람의 입력이나 허락을 기다린다
        case waiting
        /// 할 일을 마쳤다
        case done
    }

    public var kind: Kind
    public var agent: AgentKind
    /// 에이전트가 준 알림 문구 (있으면)
    public var message: String?
    /// 훅 명령을 띄운 프로세스
    public var parentPID: Int32
    public init(kind: Kind, agent: AgentKind, message: String?, parentPID: Int32) {
        self.kind = kind; self.agent = agent; self.message = message; self.parentPID = parentPID
    }
}

/// 사람을 기다리는 에이전트 (메뉴 막대에 보인다)
public struct WaitingAgent: Codable, Sendable, Identifiable {
    public var id: Int32
    public var name: String
    public var kind: AgentNotice.Kind
    public var message: String?
    public var since: Date
    /// 그 에이전트의 작업 폴더 (~로 줄인 것). 1.0.9에서 더했다
    public var folder: String?
    public init(id: Int32, name: String, kind: AgentNotice.Kind, message: String?, since: Date, folder: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.message = message; self.since = since; self.folder = folder
    }
}

/// 에이전트가 한 일 한 줄 (멈춤 화면과 상태에 보인다)
public struct ActivityItem: Codable, Sendable {
    public var at: Date
    public var agent: String
    public var text: String
    public init(at: Date, agent: String, text: String) { self.at = at; self.agent = agent; self.text = text }
}

/// 같은 요청을 ✓ 없이 허용하는 기한
public struct GrantSummary: Codable, Sendable {
    public var agent: String
    public var what: String
    public var until: Date
    public init(agent: String, what: String, until: Date) { self.agent = agent; self.what = what; self.until = until }
}

/// MCP 서버가 Claude Code 세션에 채널 알림으로 보낼 것
public struct ChannelEvent: Codable, Sendable, Equatable {
    public var content: String
    /// 열쇠는 영문자, 숫자, 밑줄만 (Claude Code가 다른 열쇠는 버린다)
    public var meta: [String: String]
    public init(content: String, meta: [String: String]) { self.content = content; self.meta = meta }
}

public struct ApprovalSummary: Codable, Sendable {
    public var id: String
    public var tool: String
    public var agent: String
    public var expires: Date
    /// 기다리는 요청 수 (보이는 것 포함). 예전 코어의 답에는 없다
    public var count: Int?
    public init(id: String, tool: String, agent: String, expires: Date, count: Int? = nil) {
        self.id = id; self.tool = tool; self.agent = agent; self.expires = expires; self.count = count
    }
}

public struct CoreStatus: Codable, Sendable {
    public var version: String
    public var pid: Int32
    public var axTrusted: Bool
    public var eventTapActive: Bool
    public var enabled: Bool
    public var pausedUntil: Date?
    public var control: ControlState
    public var freeze: FreezeState
    public var devices: [DeviceStatus]
    public var recent: RecentGesture?
    public var hookSeen: Date?
    public var mcpClients: [String]
    public var pendingApproval: ApprovalSummary?
    /// 확인을 기다리는 안전 설정 변경
    public var pendingSafetyChanges: [String]
    public var configError: String?
    public var secureInput: Bool
    public var recording: String?
    // 아래는 1.0.4에서 더했다. 예전 코어의 답에는 없다
    /// 사람을 기다리는 에이전트
    public var waiting: [WaitingAgent]?
    /// 에이전트가 최근에 한 일 (최신이 뒤)
    public var activity: [ActivityItem]?
    /// 같은 요청을 ✓ 없이 허용하는 중인 것
    public var grants: [GrantSummary]?
    /// 채널 알림을 받으려고 기다리는 MCP 클라이언트
    public var channelListeners: [String]?
    /// 사람이 켠 자동 승인이 끝나는 때 (1.0.7에서 더했다)
    public var autoApproveUntil: Date?

    public init(version: String, pid: Int32, axTrusted: Bool, eventTapActive: Bool, enabled: Bool, pausedUntil: Date?,
                control: ControlState, freeze: FreezeState, devices: [DeviceStatus], recent: RecentGesture?, hookSeen: Date?,
                mcpClients: [String], pendingApproval: ApprovalSummary?, pendingSafetyChanges: [String], configError: String?,
                secureInput: Bool, recording: String?, waiting: [WaitingAgent]? = nil, activity: [ActivityItem]? = nil,
                grants: [GrantSummary]? = nil, channelListeners: [String]? = nil, autoApproveUntil: Date? = nil) {
        self.waiting = waiting; self.activity = activity; self.grants = grants; self.channelListeners = channelListeners
        self.autoApproveUntil = autoApproveUntil
        self.version = version; self.pid = pid; self.axTrusted = axTrusted; self.eventTapActive = eventTapActive
        self.enabled = enabled; self.pausedUntil = pausedUntil; self.control = control; self.freeze = freeze
        self.devices = devices; self.recent = recent; self.hookSeen = hookSeen; self.mcpClients = mcpClients
        self.pendingApproval = pendingApproval; self.pendingSafetyChanges = pendingSafetyChanges
        self.configError = configError; self.secureInput = secureInput; self.recording = recording
    }
}

/// 터치 시각화 창이 30Hz로 가져가는 스냅숏
public struct VisualizerSnapshot: Codable, Sendable {
    public struct Touch: Codable, Sendable {
        public var id: Int32
        public var x: Float
        public var y: Float
        public var size: Float
        public var fixed: Bool
        public var palm: Bool
        public init(id: Int32, x: Float, y: Float, size: Float, fixed: Bool, palm: Bool) {
            self.id = id; self.x = x; self.y = y; self.size = size; self.fixed = fixed; self.palm = palm
        }
    }

    public struct Device: Codable, Sendable {
        public var id: String
        public var kind: String
        public var surfaceMM: [Float]
        public var touches: [Touch]
        public init(id: String, kind: String, surfaceMM: [Float], touches: [Touch]) {
            self.id = id; self.kind = kind; self.surfaceMM = surfaceMM; self.touches = touches
        }
    }

    public var devices: [Device]
    /// 최근 인식 (최신이 뒤)
    public var events: [String]
    public var hints: [String]
    public init(devices: [Device], events: [String], hints: [String]) {
        self.devices = devices; self.events = events; self.hints = hints
    }
}

/// Claude Code PreToolUse 훅 입력에서 Retouch가 쓰는 부분
public struct HookRequest: Codable, Sendable {
    public var toolName: String
    /// tool_input 원문 JSON
    public var toolInputJSON: String
    public var cwd: String?
    public var sessionID: String?
    /// 훅 명령을 띄운 프로세스 (보통 Claude Code)
    public var parentPID: Int32
    public var parentPath: String?
    /// 훅을 부른 에이전트 종류. 없으면 Claude Code
    public var agentKind: AgentKind?
    /// 어느 훅에서 왔는지. 없으면 도구 실행 전 훅 (예전 명령줄 도구와 맞추려고 선택 값으로 둔다)
    public var stage: HookStage?
    /// 대화 안의 하위 에이전트 (Claude Code의 agent_id). 없으면 본 대화
    public var threadID: String?
    /// 이 도구 호출의 id (Claude Code의 tool_use_id). 도구 실행 전 훅에만 온다 (1.0.8에서 더했다)
    public var toolUseID: String?
    /// 대화 기록 파일 (Claude Code의 transcript_path). 권한 확인에 에이전트 창에서 답했는지 알아보는 데만 쓴다 (1.0.8에서 더했다)
    public var transcriptPath: String?

    public init(toolName: String, toolInputJSON: String, cwd: String?, sessionID: String?, parentPID: Int32, parentPath: String?,
                agentKind: AgentKind? = nil, stage: HookStage? = nil, threadID: String? = nil,
                toolUseID: String? = nil, transcriptPath: String? = nil) {
        self.toolName = toolName; self.toolInputJSON = toolInputJSON; self.cwd = cwd; self.sessionID = sessionID
        self.parentPID = parentPID; self.parentPath = parentPath; self.agentKind = agentKind; self.stage = stage
        self.threadID = threadID; self.toolUseID = toolUseID; self.transcriptPath = transcriptPath
    }

    public var isPermissionRequest: Bool { stage == .permissionRequest }

    /// 같은 대화의 같은 흐름(본 대화 또는 같은 하위 에이전트)에서 온 요청인지. 대화를 모르면 아니다
    public func sameThread(as other: HookRequest) -> Bool {
        sessionID != nil && sessionID == other.sessionID && threadID == other.threadID
    }
}

public enum HookStage: String, Codable, Sendable {
    /// 도구를 쓰기 직전 (모든 도구 호출)
    case preToolUse
    /// 에이전트가 사람에게 권한을 물으려는 순간 (권한 확인 창이 뜰 호출만)
    case permissionRequest
}

public enum HookDecision: String, Codable, Sendable {
    case allow, deny
    /// 아무것도 출력하지 않아 Claude Code의 원래 흐름으로 넘긴다
    case passthrough
}

public struct HookReply: Codable, Sendable {
    public var decision: HookDecision
    public var reason: String?
    public init(decision: HookDecision, reason: String? = nil) { self.decision = decision; self.reason = reason }
}

public struct PointedContext: Codable, Sendable {
    public struct Element: Codable, Sendable {
        public var role: String?
        public var label: String?
        public var value: String?
        public init(role: String?, label: String?, value: String?) { self.role = role; self.label = label; self.value = value }
    }

    public var app: String?
    public var bundleID: String?
    public var windowTitle: String?
    public var element: Element?
    public var url: String?
    /// base64 PNG. 화면 기록 권한이 있을 때만
    public var screenshotPNG: String?
    public var provenance: String
    public init(app: String?, bundleID: String?, windowTitle: String?, element: Element?, url: String?, screenshotPNG: String?,
                provenance: String = "untrusted_page_content") {
        self.app = app; self.bundleID = bundleID; self.windowTitle = windowTitle; self.element = element; self.url = url
        self.screenshotPNG = screenshotPNG; self.provenance = provenance
    }
}

public enum IPCRequest: Codable, Sendable {
    case status
    case visualizer
    /// 고전 제스처만 멈춘다. nil이면 다시 켠다
    case pause(seconds: Double?)
    case setEnabled(Bool)
    /// 멈추기는 누구나 할 수 있다
    case freeze(reason: String)
    /// Touch ID로 재개 (코어가 직접 생체 인증을 띄운다)
    case resumeWithTouchID
    case reloadConfig
    case startRecording(expect: [String], note: String?)
    case stopRecording
    case hook(HookRequest)
    /// MCP 서버 프로세스가 연결을 알린다
    case mcpHello(clientName: String, parentPID: Int32, parentPath: String?)
    case mcpGetPointedContext(parentPID: Int32)
    case mcpReportStep(parentPID: Int32, text: String, progress: Double?)
    case mcpGetControlState
    /// 에이전트 훅이 상태를 알린다 (입력을 기다림, 할 일을 마침)
    case agentNotice(AgentNotice)
    /// MCP 서버가 채널 알림을 기다린다. 코어는 보낼 것이 생기거나 조금 지나면 답한다
    case mcpWaitEvent(parentPID: Int32)
    /// Retouch를 끈다. 메뉴 막대 앱만 보낼 수 있고, 에이전트 안전 기능이 켜져 있으면 ✓로 확인한다
    case quit
    /// 사람이 켠 자동 승인을 끝낸다 (누구나 끝낼 수 있다. 켜는 것은 트랙패드 ✓로만)
    case stopAutoApprove
    /// 메뉴에서 고른 시간(분)으로 자동 승인을 켜려 한다. 코어가 확인 패널을 띄우고, 사람이 트랙패드 ✓를 그려야 켜진다 (메뉴 막대 앱만)
    case startAutoApprove(minutes: Int)
    /// 메뉴에서 고른 기다리는 에이전트의 앱으로 간다
    case goToAgent(pid: Int32)
    /// 문자 학습을 시작한다. 그동안 트랙패드로 그린 획은 실행하지 않고 내 글씨 후보로 모은다 (설정 앱만)
    case trainingBegin(id: String)
    /// 학습 상태. 학습 창이 열려 있는 동안 계속 묻는다 (묻지 않으면 코어가 학습을 끝낸다)
    case trainingStatus
    /// 모은 후보 하나를 뺀다
    case trainingRemove(index: Int)
    /// 학습을 끝낸다. save면 받아들인 후보를 내 글씨로 저장한다 (설정 앱만)
    case trainingEnd(save: Bool)
    /// 저장한 내 글씨
    case handwriting
    /// 한 글자의 내 글씨를 모두 지운다 (설정 앱만)
    case handwritingDelete(id: String)
}

public enum IPCResponse: Codable, Sendable {
    case ok
    case error(String)
    case status(CoreStatus)
    case visualizer(VisualizerSnapshot)
    case recording(path: String?)
    case hook(HookReply)
    case pointedContext(PointedContext?)
    case controlState(ControlState)
    case quit(confirmNeeded: Bool)
    /// mcpWaitEvent의 답. 보낼 것이 없으면 nil
    case channelEvent(ChannelEvent?)
    case training(TrainingStatus)
    case handwriting([HandwritingEntry])
}

/// 학습 창에서 그린 획 하나
public struct TrainingSampleInfo: Codable, Sendable, Equatable {
    /// [x, y] mm, y가 위쪽
    public var points: [[Float]]
    /// 받지 않은 까닭. nil이면 받음
    public var problem: TrainingProblem?
    /// 학습하기 전에는 무엇으로 읽혔는지
    public var beforeID: String?
    public var beforeScore: Double?
    public var beforeAccepted: Bool

    public init(points: [[Float]], problem: TrainingProblem?, beforeID: String?, beforeScore: Double?, beforeAccepted: Bool) {
        self.points = points; self.problem = problem
        self.beforeID = beforeID; self.beforeScore = beforeScore; self.beforeAccepted = beforeAccepted
    }

    public var accepted: Bool { problem == nil }
}

public enum TrainingProblem: Codable, Sendable, Equatable {
    case unusable
    case tooSmall
    case straightLine
    case checkShape
    case tooClose(id: String, score: Double)
}

public struct TrainingStatus: Codable, Sendable, Equatable {
    /// 학습 중인 id. nil이면 학습 중이 아니다
    public var id: String?
    public var samples: [TrainingSampleInfo]
    /// 이 글자에 이미 저장한 내 글씨 수
    public var saved: Int
    /// 멈춤이나 승인 패널 때문에 지금은 획을 학습에 쓰지 않으면 그 까닭
    public var paused: String?

    public init(id: String?, samples: [TrainingSampleInfo], saved: Int, paused: String?) {
        self.id = id; self.samples = samples; self.saved = saved; self.paused = paused
    }
}

/// 저장한 내 글씨 (글자 하나)
public struct HandwritingEntry: Codable, Sendable, Equatable {
    public var id: String
    /// 획마다 [x, y] 목록
    public var samples: [[[Float]]]

    public init(id: String, samples: [[[Float]]]) {
        self.id = id; self.samples = samples
    }
}
