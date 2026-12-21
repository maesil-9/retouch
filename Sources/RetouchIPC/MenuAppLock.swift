import Darwin
import Foundation
import RetouchConfig

/// 메뉴 막대 앱이 하나만 뜨게 하는 잠금. 메뉴 막대 앱은 state/menu-app.lock을 flock으로 쥐고 자기 PID를 적어 둔다.
/// 잠금은 프로세스가 끝나면 저절로 풀린다. 코어는 잠금을 건드리지 않고, 적힌 PID가 살아 있는 메뉴 막대 앱인지만 본다
/// (오래 도는 코어 안에서는 macOS의 실행 중인 앱 목록이 메뉴 막대 앱을 빠뜨릴 때가 있다)
public enum MenuAppLock {
    public enum Claim: Equatable {
        /// 쥐었다. fd는 프로세스가 끝날 때까지 닫지 않는다
        case acquired(Int32)
        /// 다른 메뉴 막대 앱이 쥐고 있다
        case heldByAnother
        /// 잠금 파일을 열 수 없다. 잠금 없이 뜬다
        case unavailable
    }

    public static var url: URL { RetouchPaths.state.appendingPathComponent("menu-app.lock") }

    /// 잠금을 쥔다. 다른 앱이 쥐고 있으면 wait초까지 0.1초마다 다시 해 본다 (끝나는 중인 앞의 앱을 기다린다)
    public static func acquire(at url: URL = url, wait: TimeInterval = 0) -> Claim {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return .unavailable }
        let deadline = Date().addingTimeInterval(wait)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            guard err == EWOULDBLOCK || err == EINTR else { close(fd); return .unavailable }
            guard Date() < deadline else { close(fd); return .heldByAnother }
            usleep(100_000)
        }
        ftruncate(fd, 0)
        _ = "\(getpid())\n".withCString { pwrite(fd, $0, strlen($0), 0) }
        return .acquired(fd)
    }

    /// 잠금을 쥔 메뉴 막대 앱이 살아 있는가. 적힌 PID가 살아 있고 그 실행 파일 이름이 executable일 때만 참
    public static func holderAlive(at url: URL = url, executable: String = RetouchIPC.menuAppExecutable) -> Bool {
        guard let s = try? String(contentsOf: url, encoding: .utf8),
              let pid = Int32(s.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0,
              let name = executableName(of: pid) else { return false }
        return name == executable
    }

    /// 프로세스의 실행 파일 이름. 없는 프로세스면 nil
    public static func executableName(of pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        guard pid > 0, proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buf)).lastPathComponent
    }
}
