import Darwin
import Foundation
import Testing
import RetouchIPC

/// 메뉴 막대 앱이 하나만 뜨게 하는 잠금
@Suite struct MenuAppLockTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("retouch-lock-\(UUID().uuidString)")
    var url: URL { dir.appendingPathComponent("state/menu-app.lock") }

    @Test func onlyOneHolderAtATime() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case .acquired(let fd) = MenuAppLock.acquire(at: url) else { Issue.record("처음에는 쥐어야 한다"); return }
        // 같은 프로세스라도 따로 연 파일은 막힌다 (다른 메뉴 막대 앱과 같다)
        #expect(MenuAppLock.acquire(at: url) == .heldByAnother)
        let started = Date()
        #expect(MenuAppLock.acquire(at: url, wait: 0.3) == .heldByAnother)
        #expect(Date().timeIntervalSince(started) >= 0.25)
        // 쥔 앱이 끝나면(파일이 닫히면) 다음 앱이 쥔다
        close(fd)
        guard case .acquired(let again) = MenuAppLock.acquire(at: url) else { Issue.record("풀린 뒤에는 쥐어야 한다"); return }
        close(again)
    }

    @Test func waitsForTheHolderToFinish() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case .acquired(let fd) = MenuAppLock.acquire(at: url) else { Issue.record("처음에는 쥐어야 한다"); return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { close(fd) }
        guard case .acquired(let next) = MenuAppLock.acquire(at: url, wait: 3) else { Issue.record("앞의 앱이 끝나면 쥐어야 한다"); return }
        close(next)
    }

    @Test func coreSeesTheHolderOnlyWhileItIsAlive() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!MenuAppLock.holderAlive(at: url))
        guard case .acquired(let fd) = MenuAppLock.acquire(at: url) else { Issue.record("처음에는 쥐어야 한다"); return }
        defer { close(fd) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "\(getpid())\n")
        let me = try #require(MenuAppLock.executableName(of: getpid()))
        #expect(MenuAppLock.holderAlive(at: url, executable: me))
        // 메뉴 막대 앱이 아닌 프로세스의 PID면 아니다
        #expect(!MenuAppLock.holderAlive(at: url))
        // 끝난 프로세스의 PID가 남아 있으면 아니다
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run()
        p.waitUntilExit()
        try "\(p.processIdentifier)\n".write(to: url, atomically: false, encoding: .utf8)
        #expect(!MenuAppLock.holderAlive(at: url, executable: "true"))
    }

    @Test func unusableLockFileIsNotADuplicate() {
        #expect(MenuAppLock.acquire(at: URL(fileURLWithPath: "/dev/null/menu-app.lock")) == .unavailable)
    }
}
