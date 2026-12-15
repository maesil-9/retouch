import Foundation
import GestureEngine
import Testing

/// 손가락 움직임을 글로 적어 프레임을 만든다. 위치는 mm, 원점 왼쪽 아래.
struct Finger {
    var id: Int32
    var down: Double
    var up: Double
    var from: Vec2
    var to: Vec2? = nil
    /// 움직이는 구간 (down 기준 초). nil이면 접촉 내내 고르게
    var move: ClosedRange<Double>? = nil
    var size: Float = 0.9
    var major: Float = 9

    func pos(_ t: Double) -> Vec2 {
        guard let to else { return from }
        let r = move ?? 0...(up - down)
        let k = Float(max(0, min(1, (t - down - r.lowerBound) / max(0.001, r.upperBound - r.lowerBound))))
        return from + (to - from) * k
    }
}

func frames(_ fingers: [Finger], kind: DeviceKind = .builtinTrackpad, surface: Vec2 = Vec2(160, 100),
            dt: Double = 0.008, until: Double? = nil, device: DeviceID = .builtin) -> [TouchFrame] {
    let end = until ?? ((fingers.map(\.up).max() ?? 0) + 0.3)
    var out: [TouchFrame] = []
    var t = 0.0
    while t <= end {
        var cs: [Contact] = []
        for f in fingers where t >= f.down && t < f.up {
            let first = t - f.down < dt
            cs.append(Contact(id: f.id, state: first ? .makeTouch : .touching, position: f.pos(t) / surface,
                              size: f.size, majorAxis: f.major, minorAxis: 8))
        }
        out.append(TouchFrame(device: device, kind: kind, time: 100 + t, surfaceMM: surface, contacts: cs))
        t += dt
    }
    return out
}

func run(_ fs: [TouchFrame], enabled: Set<GestureID>? = nil, configure: (inout EngineContext) -> Void = { _ in })
    -> (fired: [GestureID], events: [GestureEvent], hints: [GateHints]) {
    var c = EngineContext()
    c.enabled = enabled ?? Set(GestureCatalog.all.map(\.id))
    configure(&c)
    let e = GestureEngine(context: c)
    var fired: [GestureID] = [], events: [GestureEvent] = [], hints: [GateHints] = []
    for f in fs {
        let o = e.process(f)
        events += o.events
        fired += o.events.filter { $0.phase == .fired }.map(\.gesture)
        hints.append(o.hints)
    }
    return (fired, events, hints)
}

// MARK: 트랙패드

struct TrackpadTests {
    @Test func oneFixTapRightAndLeft() {
        let fix = Finger(id: 1, down: 0, up: 1.6, from: Vec2(60, 50))
        let right = Finger(id: 2, down: 0.3, up: 0.4, from: Vec2(82, 52))
        let left = Finger(id: 3, down: 0.9, up: 1.0, from: Vec2(38, 50))
        let r = run(frames([fix, right, left]))
        #expect(r.fired == [GestureIDs.oneFixTapRight, GestureIDs.oneFixTapLeft])
        // 탭 손가락이 닿아 있는 동안 클릭을 잠시 붙잡으라는 힌트가 나온다
        #expect(r.hints.contains { $0.holdClicks })
    }

    @Test func oneFixTapRepeatsWithSameRestFinger() {
        var fs = [Finger(id: 1, down: 0, up: 3, from: Vec2(60, 50))]
        for i in 0..<5 { fs.append(Finger(id: Int32(10 + i), down: 0.3 + Double(i) * 0.5, up: 0.39 + Double(i) * 0.5, from: Vec2(84, 50))) }
        #expect(run(frames(fs)).fired == Array(repeating: GestureIDs.oneFixTapRight, count: 5))
    }

