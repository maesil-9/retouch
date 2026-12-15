import AppKit
import Darwin
import EventGate
import Foundation
import RetouchConfig
import RetouchIPC

/// 에이전트 프로세스를 알아보고, 멈출 때 세우고, 재개 때 깨운다.
/// 에이전트는 코드 서명과 부모 프로세스로 알아본다. 자기가 밝힌 이름은 믿지 않는다.
final class AgentProcesses {
    struct Known {
        var pid: pid_t
        /// 프로세스 시작 시각. PID가 재사용되었는지 가린다
        var started: UInt64
        var signer: CodeIdentity.Signer
        var via: String
        var seen: Date
    }

    /// 훅을 부른 부모, MCP 연결 상대, 합성 입력을 보낸 에이전트
    private(set) var known: [pid_t: Known] = [:]
    private var classCache: [pid_t: SourceClass] = [:]
    /// 서명 조회는 느릴 수 있어 (PID, 시작 시각)으로 기억한다
    private var signerCache: [pid_t: (started: UInt64, signer: CodeIdentity.Signer)] = [:]
    var settings = AgentSettings()

    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "ksh", "csh", "tcsh"]

    // MARK: 등록

    func register(pid: pid_t, via: String) -> Known? {
        guard pid > 1, pid != getpid(), Self.alive(pid), let started = Self.startTime(pid) else { return nil }
        if var k = known[pid], k.started == started {
            k.seen = Date()
            known[pid] = k
            return k
        }
        let k = Known(pid: pid, started: started, signer: signer(pid), via: via, seen: Date())
        known[pid] = k
        classCache.removeAll()
        return k
    }

    func prune() {
        for (pid, k) in known where Self.startTime(pid) != k.started { known[pid] = nil }
        classCache = classCache.filter { Self.alive($0.key) }
        signerCache = signerCache.filter { Self.startTime($0.key) == $0.value.started }
    }

    func signer(_ pid: pid_t) -> CodeIdentity.Signer {
        let started = Self.startTime(pid) ?? 0
        if let c = signerCache[pid], c.started == started { return c.signer }
        let s = CodeIdentity.signer(pid: pid)
        signerCache[pid] = (started, s)
        return s
    }

    // MARK: 합성 입력을 보낸 프로세스의 분류

    func classify(_ pid: pid_t) -> SourceClass {
        if let c = classCache[pid] { return c }
        let c = computeClass(pid)
        classCache[pid] = c
        return c
    }

    private func computeClass(_ pid: pid_t) -> SourceClass {
        let chain = Self.ancestry(pid, depth: 12)
        let bundles = chain.compactMap { Self.bundleID(of: $0) }
        if bundles.contains(where: { settings.notAgents.contains($0) }) { return .notAgent }
        if chain.contains(where: { known[$0] != nil }) { return .agent }
        let names = chain.compactMap { Self.path(of: $0).map { URL(fileURLWithPath: $0).lastPathComponent } }
        for k in settings.knownAgents where bundles.contains(k) || names.contains(k) { return .agent }
        return .other
    }

    // MARK: 세우기와 깨우기

    /// 멈출 때 세울 프로세스를 부모가 앞서는 순서로 돌려준다 (깨울 때는 거꾸로 깨운다).
    /// 확인된 에이전트와 그 자손 가운데 Apple 서명이 아니고, notAgents와 Retouch가 아닌 것.
    /// - 터미널에서 도는 에이전트(제어 터미널이 있음)는 본체 대신 자손만 세운다.
    ///   본체를 세우면 셸이 작업을 백그라운드로 돌려, 깨운 뒤에도 터미널 입력을 못 받기 때문이다.
    /// - 대화형 셸이 띄운 작업(셸과 다른 프로세스 그룹)과 그 아래는 세우지 않는다. 같은 이유로 셸이 작업을
    ///   멈춘 것으로 처리하고, 그것은 사람이 터미널에서 돌린 것이기도 하다.
    func stopTargets(extra: [pid_t]) -> [pid_t] {
        prune()
        var roots = Set(known.keys)
        roots.formUnion(extra)
        var out: [pid_t] = []
        var seen = Set<pid_t>()
        for pid in roots.sorted() where Self.alive(pid) && pid != getpid() {
            if signer(pid).isApple { continue }
            if let b = Self.bundleID(of: pid), settings.notAgents.contains(b) || b.hasPrefix("local.retouch") { continue }
            if !Self.hasControllingTTY(pid), seen.insert(pid).inserted { out.append(pid) }
            for d in Self.descendants(of: pid, skipJobsOfInteractiveShells: true) where seen.insert(d).inserted {
                out.append(d)
            }
        }
        // 자기 자신과 그 조상(이 코어를 띄운 launchd 등)은 절대 세우지 않는다
        let mine = Set(Self.ancestry(getpid(), depth: 12))
        return out.filter { pid in
            if mine.contains(pid) { return false }
            // Retouch 자신의 명령줄 도구(MCP 서버 등)와 notAgents 앱은 자손이어도 세우지 않는다
            if let b = Self.bundleID(of: pid), b.hasPrefix("local.retouch") || settings.notAgents.contains(b) { return false }
            return !signer(pid).isApple
        }
    }

    @discardableResult
    static func signal(_ pids: [pid_t], _ sig: Int32) -> [pid_t] {
        pids.filter { kill($0, sig) == 0 }
    }

    // MARK: 프로세스 조회

    static func alive(_ pid: pid_t) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }

    static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    static func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    static func parent(of pid: pid_t) -> pid_t? {
        guard let i = bsdInfo(pid) else { return nil }
        let p = pid_t(i.pbi_ppid)
        return p > 0 ? p : nil
    }

    /// 프로세스 시작 시각 (마이크로초). 없는 프로세스면 nil
    static func startTime(_ pid: pid_t) -> UInt64? {
        guard pid > 0, let i = bsdInfo(pid) else { return nil }
        return i.pbi_start_tvsec &* 1_000_000 &+ i.pbi_start_tvusec
    }

    static func isShell(_ pid: pid_t) -> Bool {
        guard let p = path(of: pid) else { return false }
        return shells.contains(URL(fileURLWithPath: p).lastPathComponent)
    }

    /// 터미널을 쥔 대화형 셸: 셸이고, 제어 터미널이 있고, 자기 프로세스 그룹의 우두머리다
    /// (`sh -c`로 불린 셸은 부모의 프로세스 그룹에 남는다)
    static func isInteractiveShell(_ pid: pid_t) -> Bool {
        guard isShell(pid), hasControllingTTY(pid), let i = bsdInfo(pid) else { return false }
        return pid_t(i.pbi_pgid) == pid
    }

    static func hasControllingTTY(_ pid: pid_t) -> Bool {
        guard let i = bsdInfo(pid) else { return false }
        return i.e_tdev != UInt32.max && i.e_tdev != 0
    }

    /// 자신부터 위로 (launchd 직전까지)
    static func ancestry(_ pid: pid_t, depth: Int) -> [pid_t] {
        var out: [pid_t] = [pid]
        var cur = pid
        for _ in 0..<depth {
            guard let p = parent(of: cur), p > 1, !out.contains(p) else { break }
            out.append(p)
            cur = p
        }
        return out
    }

    /// 명령줄 인자를 공백으로 이어서 (KERN_PROCARGS2). 같은 사용자의 프로세스만 읽힌다
    static func commandLine(_ pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard pid > 0, sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = MemoryLayout<Int32>.size
        // 실행 파일 경로와 그 뒤의 0 채움을 건너뛴다
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var args: [String] = []
        var start = i
        while i < size, args.count < argc {
            if buf[i] == 0 {
                args.append(String(decoding: buf[start..<i], as: UTF8.self))
                start = i + 1
            }
            i += 1
        }
        return args.joined(separator: " ")
    }

    /// 작업 폴더. 같은 사용자의 프로세스만 읽힌다
    static func workingDirectory(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    static func children(of pid: pid_t) -> [pid_t] {
        var buf = [pid_t](repeating: 0, count: 512)
        let n = proc_listchildpids(pid, &buf, Int32(buf.count * MemoryLayout<pid_t>.size))
        guard n > 0 else { return [] }
        return Array(buf.prefix(Int(n))).filter { $0 > 0 }
    }

    /// 자손을 부모가 앞서는 순서로 (너비 우선)
    static func descendants(of pid: pid_t, skipJobsOfInteractiveShells: Bool = false) -> [pid_t] {
        var out: [pid_t] = []
        var seen = Set<pid_t>([pid])
        var queue = children(of: pid).map { ($0, pid) }
        var i = 0
        while i < queue.count, out.count < 2000 {
            let (p, parent) = queue[i]; i += 1
            guard seen.insert(p).inserted else { continue }
            if skipJobsOfInteractiveShells, isInteractiveShell(parent),
               let a = bsdInfo(p), let b = bsdInfo(parent), a.pbi_pgid != b.pbi_pgid { continue }
            out.append(p)
            queue.append(contentsOf: children(of: p).map { ($0, p) })
        }
        return out
    }

    /// 실행 파일을 감싼 가장 바깥 .app의 번들 id
    static func bundleID(of pid: pid_t) -> String? {
        if let app = NSRunningApplication(processIdentifier: pid), let b = app.bundleIdentifier { return b }
        guard let p = path(of: pid), let r = p.range(of: ".app/") else { return nil }
        let appPath = String(p[..<r.lowerBound]) + ".app"
        return Bundle(path: appPath)?.bundleIdentifier
    }
}
