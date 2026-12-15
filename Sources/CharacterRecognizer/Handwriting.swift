import Foundation

/// 사람이 학습시킨 글씨 한 개. 인식기에는 같은 id의 템플릿으로 더해진다. 점은 트랙패드 mm, y가 위쪽.
public struct HandwritingSample: Codable, Sendable, Equatable {
    public var id: String
    /// [x, y] 목록 (0.1mm로 반올림)
    public var points: [[Float]]
    public var added: Date

    public init(id: String, points: [SIMD2<Float>], added: Date = Date()) {
        self.id = id
        self.points = points.map { [($0.x * 10).rounded() / 10, ($0.y * 10).rounded() / 10] }
        self.added = added
    }

    public var stroke: [SIMD2<Float>] {
        points.compactMap { $0.count >= 2 && $0[0].isFinite && $0[1].isFinite ? SIMD2($0[0], $0[1]) : nil }
    }
}

/// 학습한 글씨 묶음 (Application Support/Retouch/handwriting.json)
public struct HandwritingBook: Codable, Sendable, Equatable {
    public var version = 1
    public var samples: [HandwritingSample] = []

    /// 글자 하나에 남기는 최대 개수. 넘으면 오래된 것부터 지운다
    public static let maxPerID = 12
    /// 한 획의 최대 점 수 (손으로 고친 파일 대비)
    public static let maxPoints = 2000

    /// 학습할 수 있는 id. 곧은 획(stroke.*)은 방향으로 가르므로 학습할 것이 없다.
    /// char.I는 세로 획이 ↓ 획이 되고, char.X는 한 획 X를 에이전트 거부(agent.cross)가 차지해 뺀다.
    public static let trainableIDs: [String] = "ABCDEFGHJKLMNOPQRSTUVWYZ".map { "char.\($0)" }
        + ["agent.check", "agent.cross", "agent.question", "agent.rect"]

    public static func isTrainable(_ id: String) -> Bool { trainableIDs.contains(id) }

    public init(samples: [HandwritingSample] = []) {
        self.samples = samples
    }

    public func samples(for id: String) -> [HandwritingSample] { samples.filter { $0.id == id } }

    public var templates: [StrokeTemplate] { samples.map { StrokeTemplate(id: $0.id, points: $0.stroke) } }

    /// 더한다. 글자마다 최근 maxPerID개만 남긴다
    public mutating func add(_ new: [HandwritingSample]) {
        samples += new
        var kept: [HandwritingSample] = []
        var count: [String: Int] = [:]
        for s in samples.sorted(by: { $0.added > $1.added }) {
            let n = count[s.id, default: 0]
            guard n < Self.maxPerID else { continue }
            count[s.id] = n + 1
            kept.append(s)
        }
        samples = kept.sorted { ($0.id, $0.added) < ($1.id, $1.added) }
    }

    public mutating func remove(id: String) {
        samples.removeAll { $0.id == id }
    }

    /// 파일에서 읽은 묶음을 그대로 믿지 않는다: 학습할 수 없는 id, 망가진 획, 다른 글자와 너무 비슷한 획은 뺀다.
    /// 학습 창을 거치지 않고 파일을 고쳐도 인식기가 받아들이는 글씨는 학습 창과 같은 검사를 통과한 것뿐이다.
    public func sanitized(minimumSize: Float = 6) -> HandwritingBook {
        var candidates = samples.filter {
            Self.isTrainable($0.id) && $0.points.count >= 2 && $0.points.count <= Self.maxPoints && $0.stroke.count == $0.points.count
        }
        var limited = HandwritingBook()
        limited.add(candidates)
        candidates = limited.samples
        let recognizer = CharacterRecognizer(templates: BuiltinTemplates.all + HandwritingBook(samples: candidates).templates,
                                             minimumSize: minimumSize)
        return HandwritingBook(samples: candidates.filter { recognizer.verifyHandwriting($0.stroke, as: $0.id) == .ok })
    }
}

/// 학습할 글씨 검사 결과
public enum HandwritingVerdict: Equatable, Sendable {
    case ok
    /// 점이 너무 적거나 길이가 0
    case unusable
    /// 너무 작다 (잔떨림으로 본다)
    case tooSmall
    /// 거의 곧은 선. 곧은 획은 방향 획으로 먼저 갈라 글자 템플릿까지 가지 않는다
    case straightLine
    /// ✓의 순서와 방향 검사를 통과하지 못했다 (짧은 팔이 먼저 오른쪽 아래로, 긴 팔이 나중에 오른쪽 위로)
    case checkShape
    /// 다른 글자나 방향 획과 너무 비슷하다. 더하면 그 글자를 이 글자로 잘못 읽게 된다
    case tooClose(id: String, score: Double)
}

extension CharacterRecognizer {
    /// 학습할 글씨가 다른 id와 이 점수 이상으로 닮으면 받지 않는다 (받아들임 기준 0.80보다 조금 낮게 둔다)
    public static let trainingConflictScore = 0.75

    /// 이 획을 id의 내 글씨로 더해도 되는지. 다른 id와의 비교에는 지금 가진 템플릿(기본과 다른 글자의 내 글씨)을 쓴다
    public func verifyHandwriting(_ points: [SIMD2<Float>], as id: String) -> HandwritingVerdict {
        guard let stroke = InputStroke(points) else { return .unusable }
        if stroke.size < minimumSize { return .tooSmall }
        if stroke.isLine { return .straightLine }
        if id == Self.checkID && !stroke.checkShapeOK { return .checkShape }
        if let r = recognize(points, minScore: 0, minMargin: 0, strictMinScore: 0, excluded: [id]),
           r.score >= Self.trainingConflictScore {
            return .tooClose(id: r.id, score: r.score)
        }
        return .ok
    }
}