    @Test func noTapWhenRestFingerNotStill() {
        // 둘 다 함께 닿은 두 손가락 탭 (오른쪽 클릭)은 다음 탭이 아니다
        let a = Finger(id: 1, down: 0.1, up: 0.2, from: Vec2(60, 50))
        let b = Finger(id: 2, down: 0.1, up: 0.2, from: Vec2(82, 50))
        #expect(run(frames([a, b])).fired.isEmpty)
        // 올려 둔 손가락이 움직이는 중이면 (스크롤 등) 탭으로 보지 않는다
        let moving = Finger(id: 3, down: 0, up: 1, from: Vec2(40, 50), to: Vec2(90, 50))
        let tap = Finger(id: 4, down: 0.4, up: 0.48, from: Vec2(110, 50))
        #expect(run(frames([moving, tap])).fired.isEmpty)
    }

    @Test func longPressIsNotTap() {
        let fix = Finger(id: 1, down: 0, up: 1.2, from: Vec2(60, 50))
        let slow = Finger(id: 2, down: 0.3, up: 0.7, from: Vec2(82, 50))
        #expect(run(frames([fix, slow])).fired.isEmpty)
    }

    @Test func threeFingerTapTogether() {
        let fs = [Finger(id: 1, down: 0.1, up: 0.2, from: Vec2(50, 50)),
                  Finger(id: 2, down: 0.11, up: 0.21, from: Vec2(70, 55)),
                  Finger(id: 3, down: 0.12, up: 0.2, from: Vec2(90, 52))]
        #expect(run(frames(fs)).fired == [GestureIDs.threeFingerTap])
    }

    @Test func indexFixSlideTwoDownAndUp() {
        let fix = Finger(id: 1, down: 0, up: 0.8, from: Vec2(50, 50))
        let a = Finger(id: 2, down: 0.3, up: 0.6, from: Vec2(75, 65), to: Vec2(75, 40))
        let b = Finger(id: 3, down: 0.3, up: 0.6, from: Vec2(95, 63), to: Vec2(95, 38))
        #expect(run(frames([fix, a, b])).fired == [GestureIDs.indexFixSlide2Down])
        let a2 = Finger(id: 2, down: 0.3, up: 0.6, from: Vec2(75, 40), to: Vec2(75, 65))
        let b2 = Finger(id: 3, down: 0.3, up: 0.6, from: Vec2(95, 38), to: Vec2(95, 63))
        #expect(run(frames([fix, a2, b2])).fired == [GestureIDs.indexFixSlide2Up])
    }

    @Test func twoFixDoubleTap() {
        let a = Finger(id: 1, down: 0, up: 1.2, from: Vec2(50, 50))
        let b = Finger(id: 2, down: 0, up: 1.2, from: Vec2(70, 52))
        let t1 = Finger(id: 3, down: 0.4, up: 0.47, from: Vec2(92, 50))
        let t2 = Finger(id: 4, down: 0.6, up: 0.67, from: Vec2(92, 50))
        let r = run(frames([a, b, t1, t2]))
        #expect(r.fired == [GestureIDs.twoFixDoubleTap])
    }

    @Test func fourFingerRollBothDirections() {
        let xs: [Float] = [40, 65, 90, 115]
        let ltr = xs.enumerated().map { i, x in Finger(id: Int32(i + 1), down: 0.1 + Double(i) * 0.04, up: 0.3 + Double(i) * 0.03, from: Vec2(x, 50)) }
        #expect(run(frames(ltr)).fired == [GestureIDs.fourTapLeftToRight])
        let rtl = xs.reversed().enumerated().map { i, x in Finger(id: Int32(i + 1), down: 0.1 + Double(i) * 0.04, up: 0.3 + Double(i) * 0.03, from: Vec2(x, 50)) }
        #expect(run(frames(rtl)).fired == [GestureIDs.fourTapRightToLeft])
    }

    @Test func fourFingerTapTogether() {
        let fs = [40, 65, 90, 115].enumerated().map { i, x in Finger(id: Int32(i + 1), down: 0.1, up: 0.2, from: Vec2(Float(x), 50)) }
        #expect(run(frames(fs)).fired == [GestureIDs.fourFingerTap])
    }

    @Test func indexFixMiddleSlideDown() {
        let fix = Finger(id: 1, down: 0, up: 0.9, from: Vec2(50, 50))
        let mid = Finger(id: 2, down: 0.3, up: 0.7, from: Vec2(72, 70), to: Vec2(72, 45))
        #expect(run(frames([fix, mid])).fired == [GestureIDs.indexFixMiddleSlideDown])
    }

