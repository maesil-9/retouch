import Foundation

/// 한 획 템플릿. 점은 어떤 단위, 위치, 크기여도 되고 y는 위쪽이 +.
public struct StrokeTemplate: Sendable {
    public let id: String
    public let points: [SIMD2<Float>]
    public init(id: String, points: [SIMD2<Float>]) {
        self.id = id
        self.points = points
    }
}

public struct RecognitionResult: Sendable, Equatable {
    public var id: String
    /// 0…1, 1이 완전히 같음
    public var score: Double
    /// 1위와 다른 id 가운데 가장 높은 것
    public var runnerUpID: String?
    public var runnerUpScore: Double
    public var accepted: Bool

    public init(id: String, score: Double, runnerUpID: String?, runnerUpScore: Double, accepted: Bool) {
        self.id = id
        self.score = score
        self.runnerUpID = runnerUpID
        self.runnerUpScore = runnerUpScore
        self.accepted = accepted
    }
}

/// 한 획 문자, 직선 획, 에이전트 기호(✓ ✗ ? □) 인식기. 그리는 법은 BuiltinTemplates.swift의 표에 있다.
///
/// 처리 순서
/// 1. 64점으로 재샘플링해 가볍게 다듬고 32점으로 다시 샘플링한 뒤, 무게중심과 RMS 반지름으로 정규화한다.
/// 2. 거의 곧은 획(현에서 12% 이내로만 벗어나고 앞뒤로 12% 넘게 되돌아가지 않음)은 $P에 넣지 않고
///    시작→끝 각도로 stroke.* 여섯 방향 중 하나로 분류한다 (LineClassifier). $P는 방향을 보지 않고 직선에서는
///    퇴화하기 때문이다. 손떨림에 약한 '현 길이 / 경로 길이' 대신 현에서 벗어난 정도를 본다.
/// 3. 나머지는 $P 점구름 매칭. 각 점에 접선 방향(두 배 각도라 그리는 방향과 무관)을 덧붙여 원과 사각형처럼
///    점 위치만으로는 비슷한 모양을 가르고, 거리에 시작점과 끝점 위치 차이를 조금 더해 방향을 가린다
///    (닫힌 모양과 agent.cross, agent.rect는 방향을 보지 않는다). 1위 근처의 후보는 입력을 ±12°까지 돌려
///    한 번 더 맞춰 본다 (기울여 쓴 글자).
///    여러 각도의 직선 '흡수' 템플릿도 함께 겨루게 해, 직선 판정을 아슬아슬하게 놓친 획이 글자로
///    잘못 받아들여지지 않게 한다. 흡수 템플릿이 1위면 그 획은 직선 이름으로 돌려주되 받아들이지 않는다.
/// 4. 점수 = 1 - 거리 / 0.30 (0…1). 1위 점수가 임계값 이상이고 다른 id인 2위와 minMargin 이상 차이 날 때만
///    accepted. strictIDs(기본 agent.check)는 strictMinScore를 쓰고, agent.check는 순서와 방향 검사
///    (짧은 팔이 먼저 오른쪽 아래로, 긴 팔이 나중에 오른쪽 위로)도 통과해야 한다. $P는 점의 순서를 보지 않기 때문이다.
///    획의 경계 상자 긴 변이 minimumSize(mm)보다 작으면 받아들이지 않는다 (잔떨림).
/// 5. excluded의 id는 1위로도 2위로도 돌려주지 않는다. 직선인데 그 방향이 제외되면 글자로 바꾸지 않고 받아들이지 않는다.
///
/// char.I와 char.X에는 기본 템플릿이 없다. 세로로 내려 긋는 획은 stroke.down이 되고(기본 동작이 char.I와 같은
/// 붙여넣기), 한 번에 그린 X는 agent.cross(거부)가 차지한다. 에이전트 안전 기호를 우선한다.
/// 필요하면 add로 사용자 템플릿을 더할 수 있다.
///
/// recognize는 여러 스레드에서 동시에 불러도 된다. 템플릿 묶음은 잠금 안에서 복사(copy-on-write)해 쓰고,
/// 계산용 버퍼는 호출마다 따로 잡는다. 디버그 빌드에서 한 번에 1~2ms, 릴리스에서 0.2ms 안팎.
public final class CharacterRecognizer: @unchecked Sendable {
    /// 점수 = 1 - 거리 / scoreScale. 거리는 정규화 좌표(RMS 반지름 0.35)에서 (위치, 접선) 점당 가중 평균 거리.
    /// 흔든 템플릿(잡음 2%, 회전 ±8°)의 자기 거리는 대개 0.02~0.04 → 점수 0.87~0.93.
    static let scoreScale: Float = 0.30
    /// 시작점과 끝점 위치 차이(정규화 좌표, 두 점 평균)에 곱해 거리에 더하는 값
    static let endpointWeight: Float = 0.06
    /// 시작점과 끝점이 이만큼 가까운 템플릿은 닫힌 모양으로 보고 끝점 검사를 하지 않는다
    static let closedThreshold: Float = 0.2
    /// 그리는 방향과 시작점을 따지지 않는 id
    static let orderFreeIDs: Set<String> = ["agent.cross", "agent.rect"]
    static let checkID = "agent.check"
    /// ✓의 첫 팔이 내려간 높이가 긴 팔이 올라간 높이의 이 비율에 못 미치면 첫 팔이 짧은 ✓로 본다
    static let clearCheckArmRatio: Float = 0.25
    /// 1위 거리에서 이만큼 안에 있는 id는 정확한 거리를 구하고 회전 보정을 한다
    static let refineWindow: Float = 0.05
    /// 회전 보정 반복 횟수 (ICP)
    static let refineIterations = 1
    /// 회전 보정 한계 (라디안)
    static let maxRotation: Float = 12 * .pi / 180

