// GestureEngine: AppKit 없이 순수 Swift로 된 제스처 판정기.
// 입력은 장치별 TouchFrame, 출력은 GestureEvent와 EventGate에 줄 힌트(GateHints)다.

/// 설정과 기록에 쓰는 장치 열쇠. 연결 방식이 바뀌어도 같은 기기면 같은 값이어야 한다
/// (Magic Trackpad는 MT 장치 ID가 블루투스와 USB에서 다르므로 일련번호를 쓴다).
public struct DeviceID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }
    public var description: String { raw }
    public static let builtin = DeviceID("builtin")
}

public enum DeviceKind: String, Sendable, Codable, CaseIterable {
    case builtinTrackpad, magicTrackpad, magicMouse, otherTrackpad

    public var isTrackpad: Bool { self != .magicMouse }
}

/// MultitouchSupport 접촉 상태
public enum TouchState: Int32, Sendable, Codable {
    case notTracking = 0, startInRange = 1, hoverInRange = 2, makeTouch = 3, touching = 4
    case breakTouch = 5, lingerInRange = 6, outOfRange = 7

    public var isTouching: Bool { self == .makeTouch || self == .touching }
}

public typealias Vec2 = SIMD2<Float>

public struct Contact: Sendable, Equatable {
    public var id: Int32
    public var state: TouchState
    /// 0–1, 원점은 왼쪽 아래 (y는 위로 증가)
    public var position: Vec2
    /// 정규화 좌표의 속도 (초당)
    public var velocity: Vec2
    /// 접촉 면적 지표. 손가락은 대략 0.8–1.5, 손바닥은 그보다 훨씬 크다
    public var size: Float
    /// 타원 장축과 단축 (mm 근사)
    public var majorAxis: Float
    public var minorAxis: Float
    public var angle: Float

    public init(id: Int32, state: TouchState, position: Vec2, velocity: Vec2 = .zero, size: Float = 1,
                majorAxis: Float = 9, minorAxis: Float = 8, angle: Float = 0) {
        self.id = id; self.state = state; self.position = position; self.velocity = velocity
        self.size = size; self.majorAxis = majorAxis; self.minorAxis = minorAxis; self.angle = angle
    }
}

public struct TouchFrame: Sendable {
    public var device: DeviceID
    public var kind: DeviceKind
    /// 초 단위 단조 시각
    public var time: Double
    /// 표면 크기 (mm). 정규화 좌표를 mm로 바꿀 때 쓴다
    public var surfaceMM: Vec2
    public var contacts: [Contact]

    public init(device: DeviceID, kind: DeviceKind, time: Double, surfaceMM: Vec2, contacts: [Contact]) {
        self.device = device; self.kind = kind; self.time = time; self.surfaceMM = surfaceMM; self.contacts = contacts
    }
}

/// 설정 파일의 제스처 열쇠 (예: trackpad.oneFix.tapRight)
public struct GestureID: Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible, Comparable {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }
    public init(stringLiteral value: String) { raw = value }
    public var description: String { raw }
    public static func < (a: GestureID, b: GestureID) -> Bool { a.raw < b.raw }

    public init(from decoder: Decoder) throws { raw = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(raw) }
}

public struct GestureEvent: Sendable {
    public enum Phase: String, Sendable { case fired, began, changed, ended, cancelled }

    public var gesture: GestureID
    public var phase: Phase
    public var device: DeviceID
    public var kind: DeviceKind
    public var time: Double
    /// 그리기 획 (정규화 좌표, 원점 왼쪽 아래). 문자 인식기로 넘긴다
    public var stroke: [Vec2]
    /// 진행 단계의 부가 정보 (예: 창 이동 'move' 또는 'resize')
    public var info: String?
    /// 원시 접촉으로 만든 입력인지. 승인과 재개는 이것이 참일 때만 받는다
    public var fromRawTouch: Bool

    public init(gesture: GestureID, phase: Phase = .fired, device: DeviceID, kind: DeviceKind, time: Double,
                stroke: [Vec2] = [], info: String? = nil, fromRawTouch: Bool = true) {
        self.gesture = gesture; self.phase = phase; self.device = device; self.kind = kind; self.time = time
        self.stroke = stroke; self.info = info; self.fromRawTouch = fromRawTouch
    }
}

/// EventGate가 원자 변수로 읽어 가는 엔진 상태
public struct GateHints: Sendable, Equatable {
    /// 제스처 모양(접촉 둘 이상, 하나가 고정)이라 트랙패드 클릭을 gateHold만큼 붙잡아도 된다
    public var holdClicks = false
    /// 이 시각(초)까지 도착하는 트랙패드 클릭은 제스처의 일부이므로 버린다
    public var consumeClicksUntil: Double = 0
    /// 제스처 자세라 스크롤 이벤트를 버린다
    public var suppressScroll = false
    /// 두 손가락으로 그리는 중이라 시스템 제스처 이벤트(확대, 회전, Mission Control, 데스크톱 쓸어넘기기)도 버린다.
    /// 그리기 인식기만 켠다. 손가락이 셋 이상이면 켜지 않는다 (시스템 제스처의 시작을 버리면 Dock이 제스처 전체를 무시한다)
    public var suppressGestures = false
    /// 누르기로 시작하는 제스처 자세라 물리 클릭을 pressHold만큼 붙잡아도 된다
    public var holdPress = false
    /// 손바닥이 닿아 임시 멈춤 중 (확정 전)
    public var palmProvisional = false

    public init() {}
}