    @Test func disabledGestureDoesNotFireOrConsumeClicks() {
        let fix = Finger(id: 1, down: 0, up: 1, from: Vec2(60, 50))
        let tap = Finger(id: 2, down: 0.3, up: 0.4, from: Vec2(82, 50))
        let r = run(frames([fix, tap]), enabled: [])
        #expect(r.fired.isEmpty)
        #expect(r.hints.allSatisfy { $0.consumeClicksUntil == 0 })
    }

    @Test func firedGestureConsumesClicksBriefly() {
        let fix = Finger(id: 1, down: 0, up: 1, from: Vec2(60, 50))
        let tap = Finger(id: 2, down: 0.3, up: 0.4, from: Vec2(82, 50))
        let r = run(frames([fix, tap]))
        let until = r.hints.map(\.consumeClicksUntil).max() ?? 0
        #expect(until > 100.4 && until < 100.4 + 0.1)
    }
}

// MARK: 에이전트 제스처

struct AgentGestureTests {
    @Test func threeAndFourFingerHold() {
        let three = [50, 70, 90].enumerated().map { i, x in Finger(id: Int32(i + 1), down: 0.1, up: 1.5, from: Vec2(Float(x), 50)) }
        let r = run(frames(three))
        #expect(r.fired == [GestureIDs.threeHold])
        #expect(r.hints.contains { $0.holdClicks })
        let four = [40, 60, 80, 100].enumerated().map { i, x in Finger(id: Int32(i + 1), down: 0.1, up: 1.0, from: Vec2(Float(x), 50)) }
        #expect(run(frames(four)).fired == [GestureIDs.fourHold])
    }

    @Test func threeFingerHoldTakesLongerThanFour() {
        // 세 손가락은 1.2초, 네 손가락은 0.5초를 눌러야 한다. 1초 누르면 네 손가락만 나온다
        let three = [50, 70, 90].enumerated().map { i, x in Finger(id: Int32(i + 1), down: 0.1, up: 1.1, from: Vec2(Float(x), 50)) }
        #expect(run(frames(three)).fired.isEmpty)
        let four = [40, 60, 80, 100].enumerated().map { i, x in Finger(id: Int32(i + 1), down: 0.1, up: 1.1, from: Vec2(Float(x), 50)) }
        #expect(run(frames(four)).fired == [GestureIDs.fourHold])
        #expect(Params().pointHold == 1.2 && Params().holdMin == 0.5)
    }

    @Test func threeFingerHoldNeedsStillFingers() {
        // 세 손가락 드래그나 쓸기는 지켜보기나 '이거'가 아니다
        let drag = [50, 70, 90].enumerated().map { i, x in
            Finger(id: Int32(i + 1), down: 0.1, up: 1.0, from: Vec2(Float(x), 30), to: Vec2(Float(x), 70)) }
        #expect(run(frames(drag)).fired.isEmpty)
    }

    @Test func palmFreezesOnMagicTrackpad() {
        let palm = Finger(id: 1, down: 0.1, up: 0.8, from: Vec2(80, 50), size: 3.5, major: 30)
        let r = run(frames([palm], kind: .magicTrackpad))
        #expect(r.fired == [GestureIDs.palm])
        #expect(r.events.first?.phase == .began)
        #expect(r.hints.contains { $0.palmProvisional })
    }

    // 내장 트랙패드: 손가락까지 편 손 전체로 덮어야 멈춘다

    /// 손바닥 아랫부분과 펴서 얹은 세 손가락
    static func wholeHand(down: Double = 0.1, up: Double) -> [Finger] {
        [Finger(id: 1, down: down, up: up, from: Vec2(75, 25), size: 3.5, major: 30),
         Finger(id: 2, down: down, up: up, from: Vec2(55, 78)),
         Finger(id: 3, down: down, up: up, from: Vec2(75, 85)),
         Finger(id: 4, down: down, up: up, from: Vec2(95, 80))]
    }