    public let minimumSize: Float
    private let lock = NSLock()
    private var library: Library

    /// - Parameter minimumSize: 이보다 작은 획(경계 상자 긴 변, 입력 단위 mm)은 받아들이지 않는다.
    public init(templates: [StrokeTemplate] = BuiltinTemplates.all, minimumSize: Float = 6) {
        self.minimumSize = minimumSize
        var lib = Library()
        for t in templates { lib.add(t) }
        library = lib
    }

    /// 템플릿을 더한다. 점이 2개 미만이거나 길이가 0이면 무시한다.
    public func add(_ t: StrokeTemplate) {
        guard let prepared = PreparedTemplate(t) else { return }
        lock.lock()
        library.add(prepared, id: t.id)
        lock.unlock()
    }

    /// 지금 가진 템플릿의 id 목록 (정렬)
    public var templateIDs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return library.ids.sorted()
    }

    /// nil only if the input is unusable (fewer than 2 points / zero length), or every candidate is excluded.
    /// Otherwise returns the best match with accepted=true/false.
    public func recognize(_ points: [SIMD2<Float>], minScore: Double = 0.80, minMargin: Double = 0.06,
                          strictIDs: Set<String> = ["agent.check"], strictMinScore: Double = 0.82,
                          shortArmCheckMinScore: Double = 0.88,
                          excluded: Set<String> = []) -> RecognitionResult? {
        guard let stroke = InputStroke(points) else { return nil }
        lock.lock()
        let lib = library
        lock.unlock()

        let tooSmall = stroke.size < minimumSize
        func result(_ best: (id: String, score: Double), _ runner: (id: String, score: Double)?, reject: Bool) -> RecognitionResult {
            var threshold = strictIDs.contains(best.id) ? strictMinScore : minScore
            // 첫 팔이 짧은 ✓는 / 위로에 갈고리가 붙은 획과 닮았다. 승인 패널에서는 / 위로가 빠지므로 더 높은 점수를 요구한다
            if best.id == Self.checkID && strictIDs.contains(best.id) && stroke.checkArmRatio < Self.clearCheckArmRatio {
                threshold = max(threshold, shortArmCheckMinScore)
            }
            let runnerScore = runner?.score ?? 0
            let accepted = !reject && !tooSmall && best.score >= threshold && best.score - runnerScore >= minMargin
            return RecognitionResult(id: best.id, score: best.score, runnerUpID: runner?.id,
                                     runnerUpScore: runnerScore, accepted: accepted)
        }

        // 1. 직선
        var lineRejected = false
        if stroke.isLine {
            let ranked = LineClassifier.ranked(angle: stroke.angle, deviation: stroke.deviation)
            if !excluded.contains(ranked[0].id) {
                let runner = ranked.dropFirst().first { !excluded.contains($0.id) }
                return result(ranked[0], runner, reject: false)
            }
            // 직선인데 그 방향이 제외됨: 글자로 바꿔 받아들이지 않는다
            lineRejected = true
        }

        // 2. $P
        let lineID = LineClassifier.nearestID(angle: stroke.angle)
        let idCount = lib.ids.count
        let sinkSlot = idCount   // 직선 흡수 템플릿 몫의 칸
        var slotExcluded = lib.ids.map { excluded.contains($0) }
        slotExcluded.append(excluded.contains(lineID))
        var bestByID = [Float](repeating: .infinity, count: idCount + 1)
        var bestTemplate = [Int](repeating: 0, count: idCount + 1)
        var bestAlignment = [CloudMatcher.Alignment](repeating: .init(), count: idCount + 1)
        var first = Float.infinity, second = Float.infinity   // 서로 다른 id의 1, 2위 거리

        lib.packed.withUnsafeBufferPointer { packedBuffer in
            let base = packedBuffer.baseAddress!
            let count = lib.templates.count
            let matcher = CloudMatcher(input: stroke.cloud)
            func slot(_ k: Int) -> Int {
                let s = lib.slots[k]
                return s < 0 ? sinkSlot : s
            }

            // 1단계: 템플릿마다 거리의 하한 + 끝점 벌점
            var bounds = [Float](repeating: .infinity, count: count)
            var penalties = [Float](repeating: 0, count: count)
            var order = [Int]()
            order.reserveCapacity(count)
            var k = 0
            while k < count {
                if !slotExcluded[slot(k)] {
                    let pen = lib.templates[k].endpointPenalty(stroke.cloud)
                    penalties[k] = pen
                    bounds[k] = matcher.lowerBound(template: base + k * CloudMatcher.stride) + pen
                    // 하한이 작은 순서로 끼워 넣는다 (템플릿 수가 적어 삽입 정렬로 충분)
                    var at = order.count
                    order.append(k)
                    while at > 0 && bounds[order[at - 1]] > bounds[k] {
                        order[at] = order[at - 1]
                        at -= 1
                    }
                    order[at] = k
                }
                k += 1
            }

            // 2단계: 하한이 작은 것부터 실제 거리. 1위에서 refineWindow 안에 들거나 2위가 될 수 없으면 건너뛴다.
            for k in order {
                let s = slot(k)
                let cutoff = max(second, first + Self.refineWindow)
                let limit = min(bestByID[s], cutoff)
                if bounds[k] >= limit { continue }
                let pen = penalties[k]
                let d = matcher.distance(template: base + k * CloudMatcher.stride, limit: limit - pen) + pen
                // limit 이상이면 중간에 그만둔 값이라 실제 거리가 아니다 (어차피 쓸 일이 없다)
                if d < limit {
                    bestByID[s] = d
                    bestTemplate[s] = k
                    bestAlignment[s] = matcher.lastAlignment
                    first = .infinity
                    second = .infinity
                    for v in bestByID {
                        if v < first { second = first; first = v } else if v < second { second = v }
                    }
                }
            }

            // 3단계: 1위에서 refineWindow 안의 id마다 가장 가까운 템플릿에 맞춰 입력을 조금 돌려 본다
            // (±maxRotation, ICP 한 걸음). $P는 회전에 민감해서, 살짝 기울여 쓴 글자가 점수를 많이 잃지 않게 한다.
            // 가까운 후보 모두에게 같은 기회를 주므로 1, 2위 차이는 공정하게 유지된다. 창 밖의 2위는 회전으로 얻을 수 있는
            // 거리(보통 0.03 미만)보다 멀리 있어 받아들임 판단이 바뀌지 않는다.
            let window = first + Self.refineWindow
            for s in 0..<bestByID.count where bestByID[s].isFinite && bestByID[s] <= window {
                let k = bestTemplate[s]
                let t = base + k * CloudMatcher.stride
                var current = matcher
                var alignment = bestAlignment[s]
                var angle: Float = 0
                for _ in 0..<Self.refineIterations {
                    let step = current.alignmentAngle(template: t, alignment)
                    let next = max(-Self.maxRotation, min(Self.maxRotation, angle + step))
                    if abs(next - angle) < 0.002 { break }
                    angle = next
                    let rotated = stroke.cloud.rotated(by: angle)
                    let pen = lib.templates[k].endpointPenalty(rotated)
                    current = CloudMatcher(input: rotated)
                    let d = current.distance(template: t, limit: bestByID[s] - pen) + pen
                    if d >= bestByID[s] { break }
                    bestByID[s] = d
                    alignment = current.lastAlignment
                }
            }
        }

        // 순위
        var bestSlot = -1, runnerSlot = -1
        for (slot, v) in bestByID.enumerated() where v.isFinite {
            if bestSlot < 0 || v < bestByID[bestSlot] {
                runnerSlot = bestSlot
                bestSlot = slot
            } else if runnerSlot < 0 || v < bestByID[runnerSlot] {
                runnerSlot = slot
            }
        }
        guard bestSlot >= 0 else { return nil }
        func entry(_ slot: Int) -> (id: String, score: Double) {
            let id = slot == sinkSlot ? lineID : lib.ids[slot]
            return (id, Self.score(distance: bestByID[slot]))
        }
        let best = entry(bestSlot)
        let runner: (id: String, score: Double)? = runnerSlot >= 0 ? entry(runnerSlot) : nil
        let vetoCheck = best.id == Self.checkID && !stroke.checkShapeOK
        return result(best, runner, reject: lineRejected || bestSlot == sinkSlot || vetoCheck)
    }

    static func score(distance d: Float) -> Double {
        Double(min(1, max(0, 1 - d / scoreScale)))
    }
}

