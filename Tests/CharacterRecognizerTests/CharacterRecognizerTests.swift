import Foundation
import Testing
@testable import CharacterRecognizer

/// 테스트 전체가 같이 쓰는 인식기. 병렬로 도는 테스트들이 동시에 recognize를 부르므로 스레드 안전성도 함께 확인된다.
let shared = CharacterRecognizer()

private func templates(_ id: String) -> [StrokeTemplate] {
    BuiltinTemplates.all.filter { $0.id == id }
}

private func perturbed(_ id: String, count: Int, seed: UInt64) -> [[SIMD2<Float>]] {
    var rng = SeededRNG(seed: seed)
    let ts = templates(id)
    return (0..<count).map { k in StrokeSynth.perturb(ts[k % ts.count].points, rng: &rng) }
}

@Suite("템플릿")
struct TemplateTests {
    @Test("기본 템플릿 id")
    func builtinIDs() {
        let ids = Set(BuiltinTemplates.all.map(\.id))
        for c in "ABCDEFGHJKLMNOPQRSTUVWYZ" {
            #expect(ids.contains("char.\(c)"), "char.\(c)")
        }
        // I는 stroke.down, X는 agent.cross가 차지한다
        #expect(!ids.contains("char.I"))
        #expect(!ids.contains("char.X"))
        for id in ["agent.check", "agent.cross", "agent.question", "agent.rect"] {
            #expect(ids.contains(id))
        }
        // 직선은 템플릿이 아니라 LineClassifier가 맡는다
        #expect(ids.allSatisfy { !$0.hasPrefix("stroke.") })
    }

    @Test("깨끗한 템플릿은 직선으로 판정되지 않고 자기 자신으로 인식된다")
    func cleanTemplates() throws {
        for t in BuiltinTemplates.all {
            let scaled = t.points.map { $0 * 30 + SIMD2(40, 40) }
            let stroke = try #require(InputStroke(scaled))
            #expect(!stroke.isLine, "\(t.id) 직선으로 판정됨")
            let r = try #require(shared.recognize(scaled))
            #expect(r.id == t.id && r.accepted, "\(t.id) → \(r)")
        }
    }

    /// 크기 0.5~2배, 이동, 회전 ±8°, 크기의 2% 잡음, 고르지 않은 샘플링, 0.4mm 안쪽 점 버리기를 거친 50번 중 90% 이상
    @Test("흔든 템플릿도 자기 자신으로 받아들여진다", arguments: BuiltinTemplates.all.indices)
    func perturbedTemplate(index: Int) {
        let t = BuiltinTemplates.all[index]
        var rng = SeededRNG(seed: 1000 + UInt64(index))
        var hits = 0
        var misses: [String] = []
        for _ in 0..<50 {
            let pts = StrokeSynth.perturb(t.points, rng: &rng)
            guard let r = shared.recognize(pts) else {
                misses.append("nil")
                continue
            }
            if r.id == t.id && r.accepted {
                hits += 1
            } else {
                misses.append("\(r.id) \(String(format: "%.2f", r.score)) vs \(r.runnerUpID ?? "-") \(String(format: "%.2f", r.runnerUpScore))")
            }
        }
        #expect(hits >= 45, "\(t.id)#\(index): \(hits)/50, \(misses.prefix(5))")
    }
}

@Suite("직선")
struct LineTests {
    static let directions: [(id: String, angle: Float)] = [
        ("stroke.right", 0), ("stroke.slashUp", 45), ("stroke.up", 90),
        ("stroke.left", 180), ("stroke.slashDown", 225), ("stroke.down", 270),
    ]

    @Test("여섯 방향", arguments: 0..<6)
    func direction(_ k: Int) throws {
        let (id, center) = Self.directions[k]
        let spread: Float = id.contains("slash") ? 14 : 18
        var rng = SeededRNG(seed: 77 + UInt64(k))
        for i in 0..<40 {
            let angle = center + rng.uniform(-spread, spread)
            let pts = StrokeSynth.line(angleDegrees: angle, length: rng.uniform(12, 70), rng: &rng)
            let r = try #require(shared.recognize(pts))
            #expect(r.id == id && r.accepted, "#\(i) \(angle)° → \(r)")
            #expect(r.score >= 0.9)
        }
    }