    @Test func builtinWholeHandFreezes() throws {
        let r = run(frames(Self.wholeHand(up: 1.0)))
        #expect(r.fired == [GestureIDs.palm])
        #expect(r.hints.contains { $0.palmProvisional })
        // 손바닥으로 확인되고(50ms) palmCoverBuiltin(0.5초)이 지나야 확정된다
        let fired = try #require(r.events.first { $0.phase == .fired })
        #expect(fired.time >= 100 + 0.1 + 0.05 + Params().palmCoverBuiltin - 0.01)
    }

    @Test func builtinWholeHandTooShortDoesNotFreeze() {
        let r = run(frames(Self.wholeHand(up: 0.55)))
        #expect(!r.fired.contains(GestureIDs.palm))
        #expect(r.events.contains { $0.gesture == GestureIDs.palm && $0.phase == .cancelled })
    }

    @Test func builtinSinglePalmDoesNotFreeze() {
        // 타이핑하며 트랙패드에 얹힌 손바닥. 클릭도 버리지 않는다
        let palm = Finger(id: 1, down: 0.1, up: 2.0, from: Vec2(80, 60), size: 3.5, major: 30)
        let r = run(frames([palm]))
        #expect(r.fired.isEmpty)
        #expect(!r.hints.contains { $0.palmProvisional })
    }

    @Test func builtinTypingPalmsOnBothSidesDoNotFreeze() {
        // 양쪽 끝에 얹은 두 손바닥과 엄지 둘: 접촉은 넷이지만 한 손 폭을 넘는다
        let fs = [Finger(id: 1, down: 0.1, up: 2.0, from: Vec2(10, 75), size: 3.5, major: 30),
                  Finger(id: 2, down: 0.1, up: 2.0, from: Vec2(150, 75), size: 3.5, major: 30),
                  Finger(id: 3, down: 0.2, up: 2.0, from: Vec2(60, 92)),
                  Finger(id: 4, down: 0.2, up: 2.0, from: Vec2(100, 92))]
        let r = run(frames(fs))
        #expect(!r.fired.contains(GestureIDs.palm))
        #expect(!r.hints.contains { $0.palmProvisional })
    }

    @Test func builtinRestingHandDoesNotFreeze() {
        // 손바닥 아랫부분과 두 손가락을 얹어 둔 채 쉬는 손
        let fs = [Finger(id: 1, down: 0.1, up: 2.0, from: Vec2(75, 25), size: 3.5, major: 30),
                  Finger(id: 2, down: 0.1, up: 2.0, from: Vec2(65, 70)),
                  Finger(id: 3, down: 0.1, up: 2.0, from: Vec2(85, 72))]
        #expect(!run(frames(fs)).fired.contains(GestureIDs.palm))
    }

    @Test func builtinPalmWithMovingFingersDoesNotFreeze() {
        // 손바닥을 얹은 채 세 손가락으로 끄는 중
        let fs = [Finger(id: 1, down: 0.1, up: 1.6, from: Vec2(75, 20), size: 3.5, major: 30)]
            + [55, 75, 95].enumerated().map { i, x in
                Finger(id: Int32(i + 2), down: 0.1, up: 1.6, from: Vec2(Float(x), 45), to: Vec2(Float(x), 90)) }
        #expect(!run(frames(fs)).fired.contains(GestureIDs.palm))
    }

    @Test func builtinFourFingersWithThumbOnEdgeIsNotPalm() {
        // 아래 가장자리에 엄지 밑동을 얹고 네 손가락을 길게 누르기
        let fs = [Finger(id: 1, down: 0.1, up: 1.2, from: Vec2(80, 6), size: 3.5, major: 30)]
            + [50, 70, 90, 110].enumerated().map { i, x in Finger(id: Int32(i + 2), down: 0.15, up: 1.2, from: Vec2(Float(x), 60)) }
        #expect(!run(frames(fs)).fired.contains(GestureIDs.palm))
    }

