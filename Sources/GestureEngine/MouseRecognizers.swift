/// Magic Mouse 인식기. 마우스 윗면은 좁으므로 거리 기준을 트랙패드의 60%로 줄인다.
/// 오른손 기준으로 검지가 왼쪽, 중지가 오른쪽이다. 아직 실기기 녹화로 맞추지 않았다.
public enum MouseRecognizers {
    public static func make() -> [Recognizer] {
        [MouseFixTap(), MouseFixClick(), MouseFixSlide(), MouseTwoFingerMove(), MouseThreeSlide(), MouseSpaceSlide(),
         MouseThumbMove()]
    }

    static let scale: Float = 0.6
}

/// 고정 손가락과 움직이는 손가락의 역할 (x 순서로 정한다)
private func twoRoles(_ f: TrackedFrame) -> (left: TrackedContact, right: TrackedContact)? {
    guard f.fingers.count == 2 else { return nil }
    return (f.fingers[0], f.fingers[1])
}

// MARK: 다음 탭, 이전 탭, 커서 위 탭 선택

final class MouseFixTap: Recognizer {
    let gestures = [GestureIDs.mouseMiddleFixTapNear, GestureIDs.mouseMiddleFixTapFar, GestureIDs.mouseIndexFixMiddleTap]
    let priority = 20

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        for l in f.lifted where !l.contact.consumed && l.isTap(p) && l.contact.maxConcurrent == 2 && !ctx.mouseButtonDown {
            guard let (fid, wasFixed) = l.contact.companionsAtBegin.first, wasFixed, l.contact.companionsAtBegin.count == 1,
                  let fix = f.finger(fid), fix.stillSince <= l.contact.began, f.fingers.count == 1 else { continue }
            let dx = l.contact.startMM.x - fix.posMM.x
            if dx < 0 {
                // 중지 고정, 검지 탭: 가까우면 다음 탭, 멀면 이전 탭
                let far = abs(dx) > max(14, f.surfaceMM.x * 0.35)
                out.fires.append(Fire(far ? GestureIDs.mouseMiddleFixTapFar : GestureIDs.mouseMiddleFixTapNear, consumes: [l.contact.id]))
            } else {
                out.fires.append(Fire(GestureIDs.mouseIndexFixMiddleTap, consumes: [l.contact.id]))
            }
        }
        return out
    }

    func reset() {}
}

// MARK: 링크를 새 탭에서 (중지 고정, 검지로 가운데 클릭)

final class MouseFixClick: Recognizer {
    let gestures = [GestureIDs.mouseMiddleFixClick]
    let priority = 30
    private var firedForPress = false

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard ctx.isOn(GestureIDs.mouseMiddleFixClick) else { return out }
        if !ctx.mouseButtonDown { firedForPress = false }
        guard let (index, middle) = twoRoles(f) else { return out }
        // 검지가 가운데에 있을 때만 붙잡는다. 중지를 올려 둔 채 왼쪽을 누르는 평범한 클릭은 늦추지 않는다
        let centerX = f.surfaceMM.x / 2
        let indexCentered = abs(index.posMM.x - centerX) < f.surfaceMM.x * 0.2
        if middle.isFixed(at: f.time, p) && indexCentered { out.holdPress = true }
        if ctx.mouseButtonDown, !firedForPress, middle.isFixed(at: f.time, p), indexCentered {
            firedForPress = true
            out.fires.append(Fire(GestureIDs.mouseMiddleFixClick, consumes: [index.id]))
        }
        return out
    }

    func reset() { firedForPress = false }
}

// MARK: 탭 닫기, 새로고침, 최소화, 확대

final class MouseFixSlide: Recognizer {
    let gestures = [GestureIDs.mouseMiddleFixSlideLeft, GestureIDs.mouseMiddleFixSlideRight,
                    GestureIDs.mouseIndexFixSlideLeft, GestureIDs.mouseIndexFixSlideRight]
    let priority = 22

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard let (index, middle) = twoRoles(f), !ctx.mouseButtonDown else { return out }
        let need = p.slideMin * MouseRecognizers.scale
        func horizontal(_ c: TrackedContact) -> Float? {
            abs(c.net.x) >= need && abs(c.net.x) > 1.5 * abs(c.net.y) ? c.net.x : nil
        }
        if middle.isFixed(at: f.time, p), middle.stillSince <= index.began, !index.consumed, let dx = horizontal(index) {
            out.fires.append(Fire(dx < 0 ? GestureIDs.mouseMiddleFixSlideLeft : GestureIDs.mouseMiddleFixSlideRight, consumes: [index.id]))
        } else if index.isFixed(at: f.time, p), index.stillSince <= middle.began, !middle.consumed, let dx = horizontal(middle) {
            out.fires.append(Fire(dx < 0 ? GestureIDs.mouseIndexFixSlideLeft : GestureIDs.mouseIndexFixSlideRight, consumes: [middle.id]))
        }
        return out
    }

    func reset() {}
}

