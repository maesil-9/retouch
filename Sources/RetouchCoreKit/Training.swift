import CharacterRecognizer
import Foundation
import RetouchConfig
import RetouchIPC

/// 문자 학습. 설정 창의 학습 창이 열려 있는 동안 트랙패드로 그린 획을 실행하지 않고 내 글씨 후보로 모은다.
/// 학습 창은 상태를 계속 묻는다. idleTimeout 동안 묻지 않으면(창이 닫히거나 앱이 죽음) 학습은 저절로 끝난다.
final class HandwritingTrainer {
    struct Candidate {
        let points: [SIMD2<Float>]
        let verdict: HandwritingVerdict
        let before: RecognitionResult?
    }

    static let idleTimeout: TimeInterval = 6
    /// 한 번 학습에서 모으는 최대 후보 수
    static let maxCandidates = HandwritingBook.maxPerID

    private(set) var id: String?
    private(set) var candidates: [Candidate] = []
    private var lastPoll = Date.distantPast

    func active(now: Date = Date()) -> Bool {
        id != nil && now.timeIntervalSince(lastPoll) < Self.idleTimeout
    }

    func begin(_ id: String, now: Date = Date()) {
        self.id = id
        candidates = []
        lastPoll = now
    }

    func touch(now: Date = Date()) {
        if id != nil && !active(now: now) { end() }
        lastPoll = now
    }

    func end() {
        id = nil
        candidates = []
    }

    func remove(at index: Int) {
        guard candidates.indices.contains(index) else { return }
        candidates.remove(at: index)
    }

    /// 그린 획을 후보로 받는다. recognizer는 지금 쓰는 인식기(기본과 저장한 내 글씨). 후보로 받았으면 true
    @discardableResult
    func capture(_ points: [SIMD2<Float>], recognizer: CharacterRecognizer, drawing: DrawingSettings) -> Bool {
        guard let id else { return false }
        let verdict = recognizer.verifyHandwriting(points, as: id)
        let before = recognizer.recognize(points, drawing: drawing)
        if candidates.count >= Self.maxCandidates { candidates.removeFirst() }
        candidates.append(Candidate(points: points, verdict: verdict, before: before))
        return verdict == .ok
    }

    /// 받아들인 후보를 저장할 내 글씨로
    func acceptedSamples(now: Date = Date()) -> [HandwritingSample] {
        guard let id else { return [] }
        return candidates.enumerated().filter { $0.element.verdict == .ok }.map { k, c in
            // 같은 순서를 지키도록 시각을 조금씩 늘린다
            HandwritingSample(id: id, points: c.points, added: now.addingTimeInterval(Double(k) * 0.001))
        }
    }

    func status(saved: Int, paused: String?) -> TrainingStatus {
        TrainingStatus(id: id, samples: candidates.map(Self.info), saved: saved, paused: id == nil ? nil : paused)
    }

    static func info(_ c: Candidate) -> TrainingSampleInfo {
        TrainingSampleInfo(points: c.points.map { [($0.x * 10).rounded() / 10, ($0.y * 10).rounded() / 10] },
                           problem: problem(c.verdict), beforeID: c.before?.id, beforeScore: c.before?.score,
                           beforeAccepted: c.before?.accepted ?? false)
    }

    static func problem(_ v: HandwritingVerdict) -> TrainingProblem? {
        switch v {
        case .ok: nil
        case .unusable: .unusable
        case .tooSmall: .tooSmall
        case .straightLine: .straightLine
        case .checkShape: .checkShape
        case .tooClose(let id, let score): .tooClose(id: id, score: score)
        }
    }
}

extension CharacterRecognizer {
    /// 설정의 기준으로 알아본다 (일반 글자, ✓, 첫 팔이 짧은 ✓)
    func recognize(_ points: [SIMD2<Float>], drawing: DrawingSettings, excluded: Set<String> = []) -> RecognitionResult? {
        recognize(points, minScore: drawing.minScore, minMargin: drawing.minMargin, strictMinScore: drawing.checkMinScore,
                  shortArmCheckMinScore: drawing.shortArmCheckMinScore, excluded: excluded)
    }
}