    @Test func briefPalmLikeSpikeIsNotPalm() {
        // 두 손가락이 붙는 순간 장축이 몇 프레임 튄다 (M0 녹화)
        let a = Finger(id: 1, down: 0.1, up: 1.0, from: Vec2(80, 50))
        var fs = frames([a])
        for i in fs.indices where (20...22).contains(i) {
            fs[i].contacts[0].majorAxis = 26
        }
        let r = run(fs)
        #expect(r.fired.isEmpty)
        #expect(!r.events.contains { $0.gesture == GestureIDs.palm })
    }

    @Test func palmAtBuiltinBottomEdgeIgnored() {
        let palm = Finger(id: 1, down: 0.1, up: 0.8, from: Vec2(80, 6), size: 3.5, major: 30)
        #expect(run(frames([palm])).fired.isEmpty)
    }

    @Test func fiveContactsFreeze() {
        let fs = [30, 50, 70, 90, 110].enumerated().map { i, x in Finger(id: Int32(i + 1), down: 0.1, up: 0.8, from: Vec2(Float(x), 50)) }
        #expect(run(frames(fs)).fired.contains(GestureIDs.palm))
    }

    @Test func palmCanBeTurnedOff() {
        let palm = Finger(id: 1, down: 0.1, up: 0.8, from: Vec2(80, 50), size: 3.5, major: 30)
        #expect(run(frames([palm]), configure: { $0.palmFreezeEnabled = false }).fired.isEmpty)
    }
}

// MARK: 그리기

struct DrawingTests {
    @Test func spreadTwoFingersDrawStroke() {
        let a = Finger(id: 1, down: 0.1, up: 0.9, from: Vec2(40, 70), to: Vec2(40, 30), move: 0.1...0.7)
        let b = Finger(id: 2, down: 0.1, up: 0.9, from: Vec2(75, 70), to: Vec2(75, 30), move: 0.1...0.7)
        let r = run(frames([a, b]), enabled: [])
        let phases = r.events.filter { $0.gesture == GestureIDs.drawStroke }.map(\.phase)
        #expect(phases.first == .began)
        #expect(phases.last == .ended)
        let began = r.events.first { $0.phase == .began }!
        let changes = r.events.filter { $0.phase == .changed }.flatMap(\.stroke)
        let stroke = began.stroke + changes
        #expect(stroke.count > 20)
        // 중점이 위에서 아래로 40mm
        #expect(abs((stroke.first!.y - stroke.last!.y) - 40) < 2)
        #expect(r.hints.contains { $0.suppressScroll })
        #expect(r.hints.contains { $0.suppressGestures })
    }

    @Test func ordinaryTwoFingerScrollIsNotDrawing() {
        // 붙인 두 손가락 (간격 18mm)
        let a = Finger(id: 1, down: 0.1, up: 0.9, from: Vec2(60, 70), to: Vec2(60, 30))
        let b = Finger(id: 2, down: 0.1, up: 0.9, from: Vec2(78, 70), to: Vec2(78, 30))
        #expect(!run(frames([a, b])).events.contains { $0.gesture == GestureIDs.drawStroke })
    }

    @Test func pinchCancelsDrawing() {
        let a = Finger(id: 1, down: 0.1, up: 0.9, from: Vec2(40, 50), to: Vec2(70, 50))
        let b = Finger(id: 2, down: 0.1, up: 0.9, from: Vec2(110, 50), to: Vec2(80, 50))
        let ev = run(frames([a, b])).events.filter { $0.gesture == GestureIDs.drawStroke }
        #expect(!ev.contains { $0.phase == .ended })
    }

    @Test func drawingCanBeTurnedOff() {
        let a = Finger(id: 1, down: 0.1, up: 0.9, from: Vec2(40, 70), to: Vec2(40, 30))
        let b = Finger(id: 2, down: 0.1, up: 0.9, from: Vec2(75, 70), to: Vec2(75, 30))
        #expect(run(frames([a, b]), configure: { $0.drawingEnabled = false }).events.isEmpty)
    }
}

// MARK: Magic Mouse

struct MouseTests {
    let s = Vec2(50, 90)