/// 준비된 템플릿 (재샘플링, 정규화, 끝점 방식)
struct PreparedTemplate: Sendable {
    enum EndpointMode: Sendable {
        /// 시작점과 끝점이 템플릿과 같아야 한다
        case directional
        /// 거꾸로 그려도 된다 (직선 흡수 템플릿)
        case reversible
        /// 따지지 않는다 (닫힌 모양, 순서 무관 id)
        case none
    }

    let cloud: NormalizedCloud
    let mode: EndpointMode

    init?(_ t: StrokeTemplate, mode forced: EndpointMode? = nil) {
        guard let p = Geometry.prepare(t.points) else { return nil }
        cloud = p.cloud
        if let forced {
            mode = forced
        } else if CharacterRecognizer.orderFreeIDs.contains(t.id) {
            mode = .none
        } else {
            let dx = cloud.endX - cloud.startX, dy = cloud.endY - cloud.startY
            mode = (dx * dx + dy * dy).squareRoot() < CharacterRecognizer.closedThreshold ? .none : .directional
        }
    }

    func endpointPenalty(_ input: NormalizedCloud) -> Float {
        func dist(_ ax: Float, _ ay: Float, _ bx: Float, _ by: Float) -> Float {
            let dx = ax - bx, dy = ay - by
            return (dx * dx + dy * dy).squareRoot()
        }
        switch mode {
        case .none:
            return 0
        case .directional:
            let d = (dist(input.startX, input.startY, cloud.startX, cloud.startY)
                     + dist(input.endX, input.endY, cloud.endX, cloud.endY)) / 2
            return d * CharacterRecognizer.endpointWeight
        case .reversible:
            let f = dist(input.startX, input.startY, cloud.startX, cloud.startY)
                + dist(input.endX, input.endY, cloud.endX, cloud.endY)
            let r = dist(input.startX, input.startY, cloud.endX, cloud.endY)
                + dist(input.endX, input.endY, cloud.startX, cloud.startY)
            return min(f, r) / 2 * CharacterRecognizer.endpointWeight
        }
    }
}

