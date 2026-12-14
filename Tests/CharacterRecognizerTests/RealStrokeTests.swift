import CharacterRecognizer
import Foundation
import Testing

/// 실제 손으로 그린 획 (코어의 디버그 기록에서 옮김). 코어의 기본 문턱값(0.80, 간격 0.06)으로 기대한 id가 나와야 한다.
/// 주의: S 가운데 두 획은 템플릿 변형을 뽑은 원본이라 이 시험에서 독립적이지 않다.
struct RealStrokeTests {
    struct Row: Decodable { var expect: String; var points: [[Float]] }

    static func load() throws -> [Row] {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Recordings/strokes")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }
        return try files.flatMap { url in
            try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { try JSONDecoder().decode(Row.self, from: Data($0.utf8)) }
        }
    }

    @Test func realStrokesAreRecognized() throws {
        let rows = try Self.load()
        #expect(rows.count >= 7)
        let r = CharacterRecognizer()
        for row in rows {
            let pts = row.points.map { SIMD2<Float>($0[0], $0[1]) }
            let res = r.recognize(pts, minScore: 0.80, minMargin: 0.06)
            #expect(res?.id == row.expect && res?.accepted == true, "\(row.expect): \(String(describing: res))")
        }
    }
}
