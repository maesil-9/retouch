/// 엔진이 인식기에 넘기는 그때그때의 상황
public struct EngineContext: Sendable {
    public var params = Params()
    /// 켜진 제스처. 비어 있으면 아무것도 내보내지 않는다
    public var enabled: Set<GestureID> = []
    /// 승인 패널이 떠 있음 (✓와 비슷한 획의 원래 동작을 꺼 둔다)
    public var approvalVisible = false
    /// 물리 버튼이 눌려 있음 (누르기로 시작하는 제스처)
    public var mouseButtonDown = false
    /// 그리기 자세 인식을 켤지 (문자 인식이나 에이전트 획이 하나라도 켜져 있으면 참)
    public var drawingEnabled = true
    /// 손바닥 멈춤을 쓸지
    public var palmFreezeEnabled = true
    /// 시스템의 '탭하여 클릭하기'. 꺼져 있으면 탭으로 생기는 클릭이 없으므로 클릭을 붙잡지 않는다
    /// (물리 클릭을 늦추지 않으려는 것. 누르기 제스처는 holdPress로 따로 붙잡는다)
    public var tapToClick = true

    public init() {}
    public func isOn(_ g: GestureID) -> Bool { enabled.contains(g) }
}

public struct Fire: Sendable {
    public var gesture: GestureID
    public var phase: GestureEvent.Phase = .fired
    /// 이 제스처가 쓴 접촉. 다른 인식기는 더 이상 보지 않는다
    public var consumes: [Int32] = []
    /// 이 터치 구간의 트랙패드 클릭은 버린다
    public var consumeClicks = true
    public var stroke: [Vec2] = []
    public var info: String?

    public init(_ gesture: GestureID, phase: GestureEvent.Phase = .fired, consumes: [Int32] = [], consumeClicks: Bool = true,
                stroke: [Vec2] = [], info: String? = nil) {
        self.gesture = gesture; self.phase = phase; self.consumes = consumes; self.consumeClicks = consumeClicks
        self.stroke = stroke; self.info = info
    }
}

public struct RecognizerOutput: Sendable {
    public var fires: [Fire] = []
    public var holdClicks = false
    public var suppressScroll = false
    /// 그리기 인식기만 쓴다 (GateHints.suppressGestures)
    public var suppressGestures = false
    public var holdPress = false
    public var palmProvisional = false
    public init() {}
}

public protocol Recognizer: AnyObject {
    /// 이 인식기가 낼 수 있는 제스처
    var gestures: [GestureID] { get }
    /// 같은 프레임에 여럿이 확정되면 큰 쪽을 남긴다
    var priority: Int { get }
    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput
    func reset()
}

public struct EngineOutput: Sendable {
    public var events: [GestureEvent] = []
    public var hints = GateHints()
}

/// 장치마다 추적기와 인식기 묶음을 두고, 프레임을 받아 제스처와 EventGate 힌트를 낸다.
/// 스레드 안전하지 않다. 엔진 큐 하나에서만 부른다.
public final class GestureEngine {
    public var context: EngineContext

    private final class DeviceState {
        var tracker = Tracker()
        let recognizers: [Recognizer]
        var hints = GateHints()
        var lastTime: Double = 0
        init(kind: DeviceKind) {
            recognizers = kind == .magicMouse ? MouseRecognizers.make() : TrackpadRecognizers.make()
        }
    }

    private var devices: [DeviceID: DeviceState] = [:]
    private var consumeUntil: Double = 0

    public init(context: EngineContext = EngineContext()) {
        self.context = context
    }

    /// 모든 인식기가 낼 수 있는 제스처
    public static func allGestures(for kind: DeviceKind) -> [GestureID] {
        let rs = kind == .magicMouse ? MouseRecognizers.make() : TrackpadRecognizers.make()
        return rs.flatMap(\.gestures)
    }

    public func reset(device: DeviceID) {
        devices[device] = nil
    }

    /// 장치에서 지금 따라가는 접촉 (시각화 창용)
    public func tracked(_ device: DeviceID) -> [TrackedContact] {
        guard let s = devices[device] else { return [] }
        return s.tracker.contacts.values.sorted { $0.posMM.x < $1.posMM.x }
    }

