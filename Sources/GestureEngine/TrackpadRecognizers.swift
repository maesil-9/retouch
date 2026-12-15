/// 트랙패드 인식기들. 고정 손가락 수로 제스처 집합을 갈라 서로 기다릴 일이 없게 한다.
public enum TrackpadRecognizers {
    public static func make() -> [Recognizer] {
        [OneFixTap(), ThreeFingerTap(), IndexFixSlide2(), IndexPressSlide2(), TwoFixDoubleTap(), FourTapSequence(),
         FourFingerTap(), IndexFixMiddleSlide(), FingerHold(count: 3, gesture: GestureIDs.threeHold),
         FingerHold(count: 4, gesture: GestureIDs.fourHold), Palm(), Drawing()]
    }
}

extension LiftEvent {
    func isTap(_ p: Params, slack: Double = 1) -> Bool {
        duration <= p.tapMax * slack && contact.travel <= p.tapTravel
    }
}

// MARK: 다음 탭, 이전 탭

/// 한 손가락이 fixStill 넘게 멈춰 있는 동안 다른 한 손가락이 그 옆을 탭한다. 고정 손가락을 둔 채 반복할 수 있다.
final class OneFixTap: Recognizer {
    let gestures = [GestureIDs.oneFixTapRight, GestureIDs.oneFixTapLeft]
    let priority = 20

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        if f.fingers.count == 2 {
            let fixed = f.fingers.filter { $0.isFixed(at: f.time, p) }
            let fresh = f.fingers.filter { $0.duration(at: f.time) <= p.tapMax }
            if fixed.count == 1 && fresh.count == 1 && fixed[0].id != fresh[0].id { out.holdClicks = true }
        }
        for l in f.lifted where !l.contact.consumed && l.isTap(p) && l.contact.maxConcurrent == 2 {
            guard l.contact.companionsAtBegin.count == 1,
                  let (fid, wasFixed) = l.contact.companionsAtBegin.first, wasFixed,
                  let fix = f.finger(fid), fix.stillSince <= l.contact.began, f.fingers.count == 1
            else { continue }
            let dx = l.contact.startMM.x - fix.posMM.x
            guard abs(dx) >= p.sideGap else { continue }
            out.fires.append(Fire(dx > 0 ? GestureIDs.oneFixTapRight : GestureIDs.oneFixTapLeft, consumes: [l.contact.id]))
        }
        return out
    }

    func reset() {}
}

// MARK: 세 손가락 탭 (링크를 새 탭에서)

final class ThreeFingerTap: Recognizer {
    let gestures = [GestureIDs.threeFingerTap]
    let priority = 30

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard !f.lifted.isEmpty else { return out }

        // 가: 세 손가락이 함께 닿았다가 모두 뗌
        if f.fingers.isEmpty {
            let lifts = f.recentLifts.filter { f.time - $0.time <= p.tapMax * 1.5 && !$0.contact.consumed }
            if lifts.count == 3, lifts.allSatisfy({ $0.isTap(p, slack: 1.4) && $0.contact.maxConcurrent == 3 }) {
                let begins = lifts.map(\.contact.began)
                if begins.max()! - begins.min()! <= p.together {
                    out.fires.append(Fire(GestureIDs.threeFingerTap, consumes: lifts.map(\.contact.id)))
                    return out
                }
            }
        }
        // 나: 검지를 올린 채 중지와 약지로 함께 탭
        let pair = f.recentLifts.filter { f.time - $0.time <= p.liftTogether && !$0.contact.consumed && $0.isTap(p, slack: 1.2) }
        if pair.count == 2, f.fingers.count == 1, let fix = f.fingers.first,
           pair.allSatisfy({ $0.contact.maxConcurrent == 3 && $0.contact.companionsAtBegin[fix.id] == true }),
           abs(pair[0].contact.began - pair[1].contact.began) <= p.together,
           fix.stillSince <= min(pair[0].contact.began, pair[1].contact.began) {
            out.fires.append(Fire(GestureIDs.threeFingerTap, consumes: pair.map(\.contact.id)))
        }
        return out
    }

    func reset() {}
}

// MARK: 탭 닫기, 닫은 탭 다시 열기

