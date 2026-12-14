import Darwin
import Foundation

/// 코어를 띄워도 되는지 정한다.
/// launchd는 로그인할 때 코어를 띄우고, 앱이나 명령줄 도구가 Mach 서비스에 연결해도 띄운다.
/// 사람이 메뉴에서 Retouch를 껐으면, 같은 로그인 세션에서는 앱을 다시 열 때까지 뜨지 않는다.
public enum CoreLaunch {
    public struct RunRecord: Codable, Equatable, Sendable {
        /// 로그인 세션 (감사 세션 id)
        public var session: Int32
        /// 사람이 메뉴에서 껐다
        public var quitByUser: Bool
        public var time: Date

        public init(session: Int32, quitByUser: Bool, time: Date = Date()) {
            self.session = session; self.quitByUser = quitByUser; self.time = time
        }
    }

    public static var runRecord: URL { RetouchPaths.state.appendingPathComponent("core-run.json") }
    /// 앱이 코어를 띄워 달라고 남기는 표시. 수정 시각만 본다
    public static var startRequest: URL { RetouchPaths.state.appendingPathComponent("start-request") }
    /// 이보다 오래된 요청은 무시한다
    public static let requestFresh: TimeInterval = 30

    public static var currentSession: Int32 {
        var info = auditinfo_addr_t()
        guard getaudit_addr(&info, Int32(MemoryLayout<auditinfo_addr_t>.size)) == 0 else { return -1 }
        return info.ai_asid
    }

    /// 순수 판단. 앱의 요청이 가장 우선이고, 같은 세션이면 사람이 껐는지만 보고, 새 세션(로그인)이면 설정을 따른다
    public static func shouldRun(record: RunRecord?, session: Int32, requestAge: TimeInterval?, openAtLogin: Bool) -> Bool {
        if let a = requestAge, a > -5, a < requestFresh { return true }
        if let r = record, r.session == session { return !r.quitByUser }
        return openAtLogin
    }

    public static func shouldRunNow(openAtLogin: Bool, now: Date = Date()) -> Bool {
        let record = JSONFile.read(RunRecord.self, from: runRecord)
        let modified = (try? FileManager.default.attributesOfItem(atPath: startRequest.path))?[.modificationDate] as? Date
        return shouldRun(record: record, session: currentSession, requestAge: modified.map { now.timeIntervalSince($0) },
                         openAtLogin: openAtLogin)
    }

    /// 앱이 부른다: 코어를 띄우기 전에 남긴다
    public static func requestStart() {
        RetouchPaths.ensure()
        try? Data().write(to: startRequest)
    }

    public static func markRunning() {
        RetouchPaths.ensure()
        try? JSONFile.write(RunRecord(session: currentSession, quitByUser: false), to: runRecord)
        try? FileManager.default.removeItem(at: startRequest)
    }

    public static func markQuit() {
        try? JSONFile.write(RunRecord(session: currentSession, quitByUser: true), to: runRecord)
    }
}
