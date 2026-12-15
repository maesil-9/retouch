import Foundation
@testable import RetouchCoreKit
import RetouchIPC
import Testing

/// 기다리는 에이전트를 차례로 돌기, 오래 기다린 에이전트 다시 알리기
struct AgentTourTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func w(_ id: Int32, _ kind: AgentNotice.Kind, ago: TimeInterval) -> WaitingAgent {
        WaitingAgent(id: id, name: "Claude Code", kind: kind, message: nil, since: t0.addingTimeInterval(-ago))
    }

    @Test func waitingComesOldestFirstThenDoneNewestFirst() {
        let list = [w(1, .done, ago: 50), w(2, .waiting, ago: 10), w(3, .waiting, ago: 90), w(4, .done, ago: 5)]
        #expect(AgentTour.order(list) == [3, 2, 4, 1])
    }

    @Test func repeatedCallsStepThroughTheFirstOrderEvenAfterTheListEmpties() {
        var tour = AgentTour()
        let list = [w(1, .waiting, ago: 30), w(2, .waiting, ago: 20), w(3, .done, ago: 5)]
        let a = tour.next(waiting: list, fallback: nil, now: t0, alive: { _ in true })
        #expect(a?.pid == 1 && a?.position == 1 && a?.count == 3)
        // 앱으로 가면 같은 앱의 기다림 표시가 지워진다. 그래도 처음 정한 차례대로 다음으로 간다
        let b = tour.next(waiting: [], fallback: 9, now: t0.addingTimeInterval(20), alive: { _ in true })
        #expect(b?.pid == 2 && b?.position == 2)
        let c = tour.next(waiting: [], fallback: 9, now: t0.addingTimeInterval(40), alive: { _ in true })
        #expect(c?.pid == 3 && c?.position == 3)
        // 끝나면 처음으로
        let d = tour.next(waiting: [], fallback: 9, now: t0.addingTimeInterval(60), alive: { _ in true })
        #expect(d?.pid == 1 && d?.position == 1)
    }

    @Test func deadAgentsAreSkippedAndNewWaitersJoinTheEnd() {
        var tour = AgentTour()
        _ = tour.next(waiting: [w(1, .waiting, ago: 30), w(2, .waiting, ago: 20)], fallback: nil, now: t0, alive: { _ in true })
        let next = tour.next(waiting: [w(5, .waiting, ago: 1)], fallback: nil, now: t0.addingTimeInterval(10), alive: { $0 != 2 })
        #expect(next?.pid == 5 && next?.position == 2 && next?.count == 2)
    }

    @Test func aLongPauseStartsOverFromTheCurrentList() {
        var tour = AgentTour()
        _ = tour.next(waiting: [w(1, .waiting, ago: 30), w(2, .waiting, ago: 20)], fallback: nil, now: t0, alive: { _ in true })
        let later = tour.next(waiting: [w(2, .waiting, ago: 20)], fallback: nil, now: t0.addingTimeInterval(AgentTour.window + 1), alive: { _ in true })
        #expect(later?.pid == 2 && later?.count == 1)
    }

    @Test func withNothingWaitingGoesToTheMostRecentAgentOrNowhere() {
        var tour = AgentTour()
        #expect(tour.next(waiting: [], fallback: 7, now: t0, alive: { _ in true })?.pid == 7)
        var empty = AgentTour()
        #expect(empty.next(waiting: [], fallback: 7, now: t0, alive: { _ in false }) == nil)
    }

    @Test func remindsOnceAfterTheChosenMinutes() {
        let old = w(1, .waiting, ago: 6 * 60), fresh = w(2, .waiting, ago: 60), done = w(3, .done, ago: 20 * 60)
        #expect(AgentTour.dueReminder([old, fresh, done], reminded: [:], minutes: 5, now: t0)?.id == 1)
        #expect(AgentTour.dueReminder([old, fresh, done], reminded: [1: old.since], minutes: 5, now: t0) == nil)
        // 다시 기다리기 시작하면 (시작 시각이 바뀌면) 다시 알릴 수 있다
        #expect(AgentTour.dueReminder([old], reminded: [1: old.since.addingTimeInterval(-600)], minutes: 5, now: t0)?.id == 1)
        #expect(AgentTour.dueReminder([old], reminded: [:], minutes: 0, now: t0) == nil)
        #expect(AgentTour.dueReminder([old], reminded: [:], minutes: 10, now: t0) == nil)
    }

}
