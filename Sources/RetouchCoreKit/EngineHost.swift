import CoreGraphics
import Foundation
import GestureEngine
import RetouchConfig
import RetouchIPC
import TouchKit

/// 원시 터치를 엔진에 넣고, EventGate에 힌트를 넘기고, 시각화와 녹화를 맡는다.
/// process는 MultitouchSupport 콜백 스레드에서 불린다. 엔진은 잠금 안에서만 만진다.
final class EngineHost: @unchecked Sendable {
    private let lock = NSLock()
    private let engine = GestureEngine()
    private var lastFrames: [DeviceID: TouchFrame] = [:]
    private var recentNames: [String] = []
    private var recording: Recorder?

    /// 메인 스레드에서 불린다
    var onEvents: (([GestureEvent]) -> Void)?
    var onHints: ((GateHints) -> Void)?

    struct Recorder {
        var device: DeviceID?
        var frames: [TouchFrame] = []
        var expect: [String]
        var note: String?
        var started = Date()
    }

    /// 장치가 빠지면 그 장치의 상태와 힌트를 버리고, 합친 힌트를 다시 넘긴다
    func removed(device: DeviceID) {
        lock.lock()
        engine.reset(device: device)
        lastFrames[device] = nil
        onHints?(engine.mergedHints)
        lock.unlock()
    }

    func setContext(_ update: (inout EngineContext) -> Void) {
        lock.lock(); update(&engine.context); lock.unlock()
    }

    var context: EngineContext {
        lock.lock(); defer { lock.unlock() }
        return engine.context
    }

    func process(_ frame: TouchFrame) {
        lock.lock()
        if frame.kind == .magicMouse {
            engine.context.mouseButtonDown = CGEventSource.buttonState(.combinedSessionState, button: .left)
        }
        let out = engine.process(frame)
        lastFrames[frame.device] = frame
        if recording != nil {
            // 제자리에서 고친다 (복사하면 프레임마다 배열 전체가 복사된다)
            if recording!.device == nil, !frame.contacts.isEmpty { recording!.device = frame.device }
            if recording!.device == frame.device || recording!.device == nil { recording!.frames.append(frame) }
            // 녹화는 2분까지
            let cap = 120 * 125
            if recording!.frames.count > cap + 1000 { recording!.frames.removeFirst(recording!.frames.count - cap) }
        }
        for e in out.events where e.phase == .fired || e.phase == .ended {
            recentNames.append("\(e.gesture.raw) \(e.phase.rawValue)")
        }
        if recentNames.count > 30 { recentNames.removeFirst(recentNames.count - 30) }
        // 잠금 안에서 넘겨야 늦게 계산한 힌트가 새 힌트를 덮지 않는다 (EventGate의 잠금은 이 잠금을 잡지 않는다)
        onHints?(out.hints)
        lock.unlock()

        if !out.events.isEmpty {
            let events = out.events
            DispatchQueue.main.async { self.onEvents?(events) }
        }
    }

    func reset(device: DeviceID) {
        lock.lock(); engine.reset(device: device); lastFrames[device] = nil; lock.unlock()
    }

    // MARK: 시각화

    func visualizer(devices: [TouchDevice]) -> VisualizerSnapshot {
        lock.lock(); defer { lock.unlock() }
        let p = engine.context.params
        let now = MonoClock.now()
        var out: [VisualizerSnapshot.Device] = []
        for d in devices {
            guard let f = lastFrames[d.id] else {
                out.append(.init(id: d.id.raw, kind: d.kind.rawValue, surfaceMM: [d.surfaceMM.x, d.surfaceMM.y], touches: []))
                continue
            }
            let tracked = Dictionary(uniqueKeysWithValues: engine.tracked(d.id).map { ($0.id, $0) })
            let stale = now - f.time > 0.25
            let touches: [VisualizerSnapshot.Touch] = stale ? [] : f.contacts.filter { $0.state.isTouching }.map { c in
                let t = tracked[c.id]
                return .init(id: c.id, x: c.position.x, y: c.position.y, size: c.size,
                             fixed: t?.isFixed(at: f.time, p) ?? false, palm: t?.isPalm ?? false)
            }
            out.append(.init(id: d.id.raw, kind: d.kind.rawValue, surfaceMM: [d.surfaceMM.x, d.surfaceMM.y], touches: touches))
        }
        let h = engine.mergedHints
        var hints: [String] = []
        if h.holdClicks { hints.append(String(localized: "클릭 붙잡기")) }
        if h.holdPress { hints.append(String(localized: "누름 붙잡기")) }
        if h.suppressScroll { hints.append(String(localized: "스크롤 막기")) }
        if h.suppressGestures { hints.append(String(localized: "시스템 제스처 막기")) }
        if h.palmProvisional { hints.append(String(localized: "손바닥 임시 멈춤")) }
        if h.consumeClicksUntil > now { hints.append(String(localized: "클릭 버리기")) }
        return VisualizerSnapshot(devices: out, events: recentNames, hints: hints)
    }

    // MARK: 녹화

    var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return recording != nil }

    func startRecording(expect: [String], note: String?) {
        lock.lock(); recording = Recorder(expect: expect, note: note); lock.unlock()
    }

    /// 저장한 경로. 프레임이 없으면 nil
    func stopRecording(devices: [TouchDevice]) -> String? {
        lock.lock(); let r = recording; recording = nil; lock.unlock()
        guard let r, let first = r.frames.first else { return nil }
        let dev = devices.first { $0.id == first.device }
        let t0 = first.time
        let frames = r.frames.map { TouchFrame(device: $0.device, kind: $0.kind, time: $0.time - t0, surfaceMM: $0.surfaceMM, contacts: $0.contacts) }
        let meta = Recording.Meta(device: first.device.raw, kind: first.kind, familyId: dev?.familyID,
                                  surfaceMm: [first.surfaceMM.x, first.surfaceMM.y],
                                  expect: r.expect.map { Recording.Expect(gesture: GestureID($0)) }, note: r.note)
        let rec = Recording(meta: meta, frames: frames)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let name = (r.expect.first.map { $0 + "-" } ?? "") + fmt.string(from: r.started) + ".mtrec"
        let url = RetouchPaths.recordings.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try rec.serialized().write(to: url, atomically: true, encoding: .utf8)
            return url.path
        } catch {
            return nil
        }
    }
}
