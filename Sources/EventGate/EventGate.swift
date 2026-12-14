import AppKit
import CoreGraphics
import Foundation
import GestureEngine
import RetouchConfig

/// 합성 입력을 보낸 프로세스의 분류. 코어가 코드 서명과 부모 프로세스로 정해 알려 준다.
public enum SourceClass: Sendable, Equatable {
    case unknown
    /// 확인된 에이전트 (knownAgents, 훅과 MCP 연결 상대의 자손)
    case agent
    /// 에이전트로 보지 않는 자동화 앱 (notAgents). 멈춤에는 예외가 없다.
    case notAgent
    /// 그 밖의 합성 입력 (텍스트 확장, 자동 완성 등)
    case other
}

/// 울타리 (실험). 에이전트의 마우스 입력은 이 창이 맨 위인 지점에서만, 키 입력은 이 앱이 맨 앞일 때만 통과한다.
public struct Fence: Sendable, Equatable {
    public var pid: pid_t
    public var windowNumber: Int
    public var title: String
    public init(pid: pid_t, windowNumber: Int, title: String) { self.pid = pid; self.windowNumber = windowNumber; self.title = title }
}

public struct AgentInput: Sendable {
    public enum Kind: Sendable { case click, move, key, scroll }
    public var pid: pid_t
    public var kind: Kind
    public var location: CGPoint
    public var time: Double
    public var blocked: Bool
}

public struct GateCounters: Sendable {
    public var held = 0
    public var replayed = 0
    public var droppedClicks = 0
    public var droppedScroll = 0
    public var blockedSynthetic = 0
    public var reenabled = 0
}

/// 입력 경로를 지키는 능동 이벤트 탭 (주석 세션 위치).
/// 1. 제스처 모양일 때 트랙패드 클릭을 최대 gateHold(60ms) 붙잡아, 인식되면 버리고 아니면 원래 순서로 돌려보낸다.
/// 2. 제스처 자세에서는 스크롤을 버린다. 시스템 제스처 이벤트는 두 손가락으로 그리는 동안만 버린다.
///    시스템 제스처 이벤트는 평소에는 받지도 않는다. 그리는 동안만 켜는 두 번째 탭(제스처 탭)으로 받는다.
/// 3. 멈춤 중에는 사람(PID 0)과 Retouch 자신이 아닌 모든 입력을 막는다.
/// 4. 사람 우선: 에이전트가 조작하는 중에 사람이 입력하면 알린다.
/// 5. 울타리 밖 에이전트 입력을 막는다.
/// 콜백은 짧아야 한다. 느리면 macOS가 탭을 끈다. 접근성 호출이나 창 목록 조회는 하지 않는다.
public final class EventGate: @unchecked Sendable {
    public static let shared = EventGate()

    // MARK: 바깥에서 바꾸는 상태 (잠금)

    private let lockPtr: UnsafeMutablePointer<os_unfair_lock> = {
        let p = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        p.initialize(to: os_unfair_lock())
        return p
    }()
    private var _hints = GateHints()
    /// 힌트를 받은 시각. 장치가 끊겨 새 프레임이 안 오면 힌트가 남지 않도록 오래된 힌트는 버린다
    private var _hintsTime: Double = 0
    private var _securePIDs = Set<pid_t>()
    private var _holdWindow = 0.060
    private var _pressWindow = 0.250
    private var _dryRun = false
    private var _frozen = false
    private var _humanFirst = true
    private var _fence: Fence?
    private var _classes: [pid_t: SourceClass] = [:]
    private var _frontPID: pid_t = 0
    private var _secureDialogFront = false
    private var _counters = GateCounters()
    private var _agentLastInput: Double = 0
    private var _agentLastMove: (CGPoint, Double)?
    private var _windows: [WindowBox] = []
    private var _hotkey: (code: Int64, flags: CGEventFlags)?
    /// 제스처 탭이 켜져 있어야 하는지 (두 손가락으로 그리는 중)
    private var _gestureTapOn = false