// MARK: 창 이동과 크기 조절 (양쪽 모서리의 두 손가락)

final class MouseTwoFingerMove: Recognizer {
    let gestures = [GestureIDs.mouseTwoFingerMove]
    let priority = 25
    private var active = false
    private var resizing = false

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let w = f.surfaceMM.x
        if !active {
            guard let (l, r) = twoRoles(f), l.posMM.x < w * 0.25, r.posMM.x > w * 0.75,
                  f.time - max(l.began, r.began) >= 0.25, l.travel < 3, r.travel < 3 else { return out }
            active = true
            resizing = false
            out.fires.append(Fire(GestureIDs.mouseTwoFingerMove, phase: .began, consumes: [l.id, r.id], info: "move"))
            return out
        }
        if f.fingers.isEmpty {
            active = false
            out.fires.append(Fire(GestureIDs.mouseTwoFingerMove, phase: .ended, consumeClicks: false))
        } else if f.fingers.count == 1 && !resizing {
            resizing = true
            out.fires.append(Fire(GestureIDs.mouseTwoFingerMove, phase: .changed, consumeClicks: false, info: "resize"))
        }
        return out
    }

    func reset() { active = false; resizing = false }
}

// MARK: 데스크톱 보기, Mission Control

final class MouseThreeSlide: Recognizer {
    let gestures = [GestureIDs.mouseThreeSlideUp, GestureIDs.mouseThreeSlideDown]
    let priority = 24

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard f.fingers.count == 3, f.fingers.allSatisfy({ !$0.consumed }) else { return out }
        let need = p.slideMin * MouseRecognizers.scale
        let dys = f.fingers.map(\.net.y)
        let vertical = f.fingers.allSatisfy { abs($0.net.y) > 1.5 * abs($0.net.x) }
        if vertical && dys.allSatisfy({ $0 >= need }) {
            out.fires.append(Fire(GestureIDs.mouseThreeSlideUp, consumes: f.fingers.map(\.id)))
        } else if vertical && dys.allSatisfy({ $0 <= -need }) {
            out.fires.append(Fire(GestureIDs.mouseThreeSlideDown, consumes: f.fingers.map(\.id)))
        }
        return out
    }

    func reset() {}
}

// MARK: 스페이스 이동 (중지와 약지 고정, 검지를 밀고 멈추기)

final class MouseSpaceSlide: Recognizer {
    let gestures = [GestureIDs.mouseTwoFixSlideLeft, GestureIDs.mouseTwoFixSlideRight]
    let priority = 23

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard f.fingers.count == 3 else { return out }
        let index = f.fingers[0], fixed = f.fingers[1...]
        guard !index.consumed, fixed.allSatisfy({ $0.isFixed(at: f.time, p) && $0.stillSince <= index.began }) else { return out }
        let need = p.slideMin * MouseRecognizers.scale
        // 밀고 나서 멈췄을 때 (떼기 전에) 확정한다
        if abs(index.net.x) >= need, abs(index.net.x) > 1.5 * abs(index.net.y), f.time - index.stillSince >= 0.08 {
            out.fires.append(Fire(index.net.x < 0 ? GestureIDs.mouseTwoFixSlideLeft : GestureIDs.mouseTwoFixSlideRight,
                                  consumes: [index.id]))
        }
        return out
    }

    func reset() {}
}

// MARK: 빠른 탭 전환 (엄지 고정 후 떼기, 실험)

final class MouseThumbMove: Recognizer {
    let gestures = [GestureIDs.mouseThumbFixMove]
    let priority = 10

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        for l in f.lifted where !l.contact.consumed && l.contact.maxConcurrent == 1 && l.duration >= 0.4
            && l.contact.startMM.x < f.surfaceMM.x * 0.12 && l.contact.travel < 4 {
            out.fires.append(Fire(GestureIDs.mouseThumbFixMove, consumes: [l.contact.id], consumeClicks: false))
        }
        return out
    }

    func reset() {}
}