    @Test("정해지지 않은 대각선과 칸 경계는 받아들이지 않는다")
    func ambiguousAngles() throws {
        var rng = SeededRNG(seed: 5)
        // 왼쪽 위(135°)와 오른쪽 아래(315°) 대각선
        for angle: Float in [130, 135, 140, 310, 315, 320] {
            let r = try #require(shared.recognize(StrokeSynth.line(angleDegrees: angle, length: 40, rng: &rng)))
            #expect(!r.accepted, "\(angle)° → \(r)")
        }
        // 칸 경계 위 (위와 / 위로 사이 65°, 오른쪽과 / 위로 사이 25°): 깨끗한 직선
        for angle: Float in [25, 65, 205, 245] {
            let a = angle * .pi / 180
            let pts = (0...30).map { SIMD2<Float>(cos(a), sin(a)) * Float($0) + SIMD2(50, 50) }
            let r = try #require(shared.recognize(pts))
            #expect(!r.accepted, "\(angle)° → \(r)")
        }
    }

    @Test("살짝 휜 획과 끝이 조금 꺾인 획도 직선")
    func nearlyStraight() throws {
        // 현 길이의 6% 휜 아래로 긋기
        let bowed = (0...40).map { i -> SIMD2<Float> in
            let t = Float(i) / 40
            return SIMD2(50 + 0.06 * 40 * sin(t * .pi), 80 - 40 * t)
        }
        let r1 = try #require(shared.recognize(bowed))
        #expect(r1.id == "stroke.down" && r1.accepted)
        // 오른쪽으로 긋다 끝에서 살짝 위로 튐 (떼는 순간의 갈고리)
        var hook = (0...40).map { SIMD2<Float>(20 + Float($0), 40) }
        hook += (1...3).map { SIMD2<Float>(60 + Float($0) * 0.5, 40 + Float($0)) }
        let r2 = try #require(shared.recognize(hook))
        #expect(r2.id == "stroke.right" && r2.accepted)
    }

    @Test("되짚어 돌아오는 획은 직선이 아니다")
    func backAndForth() throws {
        let pts = (0...30).map { SIMD2<Float>(50, 40 + Float($0)) } + (0...20).map { SIMD2<Float>(50.5, 70 - Float($0)) }
        let stroke = try #require(InputStroke(pts))
        #expect(!stroke.isLine)
    }
}

@Suite("에이전트 기호")
struct AgentTests {
    static let approvalExclusions: Set<String> = ["char.V", "stroke.slashUp", "char.L"]