// MARK: 코어의 문자 학습

extension Core {
    /// 지금은 획을 학습에 쓰지 않는 까닭. ✓가 풀기, 승인, 끄기 확인에 쓰여야 할 때다
    var trainingPausedReason: String? {
        if isFrozen { return String(localized: "멈춘 동안에는 학습하지 않습니다. ✓는 풀기에 씁니다.") }
        if approvals.visible { return String(localized: "승인 패널이 떠 있는 동안에는 학습하지 않습니다.") }
        if quitConfirmPending { return String(localized: "끄기 확인을 기다리는 동안에는 학습하지 않습니다.") }
        return nil
    }

    func loadHandwriting() {
        guard let book = JSONFile.read(HandwritingBook.self, from: RetouchPaths.handwriting) else { return }
        let clean = book.sanitized(minimumSize: recognizer.minimumSize)
        if clean.samples.count != book.samples.count {
            note("내 글씨 \(book.samples.count - clean.samples.count)개는 검사를 통과하지 못해 쓰지 않음")
        }
        setHandwriting(clean)
    }

    private func setHandwriting(_ book: HandwritingBook) {
        handwriting = book
        recognizer = CharacterRecognizer(templates: BuiltinTemplates.all + book.templates)
    }

    private func saveHandwriting(_ book: HandwritingBook) throws {
        let data = try JSONEncoder().encode(book)
        try FileManager.default.createDirectory(at: RetouchPaths.support, withIntermediateDirectories: true)
        try data.write(to: RetouchPaths.handwriting, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: RetouchPaths.handwriting.path)
    }

    func trainingBegin(_ id: String) -> IPCResponse {
        guard HandwritingBook.isTrainable(id) else { return .error(String(localized: "이 글자는 학습할 수 없습니다")) }
        trainer.begin(id)
        note("문자 학습 시작: \(id)")
        return .training(trainingStatus())
    }

    func trainingStatus() -> TrainingStatus {
        trainer.touch()
        return trainer.status(saved: trainer.id.map { handwriting.samples(for: $0).count } ?? 0, paused: trainingPausedReason)
    }

    func trainingRemove(_ index: Int) -> IPCResponse {
        trainer.remove(at: index)
        return .training(trainingStatus())
    }

    func trainingEnd(save: Bool) -> IPCResponse {
        defer { trainer.end() }
        guard save, let id = trainer.id, trainer.active() else { return .ok }
        let new = trainer.acceptedSamples()
        guard !new.isEmpty else { return .ok }
        var book = handwriting
        book.add(new)
        do {
            try saveHandwriting(book)
        } catch {
            return .error(String(localized: "내 글씨를 저장하지 못했습니다: \(error.localizedDescription)"))
        }
        setHandwriting(book)
        audit("handwriting.save", ["id": id, "added": "\(new.count)", "total": "\(book.samples(for: id).count)"])
        note("내 글씨 저장: \(id) \(new.count)개")
        return .ok
    }

    func handwritingEntries() -> [HandwritingEntry] {
        HandwritingBook.trainableIDs.compactMap { id in
            let s = handwriting.samples(for: id)
            return s.isEmpty ? nil : HandwritingEntry(id: id, samples: s.map(\.points))
        }
    }

    func handwritingDelete(_ id: String) -> IPCResponse {
        let before = handwriting.samples(for: id).count
        guard before > 0 else { return .ok }
        var book = handwriting
        book.remove(id: id)
        do {
            try saveHandwriting(book)
        } catch {
            return .error(String(localized: "내 글씨를 지우지 못했습니다: \(error.localizedDescription)"))
        }
        setHandwriting(book)
        audit("handwriting.delete", ["id": id, "removed": "\(before)"])
        return .ok
    }
}
