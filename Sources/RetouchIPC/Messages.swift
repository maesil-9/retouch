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

public struct ApprovalSummary: Codable, Sendable {
    public var id: String
    public var tool: String
    public var agent: String
    public var expires: Date
    public init(id: String, tool: String, agent: String, expires: Date) {
        self.id = id; self.tool = tool; self.agent = agent; self.expires = expires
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

    public init(version: String, pid: Int32, axTrusted: Bool, eventTapActive: Bool, enabled: Bool, pausedUntil: Date?,
                control: ControlState, freeze: FreezeState, devices: [DeviceStatus], recent: RecentGesture?, hookSeen: Date?,
                mcpClients: [String], pendingApproval: ApprovalSummary?, pendingSafetyChanges: [String], configError: String?,
                secureInput: Bool, recording: String?) {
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

    public init(toolName: String, toolInputJSON: String, cwd: String?, sessionID: String?, parentPID: Int32, parentPath: String?) {
        self.toolName = toolName; self.toolInputJSON = toolInputJSON; self.cwd = cwd; self.sessionID = sessionID
        self.parentPID = parentPID; self.parentPath = parentPath
    }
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
    /// Retouch를 끈다. 메뉴 막대 앱만 보낼 수 있고, 에이전트 안전 기능이 켜져 있으면 ✓로 확인한다
    case quit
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
}
