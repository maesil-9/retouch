import CoreGraphics
import Foundation

/// 멈춘 순간 에이전트의 포인터가 어디서 무엇을 했는지 화면에 잠깐 남기는 표시.
/// 사람이 급히 멈췄을 때 가장 궁금한 것, '이미 눌렀나, 누르기 전에 멈췄나'에 답한다.
struct PointerMark: Equatable {
    enum Kind: Equatable {
        /// 멈추기 전에 에이전트가 실제로 누른 곳
        case clicked
        /// 마지막 클릭 뒤 에이전트가 포인터만 옮겨 둔 곳 (누르지 않음)
        case stoppedBefore
        /// 멈춘 뒤 에이전트가 누르려다 막힌 곳
        case blocked
    }

    var kind: Kind
    /// CGEvent 전역 좌표 (왼쪽 위 원점)
    var location: CGPoint
    /// 멈춘 순간보다 몇 초 전인지 (blocked는 0)
    var age: Double

    var label: String {
        switch kind {
        case .clicked:
            // 나이는 멈춘 순간 기준이라 화면에 떠 있는 동안 바뀌지 않는다
            age < 1 ? String(localized: "이미 누름 · 멈추기 직전") : String(localized: "이미 누름 · 멈추기 \(Int(age.rounded()))초 전")
        case .stoppedBefore: String(localized: "누르기 전에 멈춤")
        case .blocked: String(localized: "막음 · 눌리지 않음")
        }
    }
}

enum PointerMarks {
    /// 이보다 오래된 클릭과 이동은 표시하지 않는다
    static let window: Double = 30
    /// 마지막 이동이 클릭한 곳과 이만큼(pt) 안이면 같은 곳으로 본다
    static let sameSpot: CGFloat = 6

    /// 멈춘 순간의 표시. 시각은 모두 같은 단조 시계(초)다.
    /// since: 마지막 재개 시각. 그보다 앞선 입력은 지난 멈춤의 일이므로 보이지 않는다
    static func atFreeze(now: Double, since: Double?, lastClick: (CGPoint, Double)?,
                         lastMove: (CGPoint, Double)?) -> [PointerMark] {
        func fresh(_ t: Double) -> Bool { now - t <= window && t <= now && t >= (since ?? -.infinity) }
        var marks: [PointerMark] = []
        var click: (CGPoint, Double)?
        if let c = lastClick, fresh(c.1) {
            click = c
            marks.append(PointerMark(kind: .clicked, location: c.0, age: now - c.1))
        }
        if let m = lastMove, fresh(m.1) {
            let movedAway: Bool
            if let c = click {
                movedAway = m.1 > c.1 && hypot(m.0.x - c.0.x, m.0.y - c.0.y) > sameSpot
            } else {
                movedAway = true
            }
            if movedAway { marks.append(PointerMark(kind: .stoppedBefore, location: m.0, age: now - m.1)) }
        }
        return marks
    }
}