    @Test("✓와 V, / 위로, L을 서로 혼동하지 않는다")
    func checkVersusLookalikes() throws {
        // ✓ → V, / 위로, L로 받아들여지지 않는다
        for pts in perturbed("agent.check", count: 120, seed: 21) {
            let r = try #require(shared.recognize(pts))
            if r.accepted { #expect(r.id == "agent.check", "\(r)") }
        }
        // V, L → ✓로 받아들여지지 않는다
        for id in ["char.V", "char.L"] {
            for pts in perturbed(id, count: 100, seed: 22) {
                let r = try #require(shared.recognize(pts))
                #expect(!(r.accepted && r.id == "agent.check"), "\(id) → \(r)")
                if r.accepted { #expect(r.id == id, "\(id) → \(r)") }
            }
        }
        // / 위로 → 직선, ✓ 아님
        var rng = SeededRNG(seed: 23)
        for _ in 0..<100 {
            let pts = StrokeSynth.line(angleDegrees: rng.uniform(32, 58), length: rng.uniform(15, 60), rng: &rng)
            let r = try #require(shared.recognize(pts))
            #expect(r.id == "stroke.slashUp" && r.accepted, "\(r)")
        }
    }

    @Test("승인 패널이 떠 있을 때(V, / 위로 제외) V 비슷한 획이 ✓가 되지 않는다")
    func approvalPanelExclusions() throws {
        var rng = SeededRNG(seed: 31)
        var inputs = perturbed("char.V", count: 100, seed: 32)
        inputs += (0..<100).map { _ in
            StrokeSynth.line(angleDegrees: rng.uniform(20, 70), length: rng.uniform(15, 60), rng: &rng)
        }
        // 첫 팔이 아주 짧아 / 위로에 가까운 ✓
        inputs += (0..<50).map { _ in
            var p = Perturbation()
            p.rotationDegrees = 4
            return StrokeSynth.perturb([SIMD2(0, 0.12), SIMD2(0.06, 0), SIMD2(0.7, 1)], p, rng: &rng)
        }
        for pts in inputs {
            let r = try #require(shared.recognize(pts, excluded: Self.approvalExclusions))
            #expect(!Self.approvalExclusions.contains(r.id))
            #expect(r.runnerUpID.map { !Self.approvalExclusions.contains($0) } ?? true)
            #expect(!(r.accepted && r.id == "agent.check"), "\(r)")
        }
    }

    @Test("제외한 id는 1위로도 2위로도 나오지 않는다")
    func exclusionsNeverReturned() throws {
        let all = Set(BuiltinTemplates.all.map(\.id)).union(LineClassifier.ids)
        var rng = SeededRNG(seed: 41)
        for t in BuiltinTemplates.all {
            let pts = StrokeSynth.perturb(t.points, rng: &rng)
            // 자기 자신과 무작위 몇 개를 뺀다
            var excluded: Set<String> = [t.id]
            for id in all where rng.uniform(0, 1) < 0.3 { excluded.insert(id) }
            let r = try #require(shared.recognize(pts, excluded: excluded))
            #expect(!excluded.contains(r.id), "\(t.id): \(r)")
            #expect(r.runnerUpID.map { !excluded.contains($0) } ?? true, "\(t.id): \(r)")
        }
        // 직선인데 그 방향이 제외되면 다른 id로 받아들이지 않는다
        let down = (0...30).map { SIMD2<Float>(50, 80 - Float($0)) }
        let r = try #require(shared.recognize(down, excluded: ["stroke.down"]))
        #expect(r.id != "stroke.down" && !r.accepted)
        // 모두 제외하면 nil
        #expect(shared.recognize(down, excluded: all) == nil)
    }

    @Test("✓는 0.82, 첫 팔이 짧은 ✓는 0.88을 넘어야 받아들인다")
    func strictThreshold() throws {
        // 일부러 엉성하게 그린 ✓를 점수 구간과 첫 팔 길이로 나눠 본다
        var rng = SeededRNG(seed: 51)
        var p = Perturbation()
        p.noise = 0.04
        p.rotationDegrees = 14
        let ts = templates("agent.check")
        var below = 0, between = 0, shortArm = 0
        for k in 0..<4000 where below < 5 || between < 5 || shortArm < 5 {
            let pts = StrokeSynth.perturb(ts[k % ts.count].points, p, rng: &rng)
            guard let r = shared.recognize(pts), r.id == "agent.check", r.score - r.runnerUpScore >= 0.06,
                  let s = InputStroke(pts), s.checkShapeOK else { continue }
            let clear = s.checkArmRatio >= CharacterRecognizer.clearCheckArmRatio
            if clear && (0.80..<0.82).contains(r.score) {
                // 일반 글자라면 받아들일 점수
                below += 1
                #expect(!r.accepted)
                #expect(shared.recognize(pts, strictIDs: [])?.accepted == true)
            } else if clear && (0.82..<0.88).contains(r.score) {
                between += 1
                #expect(r.accepted, "\(r)")
            } else if !clear && (0.82..<0.88).contains(r.score) {
                shortArm += 1
                #expect(!r.accepted, "\(r)")
                #expect(shared.recognize(pts, shortArmCheckMinScore: 0.82)?.accepted == true)
            }
        }
        #expect(below >= 3 && between >= 3 && shortArm >= 3, "\(below) \(between) \(shortArm)")
    }

    @Test("자주 막히던 ✓ 버릇(가파른 긴 팔, 엉성한 꺾임)도 대부분 받아들인다")
    func commonCheckHabits() {
        var rng = SeededRNG(seed: 52)
        let natural = Perturbation(scale: 0.8...1.4, rotationDegrees: 7, aspect: 0.88...1.12, noise: 0.025)
        let sloppy = Perturbation(rotationDegrees: 12, aspect: 0.85...1.15, noise: 0.035)
        func rate(_ xs: [[SIMD2<Float>]]) -> Double {
            Double(xs.filter { shared.recognize($0).map { $0.accepted && $0.id == "agent.check" } ?? false }.count) / Double(xs.count)
        }
        let steep = (0..<200).map { _ in StrokeSynth.perturb([SIMD2(0, 0.35), SIMD2(0.18, 0), SIMD2(0.45, 1)], natural, rng: &rng) }
        let ts = templates("agent.check")
        let rough = (0..<300).map { k in StrokeSynth.perturb(ts[k % ts.count].points, sloppy, rng: &rng) }
        #expect(rate(steep) >= 0.55, "\(rate(steep))")
        #expect(rate(rough) >= 0.8, "\(rate(rough))")
    }

    @Test("기준을 낮춰도 승인 패널에서 갈고리 붙은 사선과 첫 팔이 아주 짧은 ✓는 예전만큼만 통과한다")
    func relaxedCheckKeepsShortArmGuard() {
        var rng = SeededRNG(seed: 53)
        let sloppy = Perturbation(rotationDegrees: 12, aspect: 0.85...1.15, noise: 0.035)
        let hooks = (0..<800).map { _ in
            StrokeSynth.perturb([SIMD2(rng.uniform(0, 0.08), rng.uniform(0.04, 0.12)), SIMD2(0.1, 0), SIMD2(1, 1)], sloppy, rng: &rng)
        }
        let tiny = (0..<800).map { k in
            StrokeSynth.perturb(Self.check(ratio: [0.06, 0.08, 0.1, 0.12][k % 4], endH: [0.9, 1.1, 1.3][k % 3]), sloppy, rng: &rng)
        }
        for set in [hooks, tiny] {
            func passed(_ strict: Double) -> Int {
                set.filter { x in
                    shared.recognize(x, strictMinScore: strict, excluded: Self.approvalExclusions).map { $0.accepted && $0.id == "agent.check" } ?? false
                }.count
            }
            let now = passed(0.82), before = passed(0.88)
            #expect(now <= before + 1, "\(now) / 예전 \(before)")
            #expect(Double(now) / Double(set.count) < 0.015, "\(now)")
        }
    }

    @Test("거꾸로 그린 ✓(오른쪽 위에서 시작)는 승인되지 않는다")
    func reversedCheck() throws {
        var rng = SeededRNG(seed: 61)
        for t in templates("agent.check") {
            for _ in 0..<30 {
                let pts = StrokeSynth.perturb(Array(t.points.reversed()), rng: &rng)
                let r = try #require(shared.recognize(pts))
                #expect(!(r.accepted && r.id == "agent.check"), "\(r)")
            }
        }
    }

    /// 꺾이는 점 (0.3, 0)에서 긴 팔이 (1, endH)로 오르고, 첫 팔은 긴 팔 길이의 ratio배로 왼쪽 위에서 내려오는 ✓
    static func check(ratio: Float, endH: Float) -> [SIMD2<Float>] {
        let corner = SIMD2<Float>(0.3, 0), end = SIMD2<Float>(1, endH)
        let d = end - corner
        let short = (d.x * d.x + d.y * d.y).squareRoot() * ratio
        return [corner + SIMD2(-0.62, 0.78) * short, corner, end]
    }

    @Test("첫 팔이 짧은 ✓(긴 팔의 4분의 1~3분의 1)도 받아들인다")
    func shortFirstArmCheck() throws {
        var rng = SeededRNG(seed: 71)
        var hits = 0, total = 0
        var misses: [String] = []
        for ratio: Float in [0.25, 0.3] {
            for endH: Float in [0.9, 1.0, 1.1, 1.2] {
                for _ in 0..<10 {
                    let pts = StrokeSynth.perturb(Self.check(ratio: ratio, endH: endH), rng: &rng)
                    let r = try #require(shared.recognize(pts))
                    total += 1
                    if r.accepted && r.id == "agent.check" {
                        hits += 1
                    } else {
                        #expect(!r.accepted, "\(ratio)/\(endH) → \(r)")
                        misses.append("\(ratio)/\(endH) \(r.id) \(String(format: "%.2f", r.score))")
                    }
                }
            }
        }
        #expect(hits * 10 >= total * 8, "\(hits)/\(total), \(misses.prefix(6))")
    }

    @Test("첫 팔이 아주 짧은 ✓는 / 위로와 구별되지 않으므로 승인되지 않는다")
    func tooShortFirstArmCheck() throws {
        var rng = SeededRNG(seed: 72)
        for ratio: Float in [0.08, 0.12] {
            for endH: Float in [0.9, 1.1, 1.3] {
                for _ in 0..<15 {
                    let pts = StrokeSynth.perturb(Self.check(ratio: ratio, endH: endH), rng: &rng)
                    let r = try #require(shared.recognize(pts))
                    #expect(!(r.accepted && r.id == "agent.check"), "\(ratio)/\(endH) → \(r)")
                }
            }
        }
    }

    @Test("✗는 어느 대각선부터 그려도 agent.cross이고 N, Z와 섞이지 않는다")
    func crossVersusLetters() throws {
        // 템플릿에 없는 그리기 순서: 왼쪽 아래 → 오른쪽 위 → 오른쪽 아래 → 왼쪽 위 (첫 템플릿을 거꾸로)
        var rng = SeededRNG(seed: 71)
        var hits = 0
        for _ in 0..<50 {
            let pts = StrokeSynth.perturb(Array(templates("agent.cross")[0].points.reversed()), rng: &rng)
            let r = try #require(shared.recognize(pts))
            if r.id == "agent.cross" && r.accepted { hits += 1 }
        }
        #expect(hits >= 45)
        for id in ["char.N", "char.Z", "char.M", "char.W"] {
            for pts in perturbed(id, count: 60, seed: 72) {
                let r = try #require(shared.recognize(pts))
                #expect(!(r.accepted && r.id == "agent.cross"), "\(id) → \(r)")
            }
        }
    }
}

@Suite("거부")
struct RejectionTests {
    @Test("아무렇게나 그은 낙서는 90% 이상 받아들이지 않는다")
    func scribbles() {
        var rng = SeededRNG(seed: 91)
        var rejected = 0
        var accepted: [String] = []
        for _ in 0..<300 {
            let pts = StrokeSynth.scribble(rng: &rng)
            if let r = shared.recognize(pts), r.accepted {
                accepted.append(r.id)
            } else {
                rejected += 1
            }
        }
        #expect(rejected >= 270, "\(rejected)/300, 받아들인 것: \(accepted)")
        // 승인 기호는 낙서에서 거의 나오지 않아야 한다
        #expect(accepted.filter { $0 == "agent.check" }.count <= 1, "\(accepted)")
    }

    @Test("제자리 잔떨림은 받아들이지 않는다")
    func jitter() {
        var rng = SeededRNG(seed: 92)
        var rejected = 0
        for _ in 0..<200 {
            let pts = StrokeSynth.jitter(rng: &rng)
            if !(shared.recognize(pts)?.accepted ?? false) { rejected += 1 }
        }
        #expect(rejected >= 180, "\(rejected)/200")
    }

    @Test("minimumSize보다 작은 획은 모양이 좋아도 받아들이지 않는다")
    func tooSmall() throws {
        let tiny = BuiltinTemplates.all[0].points.map { $0 * 4 + SIMD2(50, 50) }
        let r = try #require(shared.recognize(tiny))
        #expect(r.id == "char.A" && !r.accepted)
        let line = (0...10).map { SIMD2<Float>(50 + Float($0) * 0.5, 50) }
        #expect(shared.recognize(line)?.accepted == false)
    }

    @Test("쓸 수 없는 입력은 nil")
    func unusable() {
        #expect(shared.recognize([]) == nil)
        #expect(shared.recognize([SIMD2(1, 1)]) == nil)
        #expect(shared.recognize([SIMD2(1, 1), SIMD2(1, 1), SIMD2(1, 1)]) == nil)
        #expect(shared.recognize([SIMD2(.nan, 1), SIMD2(1, .infinity)]) == nil)
    }
}

@Suite("API")
struct APITests {
    @Test("사용자 템플릿을 더하면 인식된다")
    func addTemplate() throws {
        let recognizer = CharacterRecognizer()
        // 리본 모양 (∞를 세워 놓은 8자): 기본 템플릿에 없다
        let figure8: [SIMD2<Float>] = (0...64).map { k in
            let t = Float(k) / 64 * 2 * .pi
            return SIMD2(0.5 * sin(2 * t), cos(t))
        }
        let input = figure8.map { $0 * 25 + SIMD2(60, 40) }
        let before = try #require(recognizer.recognize(input))
        #expect(!(before.accepted && before.id == "char.X"))
        recognizer.add(StrokeTemplate(id: "char.X", points: figure8))
        recognizer.add(StrokeTemplate(id: "bad", points: [SIMD2(0, 0)]))   // 무시된다
        #expect(recognizer.templateIDs.contains("char.X"))
        #expect(!recognizer.templateIDs.contains("bad"))
        let after = try #require(recognizer.recognize(input))
        #expect(after.id == "char.X" && after.accepted, "\(after)")
    }

    @Test("빈 템플릿 목록")
    func emptyRecognizer() throws {
        let recognizer = CharacterRecognizer(templates: [])
        let line = (0...30).map { SIMD2<Float>(50, 40 + Float($0)) }
        #expect(try #require(recognizer.recognize(line)).id == "stroke.up")
        // 직선이 아닌 획은 직선 흡수 템플릿과만 겨루므로 받아들여지지 않는다
        let corner = (0...20).map { SIMD2<Float>(50, 60 - Float($0)) } + (1...20).map { SIMD2<Float>(50 + Float($0), 40) }
        let r = try #require(recognizer.recognize(corner))
        #expect(!r.accepted)
    }

    @Test("동시에 인식하고 더해도 결과가 같다")
    func concurrency() async {
        let recognizer = CharacterRecognizer()
        let inputs = perturbed("char.S", count: 16, seed: 101) + perturbed("agent.check", count: 16, seed: 102)
        let expected = inputs.map { recognizer.recognize($0) }
        await withTaskGroup(of: Bool.self) { group in
            for (i, pts) in inputs.enumerated() {
                group.addTask {
                    if i % 8 == 0 {
                        recognizer.add(StrokeTemplate(id: "user.\(i)", points: [SIMD2(0, 0), SIMD2(1, 2), SIMD2(2, 0), SIMD2(3, 2)]))
                    }
                    return recognizer.recognize(pts) == expected[i]
                }
            }
            for await same in group { #expect(same) }
        }
    }
}

@Suite("성능")
struct PerformanceTests {
    @Test("모든 템플릿과 비교하는 인식 한 번이 평균 3ms 미만 (디버그 빌드)")
    func speed() {
        var rng = SeededRNG(seed: 111)
        let inputs = BuiltinTemplates.all.map { StrokeSynth.perturb($0.points, rng: &rng) }
            + (0..<20).map { _ in StrokeSynth.scribble(rng: &rng) }
        _ = shared.recognize(inputs[0])   // 준비
        let clock = ContinuousClock()
        // 다른 테스트와 CPU를 나눠 쓰므로 여러 번 재서 가장 좋은 평균을 본다
        var best = Duration.seconds(1)
        var total = Duration.zero
        var calls = 0
        for _ in 0..<3 {
            let elapsed = clock.measure {
                for pts in inputs { _ = shared.recognize(pts) }
            }
            total += elapsed
            calls += inputs.count
            best = min(best, elapsed / inputs.count)
        }
        let mean = total / calls
        print("recognize: best batch mean \(best), overall mean \(mean)")
        #expect(best < .milliseconds(3), "평균 \(best)")
    }
}
