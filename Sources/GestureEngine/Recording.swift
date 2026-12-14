import Foundation

/// .mtrec 터치 녹화 (JSON Lines). 첫 줄은 meta, 그 뒤는 프레임.
public struct Recording: Sendable {
    public struct Expect: Codable, Sendable, Equatable {
        public var gesture: GestureID
        /// 녹화 시작부터의 초. nil이면 시각은 보지 않는다
        public var at: Double?
        public init(gesture: GestureID, at: Double? = nil) { self.gesture = gesture; self.at = at }
    }

    public struct Meta: Codable, Sendable {
        public var device: String
        public var kind: DeviceKind
        public var familyId: Int?
        public var surfaceMm: [Float]
        /// 양성 녹화는 기대 제스처, 음성 녹화는 빈 배열
        public var expect: [Expect]
        public var note: String?

        public init(device: String, kind: DeviceKind, familyId: Int? = nil, surfaceMm: [Float], expect: [Expect] = [], note: String? = nil) {
            self.device = device; self.kind = kind; self.familyId = familyId; self.surfaceMm = surfaceMm
            self.expect = expect; self.note = note
        }
    }

    struct Line: Codable {
        var meta: Meta?
        var t: Double?
        var c: [C]?
    }

    struct C: Codable {
        var id: Int32
        var x: Float
        var y: Float
        var vx: Float?
        var vy: Float?
        var sz: Float?
        var maj: Float?
        var min: Float?
        var st: Int32
    }

    public var meta: Meta
    public var frames: [TouchFrame]

    public init(meta: Meta, frames: [TouchFrame]) { self.meta = meta; self.frames = frames }

    public static func load(_ url: URL) throws -> Recording {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try parse(text)
    }

    public static func parse(_ text: String) throws -> Recording {
        let dec = JSONDecoder()
        var meta: Meta?
        var frames: [TouchFrame] = []
        for raw in text.split(separator: "\n") where !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            let line = try dec.decode(Line.self, from: Data(raw.utf8))
            if let m = line.meta { meta = m; continue }
            guard let m = meta, let t = line.t else { continue }
            let surface = Vec2(m.surfaceMm[0], m.surfaceMm[1])
            let contacts = (line.c ?? []).map {
                Contact(id: $0.id, state: TouchState(rawValue: $0.st) ?? .touching, position: Vec2($0.x, $0.y),
                        velocity: Vec2($0.vx ?? 0, $0.vy ?? 0), size: $0.sz ?? 1, majorAxis: $0.maj ?? 9, minorAxis: $0.min ?? 8)
            }
            frames.append(TouchFrame(device: DeviceID(m.device), kind: m.kind, time: t, surfaceMM: surface, contacts: contacts))
        }
        guard let m = meta else { throw CocoaError(.fileReadCorruptFile) }
        return Recording(meta: m, frames: frames)
    }

    public func serialized() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        var lines: [String] = []
        if let d = try? enc.encode(Line(meta: meta)) { lines.append(String(decoding: d, as: UTF8.self)) }
        let t0 = frames.first?.time ?? 0
        for f in frames {
            let c = f.contacts.map {
                C(id: $0.id, x: r4($0.position.x), y: r4($0.position.y), vx: r4($0.velocity.x), vy: r4($0.velocity.y),
                  sz: r4($0.size), maj: r4($0.majorAxis), min: r4($0.minorAxis), st: $0.state.rawValue)
            }
            if let d = try? enc.encode(Line(t: ((f.time - t0) * 10000).rounded() / 10000, c: c)) {
                lines.append(String(decoding: d, as: UTF8.self))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 녹화를 엔진에 흘려 나온 확정 제스처와 그 시각
    public func replay(context: EngineContext) -> [(gesture: GestureID, at: Double, event: GestureEvent)] {
        let engine = GestureEngine(context: context)
        let t0 = frames.first?.time ?? 0
        var out: [(GestureID, Double, GestureEvent)] = []
        for f in frames {
            for e in engine.process(f).events where e.phase == .fired || (e.gesture == GestureIDs.drawStroke && e.phase == .ended) {
                out.append((e.gesture, f.time - t0, e))
            }
        }
        return out
    }
}

private func r4(_ v: Float) -> Float { (v * 10000).rounded() / 10000 }
