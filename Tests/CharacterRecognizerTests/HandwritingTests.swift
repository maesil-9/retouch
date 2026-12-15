import CharacterRecognizer
import Foundation
import Testing

/// 내 글씨 학습: 학습할 글씨 검사, 학습 효과, 학습해도 승인 패널의 ✓가 느슨해지지 않는지
struct HandwritingTests {
    func poly(_ p: [(Float, Float)]) -> [SIMD2<Float>] { p.map { SIMD2($0.0 * 30, $0.1 * 30) } }
    func samples(_ shape: [SIMD2<Float>], _ n: Int, _ p: Perturbation, rng: inout SeededRNG) -> [[SIMD2<Float>]] {
        (0..<n).map { _ in StrokeSynth.perturb(shape, p, rng: &rng) }
    }

    /// 학습 창처럼 검사를 통과한 것만 내 글씨로 받는다
    func trained(_ id: String, _ strokes: [[SIMD2<Float>]]) -> [StrokeTemplate] {
        let r = CharacterRecognizer()
        return strokes.filter { r.verifyHandwriting($0, as: id) == .ok }.map { StrokeTemplate(id: id, points: $0) }
    }

    /// 가파른 긴 팔. 기본 템플릿으로는 3분의 1쯤 막힌다
    var steepCheck: [SIMD2<Float>] { poly([(0, 0.35), (0.18, 0), (0.45, 1.0)]) }
    /// 첫 팔이 긴 팔만큼 넓게 벌어진 ✓. 기본 템플릿과 멀어 거의 알아보지 못한다
    var wideCheck: [SIMD2<Float>] { poly([(0, 0.5), (0.4, 0), (0.7, 1)]) }
    let natural = Perturbation(scale: 0.8...1.4, rotationDegrees: 7, aspect: 0.88...1.12, noise: 0.025)

    @Test func verifyAcceptsOrdinaryHandwriting() {
        let r = CharacterRecognizer()
        var rng = SeededRNG(seed: 81)
        #expect(r.verifyHandwriting(StrokeSynth.perturb(steepCheck, natural, rng: &rng), as: "agent.check") == .ok)
        #expect(r.verifyHandwriting(StrokeSynth.perturb(poly([(0.8, 1), (0, 1), (0, 0)]), natural, rng: &rng), as: "char.F") == .ok)
    }

    @Test func verifyRejectsUnusableStrokes() {
        let r = CharacterRecognizer()
        #expect(r.verifyHandwriting([SIMD2(0, 0)], as: "char.A") == .unusable)
        #expect(r.verifyHandwriting([SIMD2(0, 0), SIMD2(1, 2), SIMD2(2, 0)], as: "char.A") == .tooSmall)
        // 곧은 선은 방향 획으로 먼저 가르므로 글자 템플릿이 쓰일 일이 없다
        #expect(r.verifyHandwriting(poly([(0, 0), (0.5, 0.52), (1, 1)]), as: "agent.check") == .straightLine)
        // 긴 팔을 먼저 그린 ✓는 순서 검사에 걸린다
        #expect(r.verifyHandwriting(poly([(1, 1), (0.3, 0), (0, 0.4)]), as: "agent.check") == .checkShape)
    }

    @Test func verifyRejectsStrokesThatLookLikeAnotherCharacter() {
        let r = CharacterRecognizer()
        // V를 U로, O를 C로 가르치면 V와 O를 잘못 읽게 된다
        guard case .tooClose(let id, let score) = r.verifyHandwriting(poly([(0, 1), (0.5, 0), (1, 1)]), as: "char.U") else {
            Issue.record("V 모양을 U로 받으면 안 됨"); return
        }
        #expect(id == "char.V" && score >= CharacterRecognizer.trainingConflictScore)
        guard case .tooClose(let o, _) = r.verifyHandwriting(
            (0...40).map { k in let a = Float(k) / 40 * 2 * .pi + .pi / 2; return SIMD2(15 * cos(a), 15 * sin(a)) }, as: "char.C") else {
            Issue.record("O 모양을 C로 받으면 안 됨"); return
        }
        #expect(o == "char.O")
        // 이미 학습한 다른 글자의 내 글씨와도 겨룬다
        var rng = SeededRNG(seed: 82)
        let mine = samples(steepCheck, 3, natural, rng: &rng).map { StrokeTemplate(id: "agent.check", points: $0) }
        let trained = CharacterRecognizer(templates: BuiltinTemplates.all + mine)
        guard case .tooClose(let c, _) = trained.verifyHandwriting(StrokeSynth.perturb(steepCheck, natural, rng: &rng), as: "char.V") else {
            Issue.record("내 ✓와 같은 획을 V로 받으면 안 됨"); return
        }
        #expect(c == "agent.check")
    }

    @Test func trainingLiftsAcceptanceOfAPersonalCheck() {
        var rng = SeededRNG(seed: 83)
        let base = CharacterRecognizer()
        let train = trained("agent.check", samples(wideCheck, 5, natural, rng: &rng))
        #expect(train.count >= 4)
        let trained = CharacterRecognizer(templates: BuiltinTemplates.all + train)
        var before = 0, after = 0
        let n = 120
        for x in samples(wideCheck, n, natural, rng: &rng) {
            if let r = base.recognize(x), r.accepted, r.id == "agent.check" { before += 1 }
            if let r = trained.recognize(x), r.accepted, r.id == "agent.check" { after += 1 }
        }
        #expect(Double(before) / Double(n) < 0.15, "학습 전 \(before)/\(n)")
        #expect(Double(after) / Double(n) >= 0.9, "학습 후 \(after)/\(n)")
    }

