import Darwin
import Foundation

/// 훅과 MCP 서버를 띄운 에이전트 프로세스 찾기. 코어는 이 PID를 코드 서명으로 확인하고, 멈출 때 SIGSTOP으로 세운다.
public enum ProcessLookup {
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "ksh", "csh", "tcsh"]

    /// 실행 파일 경로 (proc_pidpath)
    public static func path(of pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    public static func parentPID(of pid: Int32) -> Int32? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard n == size else { return nil }
        return Int32(bitPattern: info.pbi_ppid)
    }

    /// 이 프로세스를 띄운 에이전트. Claude Code는 훅 명령을 셸로 실행하므로, 바로 위가 셸이면 그 위로 올라간다
    public static func agentParent() -> (pid: Int32, path: String?) {
        var pid = getppid()
        var path = self.path(of: pid)
        for _ in 0..<3 {
            guard let p = path, shells.contains(URL(fileURLWithPath: p).lastPathComponent),
                  let up = parentPID(of: pid), up > 1 else { break }
            pid = up
            path = self.path(of: up)
        }
        return (pid, path)
    }
}
