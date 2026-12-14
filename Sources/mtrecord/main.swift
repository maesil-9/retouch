import AppKit
import Foundation
import GestureEngine
import TouchKit

// mtrecord: 원시 터치를 .mtrec로 녹화하고, 녹화를 엔진에 흘려 결과를 본다.
// 녹화 재생은 개발 도구에만 있다 (릴리스 앱에는 넣지 않는다).

func usage() -> Never {
    print("""
    사용법:
      mtrecord devices                       장치 목록
      mtrecord record [--seconds N] [--expect 제스처[@초]] [--out 파일] [--note 글]
      mtrecord replay 파일... [--only 제스처,...] [--progress] [--hints]
    """)
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { usage() }
args.removeFirst()

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

switch cmd {
case "devices":
    let hub = TouchHub.shared
    hub.onLog = { print($0) }
    guard hub.start() else { print(hub.loadError ?? "실패"); exit(1) }
    for d in hub.devices {
        print("\(d.id)\t\(d.kind.rawValue)\t\(d.transport)\tFamily \(d.familyID)\t\(d.surfaceMM.x)×\(d.surfaceMM.y)mm")
    }

case "record":
    let seconds = Double(option("--seconds") ?? "10") ?? 10
    let out = option("--out") ?? "rec-\(Int(Date().timeIntervalSince1970)).mtrec"
    let note = option("--note")
    var expects: [Recording.Expect] = []
    while let e = option("--expect") {
        let parts = e.split(separator: "@")
        expects.append(Recording.Expect(gesture: GestureID(String(parts[0])), at: parts.count > 1 ? Double(parts[1]) : nil))
    }
    let hub = TouchHub.shared
    let lock = NSLock()
    var frames: [TouchFrame] = []
    hub.onFrame = { f in lock.lock(); frames.append(f); lock.unlock() }
    guard hub.start() else { print(hub.loadError ?? "실패"); exit(1) }
    print("\(seconds)초 동안 녹화합니다…")
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        hub.stop()
        lock.lock(); let fs = frames; lock.unlock()
        guard let first = fs.first else { print("프레임 없음"); exit(1) }
        let dev = hub.devices.first { $0.id == first.device }
        let meta = Recording.Meta(device: first.device.raw, kind: first.kind, familyId: dev?.familyID,
                                  surfaceMm: [first.surfaceMM.x, first.surfaceMM.y], expect: expects, note: note)
        let rec = Recording(meta: meta, frames: fs.filter { $0.device == first.device })
        try? rec.serialized().write(toFile: out, atomically: true, encoding: .utf8)
        print("저장: \(out) (\(rec.frames.count) 프레임)")
        exit(0)
    }
    RunLoop.main.run()

case "replay":
    let only = option("--only").map { Set($0.split(separator: ",").map { GestureID(String($0)) }) }
    let progress = flag("--progress")
    let showHints = flag("--hints")
    guard !args.isEmpty else { usage() }
    var ctx = EngineContext()
    ctx.enabled = only ?? Set(GestureCatalog.all.map(\.id))
    for path in args {
        do {
            let rec = try Recording.load(URL(fileURLWithPath: path))
            print("== \(path) (\(rec.frames.count) 프레임, 기대 \(rec.meta.expect.map(\.gesture.raw)))")
            let engine = GestureEngine(context: ctx)
            let t0 = rec.frames.first?.time ?? 0
            var last = GateHints()
            for f in rec.frames {
                let out = engine.process(f)
                if showHints {
                    let h = out.hints
                    func diff(_ name: String, _ a: Bool, _ b: Bool) {
                        if a != b {
                            let fingers = f.contacts.filter { $0.state.isTouching }
                            let xs = fingers.map { String(format: "%.0f,%.0f", $0.position.x * f.surfaceMM.x, $0.position.y * f.surfaceMM.y) }
                            print(String(format: "  %8.3f  힌트 %@ %@ (접촉 %d: %@)", f.time - t0, name, b ? "켜짐" : "꺼짐", fingers.count, xs.joined(separator: " ")))
                        }
                    }
                    diff("스크롤 막기", last.suppressScroll, h.suppressScroll)
                    diff("시스템 제스처 막기", last.suppressGestures, h.suppressGestures)
                    diff("손바닥 임시", last.palmProvisional, h.palmProvisional)
                    diff("클릭 붙잡기", last.holdClicks, h.holdClicks)
                    diff("누름 붙잡기", last.holdPress, h.holdPress)
                    last = h
                }
                for e in out.events where progress || e.phase == .fired || e.phase == .ended {
                    let extra = e.stroke.isEmpty ? "" : " 획 \(e.stroke.count)점"
                    print(String(format: "  %8.3f  %@ %@%@", f.time - t0, e.gesture.raw, e.phase.rawValue, extra))
                }
            }
        } catch {
            print("읽기 실패 \(path): \(error)")
        }
    }

default:
    usage()
}