/// 검지(가장 왼쪽)를 고정한 채 오른쪽 두 손가락을 함께 아래나 위로 민다.
final class IndexFixSlide2: Recognizer {
    let gestures = [GestureIDs.indexFixSlide2Down, GestureIDs.indexFixSlide2Up]
    let priority = 25

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard f.fingers.count == 3, !ctx.mouseButtonDown else { return out }
        let fix = f.fingers[0]
        let movers = Array(f.fingers[1...])
        guard !fix.consumed, movers.allSatisfy({ !$0.consumed }),
              fix.stillSince <= movers.map(\.began).max()!, fix.isFixed(at: f.time, p) else { return out }
        out.holdClicks = true
        out.suppressScroll = movers.contains { $0.travel > p.tapTravel }
        let dys = movers.map(\.net.y), dxs = movers.map(\.net.x)
        let down = dys.allSatisfy { $0 <= -p.slideMin }
        let up = dys.allSatisfy { $0 >= p.slideMin }
        let vertical = zip(dys, dxs).allSatisfy { abs($0) > 1.5 * abs($1) }
        if (down || up) && vertical {
            out.fires.append(Fire(down ? GestureIDs.indexFixSlide2Down : GestureIDs.indexFixSlide2Up, consumes: movers.map(\.id)))
        }
        return out
    }

    func reset() {}
}

// MARK: 앱 종료 (누르기로 시작)

final class IndexPressSlide2: Recognizer {
    let gestures = [GestureIDs.indexPressSlide2Down]
    let priority = 26

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard ctx.isOn(GestureIDs.indexPressSlide2Down) else { return out }
        if !f.fingers.isEmpty { out.holdPress = true }
        guard ctx.mouseButtonDown, f.fingers.count == 3 else { return out }
        let movers = Array(f.fingers[1...])
        guard movers.allSatisfy({ !$0.consumed }) else { return out }
        if movers.allSatisfy({ $0.net.y <= -p.slideMin && abs($0.net.y) > 1.5 * abs($0.net.x) }) {
            out.fires.append(Fire(GestureIDs.indexPressSlide2Down, consumes: movers.map(\.id)))
        }
        return out
    }

    func reset() {}
}

// MARK: 새로고침

/// 두 손가락을 고정한 채 남은 한 손가락으로 두 번 탭. 고정 손가락이 둘이면 다른 제스처와 겹치지 않으므로
/// 첫 탭의 클릭도 바로 버린다.
final class TwoFixDoubleTap: Recognizer {
    let gestures = [GestureIDs.twoFixDoubleTap]
    let priority = 22
    private var pending: (time: Double, pos: Vec2)?

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        if f.fingers.count == 3 {
            let fixed = f.fingers.filter { $0.isFixed(at: f.time, p) && $0.duration(at: f.time) > p.tapMax }
            if fixed.count >= 2 { out.holdClicks = true }
        }
        if f.fingers.count < 2 && f.lifted.isEmpty { pending = nil }
        for l in f.lifted where !l.contact.consumed && l.isTap(p) && l.contact.maxConcurrent == 3 {
            let fixedCompanions = l.contact.companionsAtBegin.filter { $0.value && f.finger($0.key) != nil }
            guard fixedCompanions.count >= 2 else { continue }
            if let first = pending, l.contact.began - first.time <= p.doubleTapGap,
               simdLength(l.contact.startMM - first.pos) <= 12 {
                out.fires.append(Fire(GestureIDs.twoFixDoubleTap, consumes: [l.contact.id]))
                pending = nil
            } else {
                pending = (l.time, l.contact.startMM)
                // 첫 탭: 제스처는 아직이지만 클릭은 버린다
                out.fires.append(Fire(GestureIDs.twoFixDoubleTap, phase: .began, consumes: [l.contact.id]))
            }
        }
        if let first = pending, f.time - first.time > p.doubleTapGap + p.tapMax { pending = nil }
        return out
    }

    func reset() { pending = nil }
}

// MARK: 최소화, 확대

