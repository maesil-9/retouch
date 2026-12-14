import Foundation
import GestureEngine
import Testing

/// Recordings/positive: 기대한 제스처가 그 순서대로, 기대 시각 ±0.15초 안에 나와야 한다.
/// Recordings/negative: 확정 제스처가 하나도 나오면 안 된다.
/// 녹화는 M0 손 시험과 평소 사용 기록에서 잘라 냈다. 새 녹화는 mtrecord record 또는 시각화 창의 녹화로 더한다.
struct ReplayTests {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Recordings")

    static func files(_ sub: String) -> [URL] {
        let dir = root.appendingPathComponent(sub)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasSuffix(".mtrec") }.sorted().map { dir.appendingPathComponent($0) }
    }

    static var allOn: EngineContext {
        var c = EngineContext()
        c.enabled = Set(GestureCatalog.all.map(\.id))
        return c
    }

    @Test func recordingsExist() {
        #expect(Self.files("positive").count >= 7)
        #expect(Self.files("negative").count >= 6)
    }

    @Test(arguments: ReplayTests.files("positive"))
    func positive(_ url: URL) throws {
        let rec = try Recording.load(url)
        #expect(!rec.meta.expect.isEmpty, "기대 제스처가 비어 있음: \(url.lastPathComponent)")
        let got = rec.replay(context: Self.allOn).filter { $0.gesture != GestureIDs.drawStroke }
        let want = rec.meta.expect
        #expect(got.map(\.gesture) == want.map(\.gesture), "\(url.lastPathComponent)")
        for (g, w) in zip(got, want) {
            if let at = w.at { #expect(abs(g.at - at) <= 0.15, "\(g.gesture) 시각 \(g.at) 기대 \(at)") }
        }
    }

    @Test(arguments: ReplayTests.files("negative"))
    func negative(_ url: URL) throws {
        let rec = try Recording.load(url)
        let got = rec.replay(context: Self.allOn).filter { $0.gesture != GestureIDs.drawStroke }
        #expect(got.isEmpty, "\(url.lastPathComponent): \(got.map { "\($0.gesture)@\($0.at)" })")
    }

    /// 손가락이 셋 이상이면 시스템 제스처 이벤트를 막지 않는다. Magic Trackpad 평소 사용 녹화에서 손가락을 차례로 얹는
    /// 순간 막혀 Mission Control과 데스크톱 쓸어넘기기가 안 되던 문제 (1.0.1)
    @Test(arguments: ReplayTests.files("negative") + ReplayTests.files("positive"))
    func systemGesturesPassWithThreeOrMoreFingers(_ url: URL) throws {
        let rec = try Recording.load(url)
        let e = GestureEngine(context: Self.allOn)
        for f in rec.frames {
            let h = e.process(f).hints
            // 닿은 접촉만 센다 (떠 있는 접촉은 엔진도 시스템도 손가락으로 보지 않는다)
            if f.kind.isTrackpad && f.contacts.filter({ $0.state.isTouching }).count >= 3 { #expect(!h.suppressGestures, "\(url.lastPathComponent) \(f.time)") }
        }
    }

    /// 사용하지 않는 제스처는 켜지 않았을 때 나오지 않는다 (기본값만 켠 상태)
    @Test func defaultsOnlyEmitEnabled() throws {
        var c = EngineContext()
        c.enabled = Set(GestureCatalog.all.filter(\.defaultEnabled).map(\.id))
        for url in Self.files("positive") {
            let rec = try Recording.load(url)
            for g in rec.replay(context: c) where g.gesture != GestureIDs.drawStroke {
                #expect(c.enabled.contains(g.gesture))
            }
        }
    }

    @Test func serializationRoundTrip() throws {
        let url = try #require(Self.files("positive").first)
        let rec = try Recording.load(url)
        let again = try Recording.parse(rec.serialized())
        #expect(again.frames.count == rec.frames.count)
        #expect(again.meta.expect == rec.meta.expect)
        #expect(again.replay(context: Self.allOn).map(\.gesture) == rec.replay(context: Self.allOn).map(\.gesture))
    }
}
