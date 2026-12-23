import AppKit
@testable import RetouchCoreKit
import Testing

/// 코어가 그리는 창의 층 순서
struct OverlayLevelsTests {
    @Test func trailIsAboveApprovalAndFreezeBorder() {
        // 승인 창이나 멈춤 테두리 위에서 그려도 궤적이 가려지지 않아야 한다
        #expect(Levels.trail > Levels.approval)
        #expect(Levels.trail > Levels.border)
        #expect(Levels.approval > Levels.border)
        #expect(Levels.border > Levels.hud)
    }
}