    public func resetAll() {
        devices.removeAll()
        consumeUntil = 0
    }

    /// 이보다 오래 프레임이 없는 장치의 힌트는 버린다 (연결이 끊긴 장치의 힌트가 남지 않게)
    public static let hintStale: Double = 0.25

    /// 모든 장치의 힌트를 합친 값
    public var mergedHints: GateHints {
        var h = GateHints()
        let latest = devices.values.map(\.lastTime).max() ?? 0
        for d in devices.values where latest - d.lastTime <= Self.hintStale {
            h.holdClicks = h.holdClicks || d.hints.holdClicks
            h.suppressScroll = h.suppressScroll || d.hints.suppressScroll
            h.suppressGestures = h.suppressGestures || d.hints.suppressGestures
            h.holdPress = h.holdPress || d.hints.holdPress
            h.palmProvisional = h.palmProvisional || d.hints.palmProvisional
        }
        h.consumeClicksUntil = consumeUntil
        return h
    }

    public func process(_ frame: TouchFrame) -> EngineOutput {
        let state: DeviceState
        if let s = devices[frame.device] {
            state = s
        } else {
            state = DeviceState(kind: frame.kind)
            devices[frame.device] = state
        }
        // 프레임이 오래 끊겼다가 다시 오면 (절전, 재연결) 이전 상태를 버린다
        if state.lastTime > 0 && frame.time - state.lastTime > 1.0 {
            state.tracker.reset()
            state.recognizers.forEach { $0.reset() }
        }
        state.lastTime = frame.time

        let p = context.params
        let tf = state.tracker.update(frame, p)
        var out = EngineOutput()
        var fires: [(Int, Fire)] = []
        var hints = GateHints()

        for r in state.recognizers {
            let o = r.consume(tf, context)
            // 켜진 제스처가 없는 인식기는 아무것도 막지 않는다. 꺼 둔 제스처나 메뉴의 제스처 켜기 끄기가
            // 클릭, 스크롤, 시스템 제스처를 막지 않게 (1.0.1)
            if r.gestures.contains(where: { context.isOn($0) || Self.alwaysOn.contains($0) }) {
                hints.holdClicks = hints.holdClicks || o.holdClicks
                hints.suppressScroll = hints.suppressScroll || o.suppressScroll
                hints.suppressGestures = hints.suppressGestures || o.suppressGestures
                hints.holdPress = hints.holdPress || o.holdPress
                hints.palmProvisional = hints.palmProvisional || o.palmProvisional
            }
            for f in o.fires where context.isOn(f.gesture) || Self.alwaysOn.contains(f.gesture) {
                fires.append((r.priority, f))
            }
        }

        // 기본 규칙: 접촉이 둘 이상이고 하나가 fixStill 이상 멈춰 있으면 클릭을 잠시 붙잡아도 된다
        if frame.kind.isTrackpad && tf.fingers.count >= 2 && tf.fingers.contains(where: { $0.isFixed(at: tf.time, p) }) {
            hints.holdClicks = true
        }
        if frame.kind.isTrackpad && !context.tapToClick { hints.holdClicks = false }

        // 중재: 확정(fired)이 여럿이면 우선순위가 가장 높은 하나만 남긴다. 진행 단계 이벤트는 그대로 둔다.
        let fired = fires.filter { $0.1.phase == .fired }
        let best = fired.max { $0.0 < $1.0 }
        for (_, f) in fires where f.phase != .fired || f.gesture == best?.1.gesture {
            out.events.append(GestureEvent(gesture: f.gesture, phase: f.phase, device: frame.device, kind: frame.kind,
                                           time: frame.time, stroke: f.stroke, info: f.info, fromRawTouch: true))
            if !f.consumes.isEmpty { state.tracker.markConsumed(f.consumes) }
            if f.consumeClicks && f.phase != .cancelled { consumeUntil = max(consumeUntil, frame.time + p.gateHold) }
        }

        state.hints = hints
        out.hints = mergedHints
        return out
    }

    /// 설정과 무관하게 엔진이 늘 내보내는 진행 이벤트 (그리기 획은 문자 인식기가 켜짐 여부를 따진다)
    static let alwaysOn: Set<GestureID> = [GestureIDs.drawStroke]
}