    @Test func middleFixIndexTap() {
        let middle = Finger(id: 1, down: 0, up: 1, from: Vec2(32, 60))
        let near = Finger(id: 2, down: 0.3, up: 0.38, from: Vec2(20, 60))
        let r = run(frames([middle, near], kind: .magicMouse, surface: s))
        #expect(r.fired == [GestureIDs.mouseMiddleFixTapNear])
        let indexFix = Finger(id: 1, down: 0, up: 1, from: Vec2(18, 60))
        let midTap = Finger(id: 2, down: 0.3, up: 0.38, from: Vec2(32, 60))
        #expect(run(frames([indexFix, midTap], kind: .magicMouse, surface: s)).fired == [GestureIDs.mouseIndexFixMiddleTap])
    }

    @Test func threeSlideUp() {
        let fs = [12, 25, 38].enumerated().map { i, x in
            Finger(id: Int32(i + 1), down: 0.1, up: 0.5, from: Vec2(Float(x), 30), to: Vec2(Float(x), 55)) }
        #expect(run(frames(fs, kind: .magicMouse, surface: s)).fired == [GestureIDs.mouseThreeSlideUp])
    }

    @Test func trackpadGesturesDoNotRunOnMouse() {
        let palm = Finger(id: 1, down: 0.1, up: 0.8, from: Vec2(25, 50), size: 3.5, major: 30)
        #expect(!run(frames([palm], kind: .magicMouse, surface: s)).fired.contains(GestureIDs.palm))
    }
}

// MARK: 매개변수

struct ParamsTests {
    @Test func sensitivityScalesButNotSafety() {
        let p = Params()
        let easy = p.scaled(by: 2)
        #expect(easy.tapMax > p.tapMax)
        #expect(easy.slideMin < p.slideMin)
        #expect(easy.palmCover == p.palmCover)
        #expect(easy.palmCoverBuiltin == p.palmCoverBuiltin)
        #expect(easy.palmContactsBuiltin == p.palmContactsBuiltin)
        #expect(p.scaled(by: 10) == p.scaled(by: 2))
    }

    @Test func partialParamsDecodeKeepsDefaults() throws {
        let json = #"{"tapMax": 0.25}"#.data(using: .utf8)!
        let p = try JSONDecoder().decode(Params.self, from: json)
        #expect(p.tapMax == 0.25)
        #expect(p.fixStill == Params().fixStill)
    }

    @Test func frameGapResetsState() {
        // 손가락을 올린 채 절전에 들어갔다 깨어나면 (프레임이 1초 넘게 끊김) 예전 고정 상태를 쓰지 않는다
        let fix = Finger(id: 1, down: 0, up: 0.3, from: Vec2(60, 50))
        var fs = frames([fix], until: 0.25)
        let later = frames([Finger(id: 2, down: 0, up: 0.1, from: Vec2(82, 50))], until: 0.2).map {
            TouchFrame(device: $0.device, kind: $0.kind, time: $0.time + 5, surfaceMM: $0.surfaceMM, contacts: $0.contacts)
        }
        fs += later
        #expect(run(fs).fired.isEmpty)
    }
}

// MARK: EventGate에 넘기는 힌트

struct HintTests {
    @Test func noClickHoldWithoutTapToClick() {
        // '탭하여 클릭하기'가 꺼져 있으면 탭으로 생기는 클릭이 없으니 물리 클릭을 늦추지 않는다
        let fix = Finger(id: 1, down: 0, up: 1.0, from: Vec2(60, 50))
        let right = Finger(id: 2, down: 0.3, up: 0.4, from: Vec2(82, 52))
        let r = run(frames([fix, right])) { $0.tapToClick = false }
        #expect(r.fired == [GestureIDs.oneFixTapRight])
        #expect(!r.hints.contains { $0.holdClicks })
    }

