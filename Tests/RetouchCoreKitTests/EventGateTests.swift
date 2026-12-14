import CoreGraphics
@testable import EventGate
import Foundation
import GestureEngine
import RetouchConfig
import Testing

/// 탭을 만들지 않고 콜백 판단만 시험한다. 이벤트는 실제로 보내지 않고 기록한다.
final class GateHarness {
    let gate = EventGate()
    var now: Double = 100
    var posted: [(type: CGEventType, location: CGEventTapLocation)] = []

    init() {
        gate.clock = { [unowned self] in self.now }
        gate.poster = { [unowned self] e, t in
            #expect(e.getIntegerValueField(.eventSourceUserData) == RetouchMarker.userData)
            self.posted.append((e.type, t))
        }
    }

    func hints(_ edit: (inout GateHints) -> Void) {
        var h = GateHints()
        edit(&h)
        gate.update(hints: h)
    }

    /// 사람의 이벤트 (PID 0)를 넣고 통과했는지 돌려준다
    @discardableResult
    func send(_ type: CGEventType, pid: Int64 = 0, marker: Bool = false, flags: CGEventFlags = [], key: CGKeyCode? = nil,
              scrollPhase: Int64? = nil, momentum: Int64? = nil) -> Bool {
        let e: CGEvent
        if let key {
            e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown)!
            e.flags = flags
        } else if type == .scrollWheel {
            e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 4, wheel2: 0, wheel3: 0)!
            if let scrollPhase { e.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase) }
            if let momentum { e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum) }
        } else {
            let button: CGMouseButton = [.rightMouseDown, .rightMouseUp].contains(type) ? .right : .left
            e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 50, y: 50), mouseButton: button)!
        }
        e.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
        if marker { e.setIntegerValueField(.eventSourceUserData, value: RetouchMarker.userData) }
        return gate.handle(e.type, e) != nil
    }
}

struct EventGateTests {
    @Test func ordinaryClickPasses() {
        let h = GateHarness()
        #expect(h.send(.leftMouseDown))
        #expect(h.send(.leftMouseDragged))
        #expect(h.send(.leftMouseUp))
        #expect(h.posted.isEmpty)
    }

    @Test func heldClickIsReplayedAndItsUpFollowsTheSamePath() {
        let h = GateHarness()
        h.hints { $0.holdClicks = true }
        #expect(!h.send(.leftMouseDown))
        #expect(h.gate.pending.count == 1)
        // 제스처가 아니었다: 모양이 풀리면 돌려보낸다
        h.hints { _ in }
        h.gate.evaluatePending()
        #expect(h.posted.map(\.type) == [.leftMouseDown])
        // 진짜 떼기는 다시 보낸 누름을 앞지르지 않도록 같은 길로 이어 보낸다
        #expect(!h.send(.leftMouseDragged))
        #expect(!h.send(.leftMouseUp))
        #expect(h.posted.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        #expect(h.posted.allSatisfy { $0.location == .cgSessionEventTap })
        // 다음 클릭은 평소대로
        #expect(h.send(.leftMouseDown))
        #expect(h.send(.leftMouseUp))
    }

    @Test func doubleClickKeepsOrder() {
        let h = GateHarness()
        h.hints { $0.holdClicks = true }
        #expect(!h.send(.leftMouseDown))
        #expect(!h.send(.leftMouseUp))
        h.hints { _ in }
        // 이미 붙잡은 클릭이 있으면 두 번째 누름도 뒤에 쌓는다
        #expect(!h.send(.leftMouseDown))
        h.gate.evaluatePending()
        #expect(!h.send(.leftMouseUp))
        #expect(h.posted.map(\.type) == [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
    }

    @Test func heldClickConsumedByGestureDropsItsUp() {
        let h = GateHarness()
        h.hints { $0.holdClicks = true }
        #expect(!h.send(.leftMouseDown))
        h.hints { $0.holdClicks = true; $0.consumeClicksUntil = h.now + 0.06 }
        h.gate.evaluatePending()
        #expect(h.gate.pending.isEmpty)
        #expect(!h.send(.leftMouseUp))
        #expect(h.posted.isEmpty)
        h.now += 1
        h.hints { _ in }
        #expect(h.send(.leftMouseDown))
        #expect(h.send(.leftMouseUp))
    }