    @Test func realChecksStillPassWithEachOtherAsHandwriting() throws {
        let real = try RealStrokeTests.load().filter { $0.expect == "agent.check" }.map { $0.points.map { SIMD2<Float>($0[0], $0[1]) } }
        #expect(real.count >= 5)
        for i in real.indices {
            let others = real.indices.filter { $0 != i }.map { StrokeTemplate(id: "agent.check", points: real[$0]) }
            let r = CharacterRecognizer(templates: BuiltinTemplates.all + others).recognize(real[i])
            #expect(r?.id == "agent.check" && r?.accepted == true, "\(i): \(String(describing: r))")
        }
    }

    @Test func trainedCheckDoesNotLoosenTheApprovalPanel() throws {
        var rng = SeededRNG(seed: 84)
        let real = try RealStrokeTests.load().filter { $0.expect == "agent.check" }.map { $0.points.map { SIMD2<Float>($0[0], $0[1]) } }
        let mine = trained("agent.check", samples(steepCheck, 5, natural, rng: &rng) + samples(wideCheck, 5, natural, rng: &rng) + real)
        #expect(mine.count >= 14)
        let base = CharacterRecognizer()
        let trained = CharacterRecognizer(templates: BuiltinTemplates.all + mine)
        let excluded: Set<String> = ["char.V", "stroke.slashUp", "char.L"]
        let decoys = [poly([(0, 0), (1, 1)]), poly([(0, 0), (0.5, 0.55), (1, 1.05)]), poly([(0, 1), (0.5, 0), (1, 1)]),
                      poly([(0, 1), (0, 0), (0.6, 0)]), poly([(0.05, 0.08), (0.1, 0), (1, 1)])]
        var wrong = 0, total = 0
        for d in decoys {
            for _ in 0..<60 {
                total += 1
                if let r = trained.recognize(StrokeSynth.perturb(d, Perturbation(rotationDegrees: 10, noise: 0.03), rng: &rng), excluded: excluded),
                   r.accepted, r.id == "agent.check" { wrong += 1 }
            }
        }
        // 낙서 가운데 기본 인식기도 ✓로 1위에 올린 것은 원래 ✓ 모양이다 (기준에 조금 못 미쳤을 뿐). 학습이 ✓로 바꾼 다른 모양만 센다
        for _ in 0..<200 {
            total += 1
            let x = StrokeSynth.scribble(rng: &rng)
            if let r = trained.recognize(x, excluded: excluded), r.accepted, r.id == "agent.check",
               base.recognize(x, excluded: excluded)?.id != "agent.check" { wrong += 1 }
        }
        #expect(wrong == 0, "\(wrong)/\(total)")
    }

    // 묶음

    @Test func bookKeepsNewestPerCharacter() {
        var book = HandwritingBook()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let s = poly([(0, 0.35), (0.18, 0), (0.45, 1)])
        book.add((0..<15).map { HandwritingSample(id: "agent.check", points: s, added: t0.addingTimeInterval(Double($0))) })
        book.add([HandwritingSample(id: "char.F", points: s, added: t0)])
        #expect(book.samples(for: "agent.check").count == HandwritingBook.maxPerID)
        #expect(book.samples(for: "agent.check").map(\.added).min() == t0.addingTimeInterval(3))
        #expect(book.samples(for: "char.F").count == 1)
        book.remove(id: "agent.check")
        #expect(book.samples.map(\.id) == ["char.F"])
    }

    @Test func bookRoundTripsAndRoundsPoints() throws {
        let book = HandwritingBook(samples: [HandwritingSample(id: "char.F", points: [SIMD2(1.234, 5.678), SIMD2(-3.21, 0.04)])])
        let back = try JSONDecoder().decode(HandwritingBook.self, from: JSONEncoder().encode(book))
        #expect(back == book)
        #expect(back.samples[0].points == [[1.2, 5.7], [-3.2, 0]])
    }

    @Test func trainableIDs() {
        #expect(HandwritingBook.isTrainable("char.F") && HandwritingBook.isTrainable("agent.check") && HandwritingBook.isTrainable("agent.cross"))
        // I는 ↓ 획, 한 획 X는 거부(✗)가 차지한다. 곧은 획은 방향으로 가른다
        #expect(!HandwritingBook.isTrainable("char.I") && !HandwritingBook.isTrainable("char.X") && !HandwritingBook.isTrainable("stroke.up"))
    }

    @Test func sanitizedDropsWhatTrainingWouldRefuse() {
        var rng = SeededRNG(seed: 85)
        let good = HandwritingSample(id: "agent.check", points: StrokeSynth.perturb(steepCheck, natural, rng: &rng))
        let book = HandwritingBook(samples: [
            good,
            HandwritingSample(id: "char.X", points: poly([(0, 1), (1, 0), (1, 1), (0, 0)])),          // 학습할 수 없는 id
            HandwritingSample(id: "agent.check", points: poly([(0, 0), (0.5, 0.52), (1, 1)])),      // 곧은 선
            HandwritingSample(id: "char.U", points: poly([(0, 1), (0.5, 0), (1, 1)])),              // V와 같음
            HandwritingSample(id: "char.A", points: [SIMD2(0, 0)]),                                 // 망가짐
        ])
        var broken = book
        broken.samples.append(HandwritingSample(id: "char.F", points: []))
        broken.samples[broken.samples.count - 1].points = [[1, 2], [3]]
        #expect(broken.sanitized().samples == [good])
    }
}