/// 템플릿 묶음. 인식할 때 잠금 안에서 통째로 복사해 쓴다 (배열은 copy-on-write).
/// 직선 흡수 템플릿을 맨 앞에 두고(slot -1), 점 좌표는 packed 배열 하나에 이어 붙여 디버그 빌드에서도 빨리 훑는다.
struct Library: Sendable {
    var templates: [PreparedTemplate] = []
    /// 템플릿마다 ids의 번호. 직선 흡수 템플릿은 -1
    var slots: [Int] = []
    var packed: [Float] = []
    var ids: [String] = []
    private var indexOf: [String: Int] = [:]

    init() {
        for sink in Sinks.all { append(sink, slot: -1) }
    }

    mutating func add(_ t: StrokeTemplate) {
        guard let p = PreparedTemplate(t) else { return }
        add(p, id: t.id)
    }

    mutating func add(_ prepared: PreparedTemplate, id: String) {
        let slot: Int
        if let i = indexOf[id] {
            slot = i
        } else {
            slot = ids.count
            indexOf[id] = ids.count
            ids.append(id)
        }
        append(prepared, slot: slot)
    }

    private mutating func append(_ p: PreparedTemplate, slot: Int) {
        templates.append(p)
        slots.append(slot)
        packed += p.cloud.packed
    }
}

/// 직선 흡수 템플릿. 0°부터 22.5° 간격 8방향. 방향은 보지 않는다 (id는 입력의 각도로 정한다).
enum Sinks {
    static let all: [PreparedTemplate] = (0..<8).compactMap { k in
        let a = Float(k) * 22.5 * .pi / 180
        let t = StrokeTemplate(id: "_line", points: [SIMD2(0, 0), SIMD2(cos(a), sin(a))])
        return PreparedTemplate(t, mode: .reversible)
    }
}