    @Test func missedUpDoesNotEatTheNextClick() {
        let h = GateHarness()
        h.hints { $0.palmProvisional = true }
        #expect(!h.send(.leftMouseDown))
        // 떼기를 못 봤다 (탭이 꺼져 있던 동안). 다음 클릭의 떼기는 버리면 안 된다
        h.hints { _ in }
        #expect(h.send(.leftMouseDown))
        #expect(h.send(.leftMouseUp))
    }

    @Test func staleHintsAreIgnored() {
        let h = GateHarness()
        h.hints { $0.palmProvisional = true; $0.suppressScroll = true; $0.holdClicks = true }
        // 장치가 끊겨 새 프레임이 오지 않는다
        h.now += 1
        #expect(h.send(.leftMouseDown))
        #expect(h.send(.leftMouseUp))
        #expect(h.send(.scrollWheel, scrollPhase: 2))
    }

    @Test func markerFromAnotherProcessIsNotTrusted() {
        let h = GateHarness()
        h.gate.setFrozen(true)
        #expect(!h.send(.leftMouseDown, pid: 4242, marker: true))
        #expect(!h.send(.keyDown, pid: 4242, marker: true, key: 0))
        #expect(h.send(.leftMouseDown, pid: Int64(getpid())))
        #expect(h.send(.leftMouseDown, pid: 0))
        #expect(h.send(.leftMouseUp, pid: 0))
        h.gate.setFrozen(false)
        #expect(h.send(.leftMouseDown, pid: 4242))
    }

    @Test func hotkeyReleaseIsSwallowedOnlyAfterItsPress() {
        let h = GateHarness()
        let mods: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        h.gate.setFreezeHotkey(keyCode: 47, flags: mods)
        // 수정 키 없이 누른 마침표는 그대로
        #expect(h.send(.keyDown, key: 47))
        #expect(h.send(.keyUp, key: 47))
        #expect(!h.send(.keyDown, flags: mods, key: 47))
        // 수정 키를 먼저 떼고 마침표를 떼도 짝이 맞는다
        #expect(!h.send(.keyUp, key: 47))
        #expect(h.send(.keyUp, key: 47))
    }

    @Test func scrollEndPassesWhileSuppressed() {
        let h = GateHarness()
        h.hints { $0.suppressScroll = true }
        #expect(!h.send(.scrollWheel, scrollPhase: 2))
        #expect(h.send(.scrollWheel, scrollPhase: 4))
    }

    @Test func momentumAfterDrawingIsDroppedUntilNewScroll() {
        let h = GateHarness()
        h.hints { $0.suppressScroll = true }
        #expect(!h.send(.scrollWheel, scrollPhase: 2))
        // 그리기가 끝났다. 꼬리(0.1초)가 지나면 평소 스크롤은 보내지만 관성은 끝까지 버린다
        h.hints { _ in }
        h.now += 0.2
        #expect(!h.send(.scrollWheel, scrollPhase: 0, momentum: 1))
        #expect(!h.send(.scrollWheel, scrollPhase: 0, momentum: 2))
        #expect(h.send(.scrollWheel, scrollPhase: 0, momentum: 3))
        #expect(h.send(.scrollWheel, scrollPhase: 0, momentum: 2))
    }

    @Test func newScrollEndsMomentumSuppression() {
        let h = GateHarness()
        h.hints { $0.suppressScroll = true }
        #expect(!h.send(.scrollWheel, scrollPhase: 2))
        h.hints { _ in }
        h.now += 0.2
        // 사람이 새로 두 손가락을 얹어 스크롤을 시작한다
        #expect(h.send(.scrollWheel, scrollPhase: 128))
        #expect(h.send(.scrollWheel, scrollPhase: 1))
        #expect(h.send(.scrollWheel, scrollPhase: 2))
        #expect(h.send(.scrollWheel, scrollPhase: 0, momentum: 1))
    }

    @Test func shortTailAfterSuppression() {
        let h = GateHarness()
        h.hints { $0.suppressScroll = true }
        #expect(!h.send(.scrollWheel, scrollPhase: 2))
        h.hints { _ in }
        h.now += 0.05
        #expect(!h.send(.scrollWheel, scrollPhase: 2))
        h.now += 0.1
        #expect(h.send(.scrollWheel, scrollPhase: 2))
    }

    /// 사람의 시스템 제스처 이벤트 (NSEvent 제스처 계열 유형 번호)
    func gesture(_ h: GateHarness, _ raw: UInt32) -> Bool {
        let e = CGEvent(source: nil)!
        e.type = CGEventType(rawValue: raw)!
        e.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        return h.gate.handle(e.type, e) != nil
    }