    /// 클릭을 붙잡는 최대 시간 (gateHold, pressHold). 코어가 설정의 매개변수로 맞춘다. 설정 값과 상관없이 상한을 둔다
    public var holdWindow: Double {
        get { withLock { _holdWindow } }
        set { withLock { _holdWindow = min(max(newValue, 0), Self.maxHold) } }
    }
    public var pressWindow: Double {
        get { withLock { _pressWindow } }
        set { withLock { _pressWindow = min(max(newValue, 0), Self.maxPressHold) } }
    }
    public static let maxHold = 0.15
    public static let maxPressHold = 0.30
    /// 힌트가 이보다 오래되면 비어 있는 것으로 본다
    public static let hintStale = 0.25
    /// 관찰만 한다. 아무 이벤트도 붙잡거나 버리지 않고 결정만 센다 (실기기 확인용)
    public var dryRun: Bool {
        get { withLock { _dryRun } }
        set { withLock { _dryRun = newValue } }
    }
    public let selfPID = getpid()
    /// 이벤트를 실제로 보내는 함수. 시험에서는 보내지 않고 기록하도록 바꿔 끼운다
    var poster: (CGEvent, CGEventTapLocation) -> Void = { e, t in e.post(tap: t) }
    /// 시계 (MonoClock 초). 시험에서 바꿔 끼운다
    var clock: () -> Double = { MonoClockGate.now() }

    /// 메인 스레드에서 불린다
    public var onHumanTookOver: (() -> Void)?
    public var onAgentInput: ((AgentInput) -> Void)?
    public var onUnknownSource: ((pid_t) -> Void)?
    public var onFenceLost: (() -> Void)?
    /// 전역 멈춤 단축키를 사람이 눌렀다
    public var onFreezeHotkey: (() -> Void)?
    /// 손쉬운 사용 권한이 회수되어 탭을 껐다
    public var onPermissionLost: (() -> Void)?
    public var onLog: ((String) -> Void)?
    /// 제스처 탭을 켜고 끈다. start가 채우고, 시험에서는 기록하도록 바꿔 끼운다
    var gestureTapEnabler: ((Bool) -> Void)?

    // MARK: 탭 스레드만 쓰는 상태

    private var tap: CFMachPort?
    /// 시스템 제스처 이벤트(유형 18~20, 29~33)만 받는 탭. 두 손가락으로 그리는 동안만 켠다.
    /// macOS 27에서는 능동 탭이 제스처 이벤트를 받아 손대지 않고 돌려주기만 해도 Dock 제스처
    /// (Mission Control, 데스크톱 쓸어넘기기)가 동작하지 않았다 (1.0.3, macOS 26에서는 괜찮았다)
    private var gestureTap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var watchdog: Timer?
    struct Held { var event: CGEvent; var type: CGEventType }
    private(set) var pending: [Held] = []
    private var pendingSince: Double = 0
    private var pendingDeadline: Double = 0
    private var holdTimer: CFRunLoopTimer?
    /// 0 왼쪽, 1 오른쪽, 2 그 밖. 누름을 버렸으면 떼기와 드래그도 버린다
    private var droppedButtons = Set<Int>()
    /// 누름을 붙잡고 있으면 뒤따르는 이벤트도 순서대로 쌓는다
    private var heldButtons = Set<Int>()
    /// 붙잡았다 다시 보낸 누름의 남은 이벤트(드래그, 떼기)를 같은 길로 이어 보낸다.
    /// 다시 보낸 누름이 세션 탭들을 돌아 나오기 전에 진짜 떼기가 앞지르지 않게 하려는 것
    private var relayButtons = Set<Int>()
    /// 멈춤 단축키의 누름을 삼켰으면 그 떼기만 삼킨다
    private var hotkeyDownSwallowed = false
    private var scrollSuppressedUntil: Double = 0
    /// 막는 동안 시작된 관성 스크롤을 끝까지 버린다 (사람이 새 스크롤을 시작하면 풀린다)
    private var momentumSuppressed = false
    /// 막기가 끝난 뒤에도 이만큼은 이미 오고 있던 이벤트를 버린다
    public static let scrollTail = 0.1
    /// 합성 입력으로 눌린 채인 키와 버튼 (멈출 때 해제 이벤트를 보낸다)
    private var syntheticKeys = Set<UInt16>()
    private var syntheticFlags: CGEventFlags = []
    private var syntheticButtons = Set<Int>()
    private var humanMove: (t: Double, dist: Double) = (0, 0)
    private var lastHumanTakeover: Double = 0
    private var lastAgentNotify: Double = 0

    public init() {}

    // MARK: 시작과 멈춤