    @Test func silentDeviceHintsExpire() {
        // Magic Trackpad에 손바닥을 얹은 채 연결이 끊기고, 내장 트랙패드로 계속 쓴다
        let mtp = DeviceID("trackpad-test")
        let palm = frames([Finger(id: 1, down: 0, up: 5, from: Vec2(60, 30), size: 3.5, major: 24)], kind: .magicTrackpad,
                          until: 0.2, device: mtp)
        let builtin = frames([Finger(id: 7, down: 0, up: 0.3, from: Vec2(80, 50))], until: 0.6)
            .map { TouchFrame(device: $0.device, kind: $0.kind, time: $0.time + 0.5, surfaceMM: $0.surfaceMM, contacts: $0.contacts) }
        var c = EngineContext()
        c.enabled = Set(GestureCatalog.all.map(\.id))
        let e = GestureEngine(context: c)
        var last = GateHints()
        for f in palm { last = e.process(f).hints }
        #expect(last.palmProvisional)
        for f in builtin { last = e.process(f).hints }
        #expect(!last.palmProvisional)
    }

    @Test func magicMouseOrdinaryClickIsNotHeld() {
        // 중지를 올려 둔 채 왼쪽을 누르는 평범한 클릭
        let index = Finger(id: 1, down: 0, up: 1, from: Vec2(8, 40))
        let middle = Finger(id: 2, down: 0, up: 1, from: Vec2(30, 40))
        let r = run(frames([index, middle], kind: .magicMouse, surface: Vec2(40, 80), device: DeviceID("mouse-test")))
        #expect(!r.hints.contains { $0.holdPress })
    }
}

/// 꺼 둔 제스처의 인식기는 클릭, 스크롤, 시스템 제스처를 막지 않는다 (1.0.1)
struct OffGestureHintTests {
    /// 검지를 둔 채 두 손가락을 위로 민다 (세 손가락)
    static var indexFixSlide: [TouchFrame] {
        let index = Finger(id: 1, down: 0, up: 0.8, from: Vec2(50, 50))
        let a = Finger(id: 2, down: 0.15, up: 0.8, from: Vec2(70, 40), to: Vec2(70, 75), move: 0.05...0.4)
        let b = Finger(id: 3, down: 0.15, up: 0.8, from: Vec2(90, 40), to: Vec2(90, 75), move: 0.05...0.4)
        return frames([index, a, b])
    }

    @Test func threeFingerPostureSuppressesScrollOnly() {
        let r = run(Self.indexFixSlide)
        #expect(r.hints.contains { $0.suppressScroll })
        #expect(!r.hints.contains { $0.suppressGestures })
    }

    @Test func offGestureLeavesNoHints() {
        // 그 제스처를 꺼 두거나 메뉴에서 제스처 켜기를 끄면 (켜진 제스처 없음) 아무것도 막지 않는다
        let off = Set(GestureCatalog.all.map(\.id)).subtracting([GestureIDs.indexFixSlide2Up, GestureIDs.indexFixSlide2Down])
        #expect(!run(Self.indexFixSlide, enabled: off).hints.contains { $0.suppressScroll })
        #expect(!run(Self.indexFixSlide, enabled: []).hints.contains { $0.suppressScroll })
    }
}

struct DrawingPostureTests {
    @Test func restingSpreadFingersDoNotSuppressScroll() {
        // 4cm 떨어진 두 손가락을 가만히 올려 둔다 (12월 14일 평소 사용 녹화)
        let a = Finger(id: 1, down: 0, up: 1.5, from: Vec2(76, 46))
        let b = Finger(id: 2, down: 0.01, up: 1.5, from: Vec2(115, 41))
        #expect(!run(frames([a, b])).hints.contains { $0.suppressScroll })
    }

    @Test func movingTogetherSuppressesScroll() {
        let a = Finger(id: 1, down: 0, up: 0.6, from: Vec2(50, 40), to: Vec2(50, 70), move: 0.1...0.5)
        let b = Finger(id: 2, down: 0.01, up: 0.6, from: Vec2(85, 40), to: Vec2(85, 70), move: 0.09...0.49)
        let r = run(frames([a, b]))
        #expect(r.hints.contains { $0.suppressScroll })
        // 움직이기 전에는 막지 않는다
        #expect(!r.hints.prefix(10).contains { $0.suppressScroll })
    }
}