    @Test func systemGesturesPassWhenOnlyScrollIsSuppressed() {
        // 세 손가락 제스처 자세나 손바닥 임시 멈춤은 스크롤만 버린다. Mission Control과 데스크톱 쓸어넘기기는 보낸다
        // (Magic Trackpad에서 손가락을 차례로 얹는 순간 시작 이벤트를 버려 시스템 제스처가 통째로 안 되던 문제, 1.0.1)
        let h = GateHarness()
        h.hints { $0.suppressScroll = true }
        for raw: UInt32 in [18, 19, 29, 30, 31, 32, 33] { #expect(gesture(h, raw), "유형 \(raw)") }
        #expect(!h.send(.scrollWheel, scrollPhase: 2))
        h.hints { $0.palmProvisional = true }
        for raw: UInt32 in [18, 19, 29, 30, 31, 32, 33] { #expect(gesture(h, raw), "유형 \(raw)") }
        #expect(!h.send(.scrollWheel, scrollPhase: 2))
    }

    @Test func systemGesturesDropOnlyWhileDrawingWithoutTail() {
        let h = GateHarness()
        h.hints { $0.suppressScroll = true; $0.suppressGestures = true }
        #expect(!h.send(.scrollWheel, scrollPhase: 2))
        #expect(!gesture(h, 29))
        #expect(!gesture(h, 30))
        // 끝을 알리는 이벤트는 보낸다
        #expect(gesture(h, 20))
        // 그리기가 끝나면 (셋째 손가락이 닿음) 바로 보낸다. 스크롤과 달리 꼬리를 두지 않는다
        h.hints { _ in }
        h.now += 0.01
        #expect(gesture(h, 29))
        #expect(gesture(h, 30))
        #expect(!h.send(.scrollWheel, scrollPhase: 2))
    }

    @Test func mainTapDoesNotTakeSystemGestures() {
        // macOS 27에서는 능동 탭이 제스처 이벤트를 받기만 해도 Mission Control과 데스크톱 쓸어넘기기가 깨졌다 (1.0.3)
        #expect(Set(EventGate.interesting).isDisjoint(with: EventGate.gestureTypes))
        #expect(EventGate.mask(EventGate.interesting) & EventGate.mask(Array(EventGate.gestureTypes)) == 0)
        #expect(EventGate.interesting.contains(22))
    }

    @Test func gestureTapIsOnOnlyWhileDrawing() {
        let h = GateHarness()
        var states: [Bool] = []
        h.gate.gestureTapEnabler = { states.append($0) }
        h.hints { $0.suppressScroll = true }
        h.hints { $0.palmProvisional = true }
        #expect(states.isEmpty)
        h.hints { $0.suppressScroll = true; $0.suppressGestures = true }
        h.hints { $0.suppressScroll = true; $0.suppressGestures = true }
        #expect(states == [true])
        h.hints { $0.suppressScroll = true }
        #expect(states == [true, false])
        h.hints { _ in }
        #expect(states == [true, false])
    }

    @Test func staleDrawingHintTurnsGestureTapOff() {
        // 그리는 중에 장치가 끊겨 힌트가 더 오지 않으면, 다음 제스처 이벤트를 보내면서 제스처 탭을 끈다
        let h = GateHarness()
        var states: [Bool] = []
        h.gate.gestureTapEnabler = { states.append($0) }
        h.hints { $0.suppressGestures = true }
        #expect(!gesture(h, 29))
        h.now += EventGate.hintStale + 0.1
        #expect(gesture(h, 29))
        #expect(states == [true, false])
    }

    @Test func holdWindowsAreCapped() {
        let g = EventGate()
        g.holdWindow = 5
        g.pressWindow = 5
        #expect(g.holdWindow == EventGate.maxHold)
        #expect(g.pressWindow == EventGate.maxPressHold)
    }

    @Test func dryRunNeverSwallowsOrPosts() {
        let h = GateHarness()
        h.gate.dryRun = true
        h.hints { $0.holdClicks = true }
        #expect(h.send(.leftMouseDown))
        h.hints { _ in }
        h.gate.evaluatePending()
        #expect(h.send(.leftMouseUp))
        h.gate.setFrozen(true)
        #expect(h.send(.leftMouseDown, pid: 4242))
        #expect(h.posted.isEmpty)
    }
}