    public var isRunning: Bool {
        guard let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    /// 손쉬운 사용 권한이 없으면 false
    @discardableResult
    public func start() -> Bool {
        if tap != nil { return true }
        guard let port = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: Self.mask(Self.interesting), callback: gateCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log("이벤트 탭을 만들지 못함 (손쉬운 사용 권한 필요)")
            return false
        }
        tap = port
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        // 제스처 탭은 만들자마자 끈다 (만든 탭은 켜진 채로 나온다). 그리는 동안만 update(hints:)가 켠다
        let gport = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                      eventsOfInterest: Self.mask(Array(Self.gestureTypes)), callback: gateCallback,
                                      userInfo: Unmanaged.passUnretained(self).toOpaque())
        if let gport { CGEvent.tapEnable(tap: gport, enable: false) } else { log("제스처 탭을 만들지 못함: 그리는 동안 확대, 회전을 막지 못함") }
        gestureTap = gport
        withLock { _gestureTapOn = false }
        gestureTapEnabler = { [weak self] on in
            if let g = self?.gestureTap { CGEvent.tapEnable(tap: g, enable: on) }
        }
        let gsource = gport.map { CFMachPortCreateRunLoopSource(nil, $0, 0) }
        let ready = DispatchSemaphore(value: 0)
        let th = Thread { [weak self] in
            guard let self else { return }
            self.runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            if let gsource { CFRunLoopAddSource(CFRunLoopGetCurrent(), gsource, .commonModes) }
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        th.name = "Retouch EventGate"
        th.qualityOfService = .userInteractive
        thread = th
        th.start()
        ready.wait()
        observeFrontApp()
        // 감시자: 탭이 꺼져 있으면 다시 켠다. 권한이 회수되었으면 탭을 끈다
        // (권한 없이 남은 능동 탭이 입력을 막는 경우가 있다)
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, let tap = self.tap else { return }
            if !AXIsProcessTrusted() {
                self.log("손쉬운 사용 권한이 회수되어 이벤트 탭을 끔")
                self.stop()
                self.onPermissionLost?()
                return
            }
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                self.withLock { self._counters.reenabled += 1 }
                self.log("이벤트 탭을 다시 켬 (감시자)")
            }
        }
        log("이벤트 탭 시작 (주석 세션 위치\(dryRun ? ", 관찰만" : ""))")
        return true
    }

    public func stop() {
        watchdog?.invalidate(); watchdog = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let gestureTap { CGEvent.tapEnable(tap: gestureTap, enable: false); CFMachPortInvalidate(gestureTap) }
        if let rl = runLoop { CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(rl) }; CFRunLoopWakeUp(rl) }
        tap = nil; gestureTap = nil; gestureTapEnabler = nil; runLoop = nil; thread = nil
        withLock { _gestureTapOn = false }
    }

    // MARK: 상태 갱신 (어느 스레드에서든)

    public func update(hints: GateHints) {
        let now = clock()
        let change = withLock { () -> Bool? in
            _hints = hints; _hintsTime = now
            guard hints.suppressGestures != _gestureTapOn else { return nil }
            _gestureTapOn = hints.suppressGestures
            return hints.suppressGestures
        }
        if let on = change { gestureTapEnabler?(on) }
    }

    /// 힌트가 오래되어(장치가 끊김 등) 그리기가 끝난 것으로 볼 때 제스처 탭을 끈다
    private func turnOffGestureTapIfOn() {
        let was = withLock { () -> Bool in let w = _gestureTapOn; _gestureTapOn = false; return w }
        if was { gestureTapEnabler?(false) }
    }

    static func mask(_ types: [UInt32]) -> CGEventMask {
        var m: CGEventMask = 0
        for t in types { m |= CGEventMask(1) << CGEventMask(t) }
        return m
    }

    /// 지금 쓸 힌트. 오래된 힌트는 비운다 (클릭을 버리는 시각은 그 자체로 끝이 있으니 남긴다)
    private func currentHints(_ now: Double) -> GateHints {
        let (h, t) = withLock { (_hints, _hintsTime) }
        if now - t <= Self.hintStale { return h }
        var empty = GateHints()
        empty.consumeClicksUntil = h.consumeClicksUntil
        return empty
    }

    public var frozen: Bool { withLock { _frozen } }

    /// 멈춤을 걸거나 푼다. 거는 순간 합성 입력으로 눌린 채인 키와 버튼을 놓는다.
    public func setFrozen(_ on: Bool) {
        let was = withLock { () -> Bool in let w = _frozen; _frozen = on; return w }
        if on && !was { onTapThread { self.releaseSyntheticHolds() } }
    }

    public func setHumanFirst(_ on: Bool) { withLock { _humanFirst = on } }

    /// 멈춤 단축키 (키 코드와 수정 키). 사람이 누르면 삼키고 알린다
    public func setFreezeHotkey(keyCode: UInt16?, flags: CGEventFlags) {
        withLock { _hotkey = keyCode.map { (Int64($0), flags) } }
    }

    public func setFence(_ f: Fence?) {
        withLock { _fence = f }
        if f != nil { refreshWindows() }
    }

    public var fence: Fence? { withLock { _fence } }

    public func setClass(_ c: SourceClass, for pid: pid_t) { withLock { _classes[pid] = c } }
    public func forgetClasses() { withLock { _classes.removeAll() } }

    public var counters: GateCounters { withLock { _counters } }

    /// 에이전트 입력이 마지막으로 들어온 시각 (MonoClock 초)
    public var agentLastInput: Double { withLock { _agentLastInput } }

    /// 에이전트가 포인터를 마지막으로 옮긴 곳과 시각 (MonoClock 초). onAgentInput과 달리 솎지 않는다.
    /// 멈췄을 때 '누르기 전에 멈춘 곳'을 보이는 데 쓴다. 누른 채 끄는 이동은 넣지 않는다
    public var agentLastMove: (location: CGPoint, time: Double)? {
        withLock { _agentLastMove.map { (location: $0.0, time: $0.1) } }
    }

    // MARK: Retouch가 보내는 이벤트

    /// 표시를 달아 보낸다. EventGate는 이 이벤트를 다시 붙잡지 않는다.
    public static func post(_ e: CGEvent, tap: CGEventTapLocation = .cghidEventTap) {
        e.setIntegerValueField(.eventSourceUserData, value: RetouchMarker.userData)
        e.post(tap: tap)
    }

    // MARK: 콜백

    static let mouseDown: Set<UInt32> = [CGEventType.leftMouseDown.rawValue, CGEventType.rightMouseDown.rawValue, CGEventType.otherMouseDown.rawValue]
    static let mouseUp: Set<UInt32> = [CGEventType.leftMouseUp.rawValue, CGEventType.rightMouseUp.rawValue, CGEventType.otherMouseUp.rawValue]
    static let mouseDrag: Set<UInt32> = [CGEventType.leftMouseDragged.rawValue, CGEventType.rightMouseDragged.rawValue, CGEventType.otherMouseDragged.rawValue]
    /// NSEvent 제스처 계열 (회전 18, 시작 19, 끝 20, 제스처 29, 확대 30, 쓸기 31, 스마트 확대 32, 찾아보기 33, 압력 34)
    static let gestureTypes: Set<UInt32> = [18, 19, 20, 29, 30, 31, 32, 33]
    static let pressure: UInt32 = 34
    /// 주 탭이 받는 유형. 시스템 제스처 유형은 넣지 않는다 (제스처 탭이 그리는 동안만 받는다)
    static let interesting: [UInt32] = [1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 22, 25, 26, 27, 34]

    static func button(_ type: UInt32) -> Int {
        switch type {
        case 1, 2, 6: return 0
        case 3, 4, 7: return 1
        default: return 2
        }
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if let gestureTap, withLock({ _gestureTapOn }) { CGEvent.tapEnable(tap: gestureTap, enable: true) }
            withLock { _counters.reenabled += 1 }
            log("이벤트 탭이 꺼져서 다시 켬 (\(type == .tapDisabledByTimeout ? "시간 초과" : "사용자 입력"))")
            // 꺼져 있던 동안 이벤트가 탭을 비껴갔을 수 있다. 붙잡은 것은 바로 보내고, 버린 누름의 기록은 지운다
            if !pending.isEmpty { replay() }
            droppedButtons.removeAll()
            hotkeyDownSwallowed = false
            return Unmanaged.passUnretained(event)
        }
        let pid = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
        // 표시는 공개된 값이라 누구나 달 수 있다. Retouch 자신이 보낸 이벤트일 때만 믿는다
        if pid == selfPID { return Unmanaged.passUnretained(event) }
        let now = clock()
        let raw = type.rawValue
        if pid != 0 && pid != selfPID {
            return synthetic(raw, event, pid: pid, now: now)
        }
        if pid == selfPID { return Unmanaged.passUnretained(event) }
        return human(raw, event, now: now)
    }

    // MARK: 합성 입력 (다른 프로세스)

    private func synthetic(_ raw: UInt32, _ event: CGEvent, pid: pid_t, now: Double) -> Unmanaged<CGEvent>? {
        let target = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID))
        let (frozen, cls, fence, front) = withLock { () -> (Bool, SourceClass?, Fence?, pid_t) in
            (_frozen, _classes[pid], _fence, _frontPID)
        }
        if cls == nil {
            withLock { _classes[pid] = .unknown }
            DispatchQueue.main.async { self.onUnknownSource?(pid) }
        }
        let c = cls ?? .unknown
        if c == .agent { withLock { _agentLastInput = now } }

        var block = false
        if frozen { block = true }
        // Retouch 자신(승인 패널 등)을 겨냥한 합성 입력은 언제나 버린다
        if target == selfPID { block = true }
        if !block, let fence, c == .agent {
            block = !allowedByFence(raw, event, fence: fence, front: front)
        }

        if !block { trackSyntheticHolds(raw, event) }
        if !block, c == .agent, raw == CGEventType.mouseMoved.rawValue {
            let loc = event.location
            withLock { _agentLastMove = (loc, now) }
        }
        if c == .agent || block { notifyAgent(raw, event, pid: pid, now: now, blocked: block) }
        if block {
            withLock { _counters.blockedSynthetic += 1 }
            if !dryRun { return nil }
        }
        return Unmanaged.passUnretained(event)
    }

    private func allowedByFence(_ raw: UInt32, _ event: CGEvent, fence: Fence, front: pid_t) -> Bool {
        // 이미 통과시킨 누름의 해제는 언제나 보낸다 (울타리 때문에 키나 버튼이 눌린 채 남지 않게)
        switch raw {
        case 11:
            if syntheticKeys.contains(UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))) { return true }
        case 12:
            let mods = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn])
            if mods.rawValue & ~syntheticFlags.rawValue == 0 { return true }
        default:
            if Self.mouseUp.contains(raw) && syntheticButtons.contains(Self.button(raw)) { return true }
        }
        switch raw {
        case 10, 11, 12:
            if front != fence.pid { return false }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            // ⌘Tab, ⌘Space 같은 전역 단축키는 막는다
            if event.flags.contains(.maskCommand) && (code == 48 || code == 49) { return false }
            return true
        case 5:
            return true
        default:
            let p = event.location
            let top = withLock { _windows.first { $0.frame.contains(p) } }
            return top?.number == fence.windowNumber
        }
    }

    private func trackSyntheticHolds(_ raw: UInt32, _ event: CGEvent) {
        switch raw {
        case 10: syntheticKeys.insert(UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
        case 11: syntheticKeys.remove(UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
        case 12: syntheticFlags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn])
        default:
            if Self.mouseDown.contains(raw) { syntheticButtons.insert(Self.button(raw)) }
            if Self.mouseUp.contains(raw) { syntheticButtons.remove(Self.button(raw)) }
        }
    }

    /// 멈추는 순간 에이전트가 누른 채 둔 키와 버튼을 놓는다
    private func releaseSyntheticHolds() {
        guard !dryRun else { syntheticKeys.removeAll(); syntheticButtons.removeAll(); return }
        let src = CGEventSource(stateID: .privateState)
        func mark(_ e: CGEvent) {
            e.setIntegerValueField(.eventSourceUserData, value: RetouchMarker.userData)
            poster(e, .cghidEventTap)
        }
        for k in syntheticKeys {
            if let e = CGEvent(keyboardEventSource: src, virtualKey: k, keyDown: false) { mark(e) }
        }
        if !syntheticFlags.isEmpty, let e = CGEvent(source: src) {
            e.type = .flagsChanged
            e.flags = []
            mark(e)
        }
        let loc = CGEvent(source: nil)?.location ?? .zero
        for b in syntheticButtons {
            let (t, btn): (CGEventType, CGMouseButton) = b == 0 ? (.leftMouseUp, .left) : b == 1 ? (.rightMouseUp, .right) : (.otherMouseUp, .center)
            if let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: loc, mouseButton: btn) { mark(e) }
        }
        if !syntheticKeys.isEmpty || !syntheticButtons.isEmpty || !syntheticFlags.isEmpty {
            log("멈춤: 눌린 채인 합성 키 \(syntheticKeys.count)개, 버튼 \(syntheticButtons.count)개를 놓음")
        }
        syntheticKeys.removeAll(); syntheticButtons.removeAll(); syntheticFlags = []
    }

    private func notifyAgent(_ raw: UInt32, _ event: CGEvent, pid: pid_t, now: Double, blocked: Bool) {
        let kind: AgentInput.Kind
        if Self.mouseDown.contains(raw) { kind = .click }
        else if raw == 10 { kind = .key }
        else if raw == 22 { kind = .scroll }
        else if raw == 5 || Self.mouseDrag.contains(raw) {
            // 이동은 자주 오므로 솎는다
            if now - lastAgentNotify < 0.05 { return }
            kind = .move
        } else { return }
        lastAgentNotify = now
        let input = AgentInput(pid: pid, kind: kind, location: event.location, time: now, blocked: blocked)
        DispatchQueue.main.async { self.onAgentInput?(input) }
    }

    // MARK: 사람의 입력 (PID 0)

    private func human(_ raw: UInt32, _ event: CGEvent, now: Double) -> Unmanaged<CGEvent>? {
        let hints = currentHints(now)
        let (humanFirst, frozen, agentLast, secureFront, securePIDs, dry) = withLock {
            (_humanFirst, _frozen, _agentLastInput, _secureDialogFront, _securePIDs, _dryRun)
        }
        let pass = Unmanaged.passUnretained(event)
        let swallow: Unmanaged<CGEvent>? = dry ? pass : nil
        checkHumanFirst(raw, event, now: now, enabled: humanFirst && !frozen, agentLast: agentLast)

        // 멈춤 단축키: 누름을 삼켰으면 그 떼기만 삼킨다 (수정 키를 먼저 떼도 짝이 맞게)
        if raw == 10 || raw == 11, let hk = withLock({ _hotkey }), event.getIntegerValueField(.keyboardEventKeycode) == hk.code {
            if raw == 10 {
                let mods: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
                if event.flags.intersection(mods) == hk.flags.intersection(mods) {
                    if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                        DispatchQueue.main.async { self.onFreezeHotkey?() }
                    }
                    hotkeyDownSwallowed = true
                    return swallow
                }
            } else if hotkeyDownSwallowed {
                hotkeyDownSwallowed = false
                return swallow
            }
        }

        // 시스템 제스처 (확대, 회전, Mission Control, 데스크톱 쓸어넘기기): 두 손가락으로 그리는 동안만 버린다.
        // 꼬리를 두지 않는다. 손가락이 셋 이상이 되어 그리기가 끝나면 바로 보낸다
        // (시작 이벤트를 버리면 Dock이 제스처 전체를 무시한다. Magic Trackpad에서 손가락을 차례로 얹을 때 그랬다, 1.0.1)
        if Self.gestureTypes.contains(raw) {
            if hints.suppressGestures && raw != 20 {
                withLock { _counters.droppedScroll += 1 }
                return swallow
            }
            // 그리기가 끝났는데 제스처 탭이 켜져 있으면(힌트가 오래됨) 끈다
            if !hints.suppressGestures { turnOffGestureTapIfOn() }
            return pass
        }

        // 스크롤: 제스처 자세(그리기, 검지 고정 세 손가락)나 손바닥 임시 멈춤 동안 버린다
        if raw == 22 {
            if hints.suppressScroll || hints.palmProvisional {
                scrollSuppressedUntil = now + Self.scrollTail
                momentumSuppressed = true
            }
            let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
            let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
            if now < scrollSuppressedUntil {
                // 끝을 알리는 이벤트는 보낸다. 앱이 스크롤 중인 상태로 남지 않게
                if phase == 4 || phase == 8 || momentum == 3 { return pass }
                withLock { _counters.droppedScroll += 1 }
                return swallow
            }
            if momentumSuppressed {
                // 사람이 새로 스크롤을 시작했다 (손가락이 닿음, 시작)
                if phase == 1 || phase == 128 { momentumSuppressed = false; return pass }
                if momentum == 1 || momentum == 2 {
                    withLock { _counters.droppedScroll += 1 }
                    return swallow
                }
                if momentum == 3 { momentumSuppressed = false }
            }
            return pass
        }

        let isDown = Self.mouseDown.contains(raw), isUp = Self.mouseUp.contains(raw), isDrag = Self.mouseDrag.contains(raw)
        guard isDown || isUp || isDrag || raw == Self.pressure else { return pass }
        let b = Self.button(raw)

        if isDown {
            // 새 누름이면 지난 짝의 기록은 끝난 것이다 (탭이 꺼져 있던 동안 떼기를 못 봤을 수 있다)
            droppedButtons.remove(b)
            relayButtons.remove(b)
            // 보안 대화상자에서는 다시 보낸 클릭이 먹히지 않으므로 붙잡거나 버리지 않는다
            let target = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID))
            if secureFront || securePIDs.contains(target) { return pass }
            if now <= hints.consumeClicksUntil || hints.palmProvisional {
                droppedButtons.insert(b)
                withLock { _counters.droppedClicks += 1 }
                return swallow
            }
            if !relayButtons.isEmpty {
                relay(event)
                relayButtons.insert(b)
                return swallow
            }
            // 이미 붙잡은 클릭이 있으면 순서를 지키려고 뒤에 쌓는다 (두 번 클릭)
            if !pending.isEmpty || hints.holdClicks || hints.holdPress {
                let (hold, press) = withLock { (_holdWindow, _pressWindow) }
                self.hold(event, CGEventType(rawValue: raw)!, now: now, window: hints.holdPress ? press : hold)
                heldButtons.insert(b)
                return swallow
            }
            return pass
        }
        // 떼기, 드래그, 압력: 짝이 된 누름을 따른다
        if raw == Self.pressure {
            if !pending.isEmpty { hold(event, CGEventType(rawValue: raw)!, now: now, window: 0); return swallow }
            if !relayButtons.isEmpty { relay(event); return swallow }
            return droppedButtons.isEmpty ? pass : swallow
        }
        if droppedButtons.contains(b) {
            if isUp { droppedButtons.remove(b) }
            return swallow
        }
        if heldButtons.contains(b) {
            hold(event, CGEventType(rawValue: raw)!, now: now, window: 0)
            if isUp { heldButtons.remove(b) }
            return swallow
        }
        if relayButtons.contains(b) {
            relay(event)
            if isUp { relayButtons.remove(b) }
            return swallow
        }
        return pass
    }

    private func checkHumanFirst(_ raw: UInt32, _ event: CGEvent, now: Double, enabled: Bool, agentLast: Double) {
        guard enabled, now - agentLast < 2.0, now - lastHumanTakeover > 1.0 else { return }
        var significant = false
        switch raw {
        case 5, 6, 7, 27:
            let dx = Double(event.getIntegerValueField(.mouseEventDeltaX)), dy = Double(event.getIntegerValueField(.mouseEventDeltaY))
            if now - humanMove.t > 0.3 { humanMove = (now, 0) }
            humanMove.dist += (dx * dx + dy * dy).squareRoot()
            significant = humanMove.dist > 6
        case 1, 3, 25, 10, 22:
            significant = true
        default:
            break
        }
        guard significant else { return }
        lastHumanTakeover = now
        log("사람 우선: 에이전트가 조작하는 중에 사람 입력")
        DispatchQueue.main.async { self.onHumanTookOver?() }
    }

    // MARK: 붙잡기와 돌려보내기 (탭 스레드)

    private func hold(_ event: CGEvent, _ type: CGEventType, now: Double, window: Double) {
        guard let copy = event.copy() else { return }
        if pending.isEmpty {
            pendingSince = now
            pendingDeadline = now + window
            withLock { _counters.held += 1 }
            scheduleHoldTimer()
        }
        pending.append(Held(event: copy, type: type))
    }

    private func scheduleHoldTimer() {
        guard holdTimer == nil, let rl = runLoop else { return }
        let t = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 0.004, 0.004, 0, 0) { [weak self] _ in
            self?.evaluatePending()
        }
        holdTimer = t
        CFRunLoopAddTimer(rl, t, .commonModes)
    }

    func evaluatePending() {
        guard !pending.isEmpty else { cancelHoldTimer(); return }
        let now = clock()
        let hints = currentHints(now)
        // 붙잡은 뒤에 제스처가 확정되었다
        if hints.consumeClicksUntil >= pendingSince || hints.palmProvisional {
            for b in heldButtons { droppedButtons.insert(b) }
            heldButtons.removeAll()
            withLock { _counters.droppedClicks += 1 }
            pending.removeAll()
            cancelHoldTimer()
            return
        }
        let stillShaped = hints.holdClicks || hints.holdPress
        if now >= pendingDeadline || !stillShaped {
            replay()
        }
    }

    private func replay() {
        let items = pending
        pending.removeAll()
        // 떼기가 아직 오지 않은 버튼은, 남은 이벤트를 다시 보낸 누름과 같은 길로 이어 보낸다
        relayButtons.formUnion(heldButtons)
        heldButtons.removeAll()
        cancelHoldTimer()
        guard !dryRun else { relayButtons.removeAll(); return }
        for h in items {
            h.event.setIntegerValueField(.eventSourceUserData, value: RetouchMarker.userData)
            poster(h.event, .cgSessionEventTap)
        }
        withLock { _counters.replayed += 1 }
    }

    private func relay(_ event: CGEvent) {
        guard !dryRun, let copy = event.copy() else { return }
        copy.setIntegerValueField(.eventSourceUserData, value: RetouchMarker.userData)
        poster(copy, .cgSessionEventTap)
    }

    private func cancelHoldTimer() {
        if let t = holdTimer { CFRunLoopTimerInvalidate(t) }
        holdTimer = nil
    }

    private func onTapThread(_ block: @escaping () -> Void) {
        guard let rl = runLoop else { block(); return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(rl)
    }

    // MARK: 맨 앞 앱과 창 목록

    static let secureBundles: Set<String> = ["com.apple.SecurityAgent", "com.apple.coreautha", "com.apple.LocalAuthentication.UIAgent",
                                             "com.apple.UserNotificationCenter", "com.apple.loginwindow"]

    private func observeFrontApp() {
        let update = { [weak self] in
            guard let self else { return }
            let app = NSWorkspace.shared.frontmostApplication
            let secure = Self.secureBundles.contains(app?.bundleIdentifier ?? "")
            // 보안 대화상자는 맨 앞이 아니어도 클릭을 받을 수 있으므로 받는 쪽 PID로도 가린다
            let securePIDs = Set(NSWorkspace.shared.runningApplications
                .filter { Self.secureBundles.contains($0.bundleIdentifier ?? "") }.map(\.processIdentifier))
            self.withLock { self._frontPID = app?.processIdentifier ?? 0; self._secureDialogFront = secure; self._securePIDs = securePIDs }
        }
        DispatchQueue.main.async(execute: update)
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in update() }
        }
        // 울타리가 있을 때만 창 목록을 자주 새로 읽는다
        Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self, self.fence != nil else { return }
            self.refreshWindows()
        }
    }

    struct WindowBox { var number: Int; var pid: pid_t; var frame: CGRect }

    /// 화면에 보이는 창을 앞에서 뒤 순서로 읽는다. 울타리 창이 사라지면 알린다.
    public func refreshWindows() {
        DispatchQueue.global(qos: .userInteractive).async {
            guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
            var boxes: [WindowBox] = []
            for w in list {
                guard let n = w[kCGWindowNumber as String] as? Int, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                      let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                      let alpha = w[kCGWindowAlpha as String] as? CGFloat, alpha > 0.01 else { continue }
                boxes.append(WindowBox(number: n, pid: pid, frame: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)))
            }
            let fence = self.withLock { () -> Fence? in self._windows = boxes; return self._fence }
            if let fence, !boxes.contains(where: { $0.number == fence.windowNumber }) {
                self.withLock { self._fence = nil }
                self.log("울타리 창이 닫힘")
                DispatchQueue.main.async { self.onFenceLost?() }
            }
        }
    }

    // MARK: 잡일

    @inline(__always) private func withLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(lockPtr); defer { os_unfair_lock_unlock(lockPtr) }
        return body()
    }

    private func log(_ s: String) {
        if let onLog { DispatchQueue.main.async { onLog(s) } }
    }
}

/// TouchKit의 MonoClock과 같은 시계 (CLOCK_UPTIME_RAW). EventGate는 TouchKit에 기대지 않는다.
enum MonoClockGate {
    static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }
}

private let gateCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<EventGate>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