/// 네 손가락이 왼쪽부터(또는 오른쪽부터) 피아노 치듯 차례로 닿았다 떨어진다.
/// M0 녹화: 차례로 닿은 네 손가락은 착지 간격 15–150ms, 각 접촉 100–260ms, 떼는 시각도 180ms까지 벌어졌다.
final class FourTapSequence: Recognizer {
    let gestures = [GestureIDs.fourTapLeftToRight, GestureIDs.fourTapRightToLeft]
    let priority = 35

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard !f.lifted.isEmpty, f.fingers.isEmpty else { return out }
        let lifts = f.recentLifts.filter { f.time - $0.time <= 0.6 && !$0.contact.consumed }
        guard lifts.count == 4, lifts.allSatisfy({ $0.duration <= 0.4 && $0.contact.travel <= p.tapTravel * 2 && $0.contact.maxConcurrent >= 3 })
        else { return out }
        let begins = lifts.map(\.contact.began).sorted()
        guard begins.last! - begins.first! >= 0.08 else { return out }
        // 같은 프레임에 닿은 두 손가락은 어느 쪽 순서로도 볼 수 있게 방향마다 따로 정렬한다
        func ordered(_ ascending: Bool) -> Bool {
            let s = lifts.sorted {
                if abs($0.contact.began - $1.contact.began) > 0.004 { return $0.contact.began < $1.contact.began }
                return ascending ? $0.contact.startMM.x < $1.contact.startMM.x : $0.contact.startMM.x > $1.contact.startMM.x
            }
            let gaps = zip(s.dropFirst(), s).map { $0.contact.began - $1.contact.began }
            guard gaps.allSatisfy({ $0 <= 0.3 }) else { return false }
            let xs = s.map(\.contact.startMM.x)
            return zip(xs.dropFirst(), xs).allSatisfy { ascending ? $0 > $1 + 8 : $0 < $1 - 8 }
        }
        if ordered(true) {
            out.fires.append(Fire(GestureIDs.fourTapLeftToRight, consumes: lifts.map(\.contact.id)))
        } else if ordered(false) {
            out.fires.append(Fire(GestureIDs.fourTapRightToLeft, consumes: lifts.map(\.contact.id)))
        }
        return out
    }

    func reset() {}
}

// MARK: 네 손가락 탭

final class FourFingerTap: Recognizer {
    let gestures = [GestureIDs.fourFingerTap]
    let priority = 34

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard !f.lifted.isEmpty, f.fingers.isEmpty else { return out }
        let lifts = f.recentLifts.filter { f.time - $0.time <= p.liftTogether && !$0.contact.consumed }
        guard lifts.count == 4, lifts.allSatisfy({ $0.isTap(p, slack: 1.5) && $0.contact.maxConcurrent == 4 }) else { return out }
        let begins = lifts.map(\.contact.began)
        guard begins.max()! - begins.min()! <= p.together else { return out }
        out.fires.append(Fire(GestureIDs.fourFingerTap, consumes: lifts.map(\.contact.id)))
        return out
    }

    func reset() {}
}

// MARK: 창 이동과 크기 조절

final class IndexFixMiddleSlide: Recognizer {
    let gestures = [GestureIDs.indexFixMiddleSlideDown]
    let priority = 21

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard f.fingers.count == 2, !ctx.mouseButtonDown else { return out }
        let fix = f.fingers[0], mover = f.fingers[1]
        guard !mover.consumed, fix.isFixed(at: f.time, p), fix.stillSince <= mover.began,
              mover.maxConcurrent == 2 else { return out }
        if mover.net.y <= -p.slideMin && abs(mover.net.y) > 1.5 * abs(mover.net.x) {
            out.fires.append(Fire(GestureIDs.indexFixMiddleSlideDown, consumes: [mover.id]))
        }
        return out
    }

    func reset() {}
}

// MARK: 이거(세 손가락), 지켜보기(네 손가락)

final class FingerHold: Recognizer {
    let gestures: [GestureID]
    let priority = 40
    let count: Int
    let gesture: GestureID

    init(count: Int, gesture: GestureID) {
        self.count = count; self.gesture = gesture; gestures = [gesture]
    }

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard f.fingers.count == count, f.palmCount == 0, f.fingers.allSatisfy({ !$0.consumed }) else { return out }
        let begins = f.fingers.map(\.began)
        guard begins.max()! - begins.min()! <= p.together * 0.85,
              f.fingers.allSatisfy({ $0.travel <= p.tapTravel && $0.maxConcurrent == count }) else { return out }
        out.holdClicks = true
        if f.time - begins.max()! >= (count == 3 ? p.pointHold : p.holdMin) {
            out.fires.append(Fire(gesture, consumes: f.fingers.map(\.id)))
        }
        return out
    }

    func reset() {}
}

