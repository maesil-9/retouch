import Foundation
import RetouchIPC

/// 기다리는 에이전트를 차례로 돈다. '기다리는 에이전트로 가기'를 잇달아 부르면 다음 에이전트로 간다
struct AgentTour {
    /// 잇달아 부른 것으로 보는 간격. 그 에이전트 창을 읽고 다시 부를 만큼은 둔다
    static let window: TimeInterval = 90

    private(set) var stops: [pid_t] = []
    private(set) var index = 0
    private(set) var last: Date?

    /// 도는 차례: 사람을 기다리는 에이전트는 오래 기다린 것부터, 그다음 할 일을 마친 에이전트는 최근 것부터
    static func order(_ waiting: [WaitingAgent]) -> [pid_t] {
        let w = waiting.filter { $0.kind == .waiting }.sorted { $0.since < $1.since }
        let d = waiting.filter { $0.kind == .done }.sorted { $0.since > $1.since }
        return (w + d).map { pid_t($0.id) }
    }

    /// 다음에 갈 에이전트와 그 차례(1부터), 모두 몇인지.
    /// 처음 부르거나 간격이 길면 지금 목록으로 차례를 정하고, 목록이 비었으면 fallback(가장 최근에 움직인 에이전트)으로 간다.
    /// 잇달아 부르면 처음 정한 차례대로 다음으로 가고, 끝나면 처음으로 돌아간다. 그새 새로 기다리기 시작한 에이전트는 끝에 붙인다.
    /// 앱으로 가면 그 앱에서 도는 에이전트의 기다림 표시가 지워지므로, 목록이 아니라 처음 정한 차례를 따른다
    mutating func next(waiting: [WaitingAgent], fallback: pid_t?, now: Date, alive: (pid_t) -> Bool) -> (pid: pid_t, position: Int, count: Int)? {
        if let last, now.timeIntervalSince(last) >= 0, now.timeIntervalSince(last) < Self.window, !stops.isEmpty {
            for p in Self.order(waiting) where !stops.contains(p) { stops.append(p) }
            let live = stops.filter(alive)
            if !live.isEmpty {
                for step in 1...stops.count {
                    let j = (index + step) % stops.count
                    guard alive(stops[j]) else { continue }
                    index = j
                    self.last = now
                    return (stops[j], live.firstIndex(of: stops[j])! + 1, live.count)
                }
            }
        }
        stops = Self.order(waiting).filter(alive)
        if stops.isEmpty, let fallback, alive(fallback) { stops = [fallback] }
        guard !stops.isEmpty else { last = nil; return nil }
        index = 0
        last = now
        return (stops[0], 1, stops.count)
    }

    /// 오래 사람을 기다린 에이전트 가운데 아직 다시 알리지 않은 것 (가장 오래 기다린 것). reminded는 다시 알린 기다림의 시작 시각
    static func dueReminder(_ waiting: [WaitingAgent], reminded: [pid_t: Date], minutes: Int, now: Date) -> WaitingAgent? {
        guard minutes > 0 else { return nil }
        return waiting.filter {
            $0.kind == .waiting && reminded[pid_t($0.id)] != $0.since && now.timeIntervalSince($0.since) >= TimeInterval(minutes * 60)
        }.min { $0.since < $1.since }
    }
}
