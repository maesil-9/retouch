import CharacterRecognizer
import Foundation
@testable import RetouchCoreKit
import RetouchConfig
import RetouchIPC
import Testing

/// 문자 학습 창의 후보 모으기
struct HandwritingTrainerTests {
    func check(_ s: Float = 30) -> [SIMD2<Float>] {
        [SIMD2(0, 0.35 * s), SIMD2(0.09 * s, 0.17 * s), SIMD2(0.18 * s, 0), SIMD2(0.3 * s, 0.45 * s), SIMD2(0.45 * s, s)]
    }

    @Test func collectsAndJudgesStrokes() {
        let t = HandwritingTrainer()
        let r = CharacterRecognizer()
        #expect(!t.capture(check(), recognizer: r, drawing: DrawingSettings()))   // 학습 중이 아니면 받지 않는다
        t.begin("agent.check")
        #expect(t.active())
        #expect(t.capture(check(), recognizer: r, drawing: DrawingSettings()))
        #expect(!t.capture([SIMD2(0, 0), SIMD2(20, 20)], recognizer: r, drawing: DrawingSettings()))
        let s = t.status(saved: 2, paused: nil)
        #expect(s.id == "agent.check" && s.saved == 2)
        #expect(s.samples.map(\.accepted) == [true, false])
        #expect(s.samples[1].problem == .straightLine)
        #expect(s.samples[0].beforeID == "agent.check")
        #expect(t.acceptedSamples().count == 1)
        t.remove(at: 0)
        #expect(t.acceptedSamples().isEmpty && t.candidates.count == 1)
        t.remove(at: 5)
        #expect(t.candidates.count == 1)
    }

    @Test func stopsWhenTheWindowStopsAsking() {
        let t = HandwritingTrainer()
        let start = Date()
        t.begin("char.F", now: start)
        #expect(t.active(now: start.addingTimeInterval(HandwritingTrainer.idleTimeout - 1)))
        #expect(!t.active(now: start.addingTimeInterval(HandwritingTrainer.idleTimeout + 1)))
        // 늦게 물으면 지난 학습은 버린 것으로 본다
        t.touch(now: start.addingTimeInterval(HandwritingTrainer.idleTimeout + 2))
        #expect(t.id == nil)
    }

    @Test func keepsOnlyTheLatestCandidates() {
        let t = HandwritingTrainer()
        let r = CharacterRecognizer()
        t.begin("agent.check")
        for k in 0..<(HandwritingTrainer.maxCandidates + 3) {
            t.capture(check(25 + Float(k)), recognizer: r, drawing: DrawingSettings())
        }
        #expect(t.candidates.count == HandwritingTrainer.maxCandidates)
        let saved = t.acceptedSamples()
        #expect(saved.allSatisfy { $0.id == "agent.check" })
        #expect(saved.map(\.added) == saved.map(\.added).sorted())
        t.end()
        #expect(t.id == nil && t.candidates.isEmpty && !t.active())
    }
}