// MARK: 멈춰 (손바닥)

/// 손으로 트랙패드를 덮으면 멈춘다. 덮는 첫 프레임부터 임시 멈춤(클릭 버리기), 정한 시간 동안 이어지면 확정.
/// - Magic Trackpad: 손바닥 크기 접촉 하나, 또는 다섯 개 이상의 접촉이 palmCover 동안.
/// - 내장 트랙패드: 키보드 바로 아래라 타이핑하는 손바닥과 쉬는 손이 자주 닿는다. 손가락까지 편 손 전체여야 한다.
///   접촉 palmContactsBuiltin개 이상(그중 하나는 아래 가장자리 밖의 손바닥) 또는 가장자리 밖 접촉 다섯 개 이상,
///   모두 한 손 폭(palmSpan) 안에 있고, 손가락이 stillTravel 넘게 움직이지 않은 채 palmCoverBuiltin 동안.
final class Palm: Recognizer {
    let gestures = [GestureIDs.palm]
    let priority = 100
    private var since: Double?
    private var fired = false
    /// 내장 트랙패드: 시간을 재기 시작할 때 손가락이 있던 자리
    private var anchors: [Int32: Vec2] = [:]

    /// 내장 트랙패드에서 덮는 동안 손가락이 움직여도 되는 거리(mm). 넘으면 시간을 다시 잰다 (손바닥을 얹은 채 세 손가락 끌기 등)
    static let stillTravel: Float = 8

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        guard ctx.palmFreezeEnabled, f.kind.isTrackpad else { return out }
        let p = ctx.params
        let builtin = f.kind == .builtinTrackpad
        let covering = builtin ? Self.handCovers(f, p) : Self.palmCovers(f)
        if covering {
            out.palmProvisional = !fired
            if since == nil {
                since = f.time
                anchors = [:]
                out.fires.append(Fire(GestureIDs.palm, phase: .began, consumes: [], consumeClicks: true))
            }
            if builtin && !fired && fingersMoved(f) { since = f.time }
            if !fired, let s = since, f.time - s >= (builtin ? p.palmCoverBuiltin : p.palmCover) {
                fired = true
                out.fires.append(Fire(GestureIDs.palm, consumes: f.all.map(\.id)))
            }
        } else {
            if since != nil && !fired { out.fires.append(Fire(GestureIDs.palm, phase: .cancelled, consumeClicks: false)) }
            since = nil
            anchors = [:]
            if f.all.isEmpty { fired = false }
        }
        return out
    }

    /// 손바닥이 아닌 접촉이 처음 본 자리에서 stillTravel 넘게 움직였으면 참. 그때 모든 자리를 새로 잡는다
    private func fingersMoved(_ f: TrackedFrame) -> Bool {
        var moved = false
        for c in f.all where !c.isPalm {
            if let a = anchors[c.id] {
                if simdLength(c.posMM - a) > Self.stillTravel { moved = true }
            } else {
                anchors[c.id] = c.posMM
            }
        }
        if moved {
            for c in f.all where !c.isPalm { anchors[c.id] = c.posMM }
        }
        return moved
    }

    static func palmCovers(_ f: TrackedFrame) -> Bool {
        f.all.contains(where: \.isPalm) || f.all.count >= 5
    }

    static func handCovers(_ f: TrackedFrame, _ p: Params) -> Bool {
        // 아래 가장자리에 얹은 엄지나 손바닥은 손바닥으로도, 다섯 접촉으로도 치지 않는다 (네 손가락 길게 누르기와 겹치지 않게)
        let upper = f.all.filter { !$0.inEdge }
        let hand = upper.count >= 5 || (f.all.count >= p.palmContactsBuiltin && upper.contains(where: \.isPalm))
        guard hand, let minX = f.all.map(\.posMM.x).min(), let maxX = f.all.map(\.posMM.x).max() else { return false }
        return maxX - minX <= p.palmSpan
    }

    func reset() { since = nil; fired = false; anchors = [:] }
}

