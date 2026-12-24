import AgentBridge
import AppKit
import Foundation
import RetouchConfig
@testable import RetouchCoreKit
import RetouchIPC
import Testing

/// 메뉴에서 자동 승인 켜기를 고르면 확인 패널을 띄우고, 사람이 그 패널을 보고 ✓를 그려야 켠다
@MainActor
struct AutoApproveOfferTests {
    func request(_ tool: String) -> HookRequest {
        HookRequest(toolName: tool, toolInputJSON: #"{"command":"ls"}"#, cwd: "/tmp/p", sessionID: "s", parentPID: 1, parentPath: nil)
    }

    @Test func checkAfterThePanelShowsStartsAutoApprove() throws {
        let q = ApprovalQueue()
        q.autoMinutes = 7 * 1440
        let now = Date()
        #expect(q.offerAuto(minutes: 3 * 1440, now: now, mono: 100) == nil)
        #expect(q.autoOfferPending(now: now) && q.activeAuto(now: now) == nil)
        // 패널이 뜬 지 1초가 안 된 때 그리기 시작한 ✓는 받지 않는다
        guard case .refused = try #require(q.acceptAutoOffer(strokeBegan: 100.5, occluded: false, now: now)) else {
            Issue.record("받지 않아야 한다"); return
        }
        // 다른 창이 가려도 받지 않는다
        guard case .refused = try #require(q.acceptAutoOffer(strokeBegan: 102, occluded: true, now: now)) else {
            Issue.record("받지 않아야 한다"); return
        }
        #expect(q.autoOfferPending(now: now))
        let r = q.acceptAutoOffer(strokeBegan: 102, occluded: false, now: now)
        #expect(r == .started(until: now.addingTimeInterval(3 * 86400), minutes: 3 * 1440))
        #expect(q.activeAuto(now: now) == now.addingTimeInterval(3 * 86400))
        #expect(!q.autoOfferPending(now: now) && q.acceptAutoOffer(strokeBegan: 103, occluded: false, now: now) == nil)
    }

    @Test func offerStaysWithinTheSettingAndAWeek() throws {
        let q = ApprovalQueue()
        q.autoMinutes = 1440
        let now = Date()
        #expect(q.offerAuto(minutes: 7 * 1440, now: now, mono: 0) == nil)
        #expect(q.autoOffer?.minutes == 1440)
        // 패널이 떠 있는 동안 설정에서 시간을 줄이면 그 안으로, 끄면 켜지 않는다
        q.limitAuto(minutes: 60)
        #expect(q.acceptAutoOffer(strokeBegan: 2, occluded: false, now: now) == .started(until: now.addingTimeInterval(3600), minutes: 60))
        _ = q.stopAuto()
        #expect(q.offerAuto(minutes: 60, now: now, mono: 0) == nil)
        q.limitAuto(minutes: 0)
        guard case .refused = try #require(q.acceptAutoOffer(strokeBegan: 2, occluded: false, now: now)) else {
            Issue.record("받지 않아야 한다"); return
        }
        #expect(q.activeAuto(now: now) == nil)
    }

    @Test func offerIsRefusedWhenItCannotBeShown() {
        let q = ApprovalQueue()
        // 설정에서 자동 승인을 꺼 두었다
        #expect(q.offerAuto(minutes: 60) != nil)
        q.autoMinutes = 60
        #expect(q.offerAuto(minutes: 0) != nil)
        // 승인 패널이 떠 있으면 그 패널의 상자로 켠다
        _ = q.submit(request("A"), agent: "a", agentPID: 10, matched: "m") { _ in }
        #expect(q.offerAuto(minutes: 60) != nil)
        #expect(q.autoOffer == nil)
    }

    @Test func alreadyOnIsRefused() throws {
        let q = ApprovalQueue()
        q.autoMinutes = 60
        let now = Date()
        #expect(q.offerAuto(minutes: 60, now: now, mono: 0) == nil)
        _ = q.acceptAutoOffer(strokeBegan: 2, occluded: false, now: now)
        #expect(q.activeAuto(now: now) != nil)
        #expect(q.offerAuto(minutes: 60, now: now, mono: 5) != nil)
    }

    @Test func offerExpiresIsCancelledAndEndsOnFreeze() {
        let q = ApprovalQueue()
        q.autoMinutes = 60
        let now = Date()
        #expect(q.offerAuto(minutes: 60, now: now, mono: 0) == nil)
        #expect(!q.expireAutoOffer(now: now.addingTimeInterval(29)))
        #expect(q.acceptAutoOffer(strokeBegan: 40, occluded: false, now: now.addingTimeInterval(31)) == nil)
        #expect(q.expireAutoOffer(now: now.addingTimeInterval(31)))
        #expect(q.autoOffer == nil && q.activeAuto() == nil)

        #expect(q.offerAuto(minutes: 60, now: now, mono: 0) == nil)
        #expect(q.cancelAutoOffer() && !q.cancelAutoOffer())

        #expect(q.offerAuto(minutes: 60, now: now, mono: 0) == nil)
        q.denyAll(reason: "멈춤")
        #expect(q.autoOffer == nil)
    }

    @Test func durationsReadAsDays() {
        #expect(Overlays.durationText(minutes: 90) == "1시간 30분")
        #expect(Overlays.durationText(minutes: 720) == "12시간")
        #expect(Overlays.durationText(minutes: 1440) == "1일")
        #expect(Overlays.durationText(minutes: 7 * 1440) == "7일")
        #expect(AgentSettings.autoApproveChoices.max() == ApprovalQueue.maxAutoMinutes)
    }

    @Test func panelSaysHowLongAndWhatStillAsks() {
        let deadline = Date().addingTimeInterval(30)
        let lines = Overlays.autoOfferLines(minutes: 7 * 1440, autoExcept: true)
        #expect(lines[0].contains("7일"))
        #expect(lines != Overlays.autoOfferLines(minutes: 7 * 1440, autoExcept: false))
        let (view, countdown) = Overlays.autoOfferView(minutes: 7 * 1440, autoExcept: true, deadline: deadline, width: 680, now: deadline.addingTimeInterval(-30))
        #expect(countdown.stringValue.contains("30"))
        #expect(view.frame.width == 680 && view.frame.height > 200 && view.frame.height < 400)
        #expect(PanelKit.png(view) != nil)
    }
}