// MARK: 그리기 (문자, 획, ✓ ✗ ?)

/// 넓게 벌린 두 손가락이 함께 닿아 같이 움직이면 중점의 궤적을 모은다.
final class Drawing: Recognizer {
    let gestures = [GestureIDs.drawStroke]
    let priority = 50

    private var pair: (Int32, Int32)?
    private var spread0: Float = 0
    private var points: [Vec2] = []
    private var drawing = false
    private var rejected = false
    /// 두 손가락이 함께 움직이기 시작해 스크롤을 막는 중
    private var suppressing = false

    /// 자세를 잡은 뒤 중점이 이만큼(mm) 움직이면 스크롤을 막기 시작한다. 자세만으로는 막지 않는다:
    /// 세·네 손가락 쓸기의 첫 두 손가락, 멀리 떨어져 올려 둔 두 손가락도 같은 자세로 보이기 때문이다 (12월 14일 실기기).
    static let suppressAfter: Float = 2

    func consume(_ f: TrackedFrame, _ ctx: EngineContext) -> RecognizerOutput {
        var out = RecognizerOutput()
        let p = ctx.params
        guard ctx.drawingEnabled else { resetState(); return out }

        if let (a, b) = pair {
            guard let ca = f.finger(a), let cb = f.finger(b), f.fingers.count == 2, f.palmCount == 0 else {
                // 한 손가락이라도 떼면 획이 끝난다
                if drawing && !rejected {
                    out.fires.append(Fire(GestureIDs.drawStroke, phase: .ended, consumeClicks: true, stroke: points))
                } else if drawing {
                    out.fires.append(Fire(GestureIDs.drawStroke, phase: .cancelled, consumeClicks: false))
                }
                resetState()
                return out
            }
            if rejected { return out }
            let mid = (ca.posMM + cb.posMM) / 2
            let spread = simdLength(ca.posMM - cb.posMM)
            // 손가락 간격이 크게 바뀌면 확대, 축소, 회전이다
            if abs(spread - spread0) > max(10, spread0 * 0.45) {
                if drawing { out.fires.append(Fire(GestureIDs.drawStroke, phase: .cancelled, consumeClicks: false)) }
                rejected = true
                drawing = false
                return out
            }
            if let last = points.last, simdLength(mid - last) < 0.4 {
                // 거의 안 움직였으면 점을 더하지 않는다
            } else {
                points.append(mid)
            }
            let moved = points.first.map { simdLength(mid - $0) } ?? 0
            if moved >= Self.suppressAfter { suppressing = true }
            if !drawing, moved >= p.drawStart {
                drawing = true
                out.fires.append(Fire(GestureIDs.drawStroke, phase: .began, consumes: [a, b], consumeClicks: true, stroke: points))
            } else if drawing {
                out.fires.append(Fire(GestureIDs.drawStroke, phase: .changed, consumeClicks: true, stroke: [mid]))
            }
            out.suppressScroll = suppressing
            // 두 손가락일 때만 여기 온다. 셋째 손가락이 닿으면 위에서 획이 끝나 시스템 제스처를 바로 보낸다
            out.suppressGestures = suppressing
            return out
        }

        // 자세 찾기: 두 손가락이 함께 닿고, 넓게 벌어져 있고, 오른쪽 가장자리에서 시작하지 않았다
        guard f.fingers.count == 2, f.palmCount == 0 else { return out }
        let a = f.fingers[0], b = f.fingers[1]
        guard !a.consumed, !b.consumed, abs(a.began - b.began) <= p.together,
              a.maxConcurrent == 2, b.maxConcurrent == 2 else { return out }
        let spread = simdLength(a.startMM - b.startMM)
        let right = f.surfaceMM.x - p.rightEdge
        guard spread >= p.drawSpread, a.startMM.x < right, b.startMM.x < right else { return out }
        pair = (a.id, b.id)
        spread0 = spread
        points = [(a.startMM + b.startMM) / 2]
        return out
    }

    private func resetState() {
        pair = nil; points = []; drawing = false; rejected = false; spread0 = 0; suppressing = false
    }

    func reset() { resetState() }
}
