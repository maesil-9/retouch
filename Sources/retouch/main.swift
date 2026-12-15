import AgentBridge
import Darwin
import Foundation
import RetouchIPC

// retouch 명령줄 도구. 훅 응답, 상태 조회, 멈추기, MCP 서버, 연동 설치만 한다.
// 재개, 승인, 동작 실행 명령은 일부러 없다 (풀기는 트랙패드 ✓나 Touch ID로만).

signal(SIGPIPE, SIG_IGN)

let helpText = String(localized: """
retouch \(RetouchVersion.current): Retouch 명령줄 도구

사용법: retouch <명령> [옵션]

에이전트 연동
  hook pre-tool-use     도구 실행 전 훅으로 불린다 (표준 입력의 JSON을 읽어 코어에 묻는다)
  hook permission-request
                        Claude Code가 사람에게 권한을 물을 때 불린다 (승인 패널에 띄운다)
  hook notification     에이전트가 사람을 기다린다는 알림 훅으로 불린다
  hook stop             에이전트가 할 일을 마쳤다는 훅으로 불린다
                        훅마다 --agent claude|codex|cursor|antigravity (기본 claude)
  mcp                   MCP 서버를 표준 입출력으로 실행한다 (에이전트가 띄운다)

상태와 멈추기
  status [--json]       코어 상태를 보여 준다
  freeze [이유…]        모든 에이전트를 멈춘다. 재개는 트랙패드 ✓나 Touch ID로만 할 수 있다

설치
  install-hook          ~/.claude/settings.json에 Retouch 훅을 넣는다
  uninstall-hook        그 훅을 뺀다 (멈춤 중에는 할 수 없다)
  print-managed-hook    관리자용 관리형 설정 조각을 출력한다
  install-mcp           ~/.claude.json에 retouch MCP 서버를 등록한다
  uninstall-mcp         그 등록을 지운다
  uninstall --yes       훅, MCP 등록, ~/Library/Application Support/Retouch를 지운다

기타
  version               버전을 출력한다
  help                  이 도움말

Retouch는 실수하거나 화면을 잘못 읽은 에이전트를 사람이 즉시 세우는 안전장치입니다.
같은 사용자 계정에서 셸을 쥔 채 작정하고 우회하는 프로그램을 가두는 보안 경계는 아닙니다.
""")

func eprint(_ s: String) {
    try? FileHandle.standardError.write(contentsOf: Data((s + "\n").utf8))
}

func oprint(_ s: String) {
    try? FileHandle.standardOutput.write(contentsOf: Data((s + "\n").utf8))
}

/// 코어에 짧게 묻는다
func ask(_ req: IPCRequest, timeout: TimeInterval = 3) -> Result<IPCResponse, Error> {
    Result { try CoreClient.shared.requestSync(req, timeout: timeout) }
}

/// 지금 멈춤 중인가. 코어가 답하지 않으면 상태 파일로, 그것도 읽을 수 없으면 멈춘 것으로 본다
func frozenNow() -> Bool {
    if case .success(.status(let s)) = ask(.status) {
        return s.freeze.frozen || s.control == .frozen
    }
    return HookFallback.decide(freezeFileURL: HookFallback.defaultFreezeFileURL).decision == .deny
}

// MARK: - hook

/// 훅의 결과를 한 번만 출력하고 끝낸다 (감시 타이머와 본 흐름이 겨루어도)
final class HookFinisher: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    let agent: AgentKind
    let stage: HookStage
    init(agent: AgentKind, stage: HookStage) { self.agent = agent; self.stage = stage }

    func finish(_ reply: HookReply) -> Never {
        lock.lock()
        if done {
            lock.unlock()
            while true { sleep(60) }
        }
        done = true
        let out = HookOutput.render(reply, agent: agent, stage: stage)
        if !out.isEmpty {
            try? FileHandle.standardOutput.write(contentsOf: Data((out + "\n").utf8))
        }
        exit(0)
    }
}

func runHook(_ args: [String]) -> Never {
    var agent = AgentKind.claude
    if let i = args.firstIndex(of: "--agent"), i + 1 < args.count, let k = AgentKind(rawValue: args[i + 1]) { agent = k }
    let stage: HookStage
    switch args.first {
    case "pre-tool-use": stage = .preToolUse
    case "permission-request": stage = .permissionRequest
    case "notification", "stop":
        // 알리기만 한다. 아무것도 출력하지 않고 늘 0으로 끝나 에이전트의 흐름을 바꾸지 않는다
        let input = (try? FileHandle.standardInput.readToEnd()) ?? Data()
        let parent = ProcessLookup.agentParent()
        if let notice = NoticeInput.parse(input, event: args[0], agent: agent, parentPID: parent.pid) {
            _ = try? CoreClient.shared.requestSync(.agentNotice(notice), timeout: 2)
        }
        exit(0)
    default:
        // 모르는 훅 이벤트는 아무것도 출력하지 않아 에이전트의 원래 흐름으로 넘긴다
        exit(0)
    }
    let finisher = HookFinisher(agent: agent, stage: stage)
    let freezeURL = HookFallback.defaultFreezeFileURL

    // 훅 제한(120초)보다 먼저 스스로 결정한다
    let watchdog = Thread {
        Thread.sleep(forTimeInterval: 100)
        let reply = HookFallback.decide(freezeFileURL: freezeURL)
        AuditLog.shared.append(event: "hook.fallback", fields: ["decision": reply.decision.rawValue, "error": "시간 초과"])
        finisher.finish(reply)
    }
    watchdog.start()

    let input = (try? FileHandle.standardInput.readToEnd()) ?? Data()
    let parent = ProcessLookup.agentParent()
    let reply = HookRunner.decide(
        input: input, agent: agent, stage: stage, parentPID: parent.pid, parentPath: parent.path,
        core: { try CoreClient.shared.requestSync($0, timeout: 62) },
        freezeFileURL: freezeURL, audit: AuditLog.shared)
    finisher.finish(reply)
}

// MARK: - status

func iso(_ d: Date?) -> String {
    guard let d else { return "-" }
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f.string(from: d)
}

func hookStateText() -> String {
    switch ClaudeIntegration.hookState() {
    case .notInstalled: return String(localized: "설치 안 됨")
    case .installed(let c): return String(localized: "사용자 설정에 있음 (\(c))")
    case .managed(let c): return String(localized: "관리형 설정에 있음 (\(c))")
    }
}

func runStatus(_ args: [String]) -> Int32 {
    let json = args.contains("--json")
    switch ask(.status) {
    case .success(.status(let s)):
        if json {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            enc.dateEncodingStrategy = .iso8601
            guard let d = try? enc.encode(s) else { eprint(String(localized: "상태를 JSON으로 바꾸지 못했습니다")); return 1 }
            oprint(String(decoding: d, as: UTF8.self))
            return 0
        }
        let control: String
        switch s.control {
        case .agent: control = String(localized: "에이전트")
        case .human: control = String(localized: "사람 (넘겨받음)")
        case .frozen: control = String(localized: "멈춤")
        }
        let frozenLine: String
        if s.freeze.frozen {
            let since = iso(s.freeze.since)
            frozenLine = s.freeze.reason.map(FreezeState.displayReason).map { String(localized: "멈춤: 예, \(since)부터 (\($0))") }
                ?? String(localized: "멈춤: 예, \(since)부터")
        } else {
            frozenLine = String(localized: "멈춤: 아니요")
        }
        let tap = s.eventTapActive ? String(localized: "켜짐") : String(localized: "꺼짐")
        let classic = s.enabled ? String(localized: "켜짐") : String(localized: "꺼짐")
        var lines = [
            String(localized: "Retouch \(s.version) (코어 PID \(String(s.pid)))"),
            String(localized: "제어: \(control)"),
            frozenLine,
            s.axTrusted ? String(localized: "손쉬운 사용 권한: 있음") : String(localized: "손쉬운 사용 권한: 없음"),
            s.secureInput ? String(localized: "이벤트 탭: \(tap) (보안 입력 켜짐)") : String(localized: "이벤트 탭: \(tap)"),
            s.pausedUntil.map { String(localized: "고전 제스처: \(classic), \(iso($0))까지 일시 정지") } ?? String(localized: "고전 제스처: \(classic)"),
        ]
        if !s.freeze.stoppedPIDs.isEmpty {
            let pids = s.freeze.stoppedPIDs.map(String.init).joined(separator: ", ")
            lines.append(String(localized: "세운 프로세스: \(pids)"))
        }
        let devices = s.devices.isEmpty ? String(localized: "없음") : s.devices.map {
            $0.alive ? String(localized: "\($0.name)(살아 있음)") : String(localized: "\($0.name)(응답 없음)")
        }.joined(separator: ", ")
        lines.append(String(localized: "장치: \(devices)"))
        let hook = hookStateText()
        lines.append(s.hookSeen.map { String(localized: "훅: \(hook), 마지막 호출 \(iso($0))") } ?? String(localized: "훅: \(hook)"))
        let mcp = ClaudeIntegration.mcpInstalled() ? String(localized: "등록됨") : String(localized: "등록 안 됨")
        if s.mcpClients.isEmpty {
            lines.append(String(localized: "MCP: \(mcp)"))
        } else {
            let clients = s.mcpClients.joined(separator: ", ")
            lines.append(String(localized: "MCP: \(mcp), 연결: \(clients)"))
        }
        if let until = s.autoApproveUntil { lines.append(String(localized: "자동 승인 중: \(iso(until))까지 모든 승인 요청을 허용")) }
        if let a = s.pendingApproval {
            if let n = a.count, n > 1 { lines.append(String(localized: "승인 대기 \(n)개: 첫 요청 \(a.tool) (\(a.agent))")) }
            else { lines.append(String(localized: "승인 대기: \(a.tool) (\(a.agent)), \(iso(a.expires))까지")) }
        }
        for g in s.grants ?? [] { lines.append(String(localized: "묶음 승인: \(g.what) (\(g.agent)), \(iso(g.until))까지")) }
        for w in s.waiting ?? [] {
            let since = iso(w.since)
            let head = w.kind == .waiting ? String(localized: "사람을 기다림: \(w.name) (\(since))") : String(localized: "할 일을 마침: \(w.name) (\(since))")
            lines.append(head + (w.message.map { " \($0)" } ?? ""))
        }
        if let l = s.channelListeners, !l.isEmpty {
            let sessions = l.joined(separator: ", ")
            lines.append(String(localized: "채널을 기다리는 세션: \(sessions)"))
        }
        if let act = s.activity, !act.isEmpty {
            lines.append(String(localized: "최근 에이전트 활동:"))
            for a in act.suffix(8) { lines.append("  \(iso(a.at)) \(a.agent): \(a.text)") }
        }
        if !s.pendingSafetyChanges.isEmpty {
            let changes = s.pendingSafetyChanges.joined(separator: "; ")
            lines.append(String(localized: "✓ 확인을 기다리는 안전 설정: \(changes)"))
        }
        if let e = s.configError { lines.append(String(localized: "설정 오류: \(e)")) }
        if let r = s.recording { lines.append(String(localized: "녹화 중: \(r)")) }
        oprint(lines.joined(separator: "\n"))
        return 0
    case .success(let other):
        let reply = String(describing: other)
        eprint(String(localized: "코어가 예상하지 못한 답을 보냈습니다: \(reply)"))
        return 1
    case .failure(let e):
        let frozen = FreezeFile.frozenFlag(at: HookFallback.defaultFreezeFileURL)
        if json {
            var obj: [String: Any] = ["coreReachable": false, "error": e.localizedDescription]
            obj["frozen"] = frozen.map { $0 as Any } ?? NSNull()
            if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                oprint(String(decoding: d, as: UTF8.self))
            }
        } else {
            eprint(e.localizedDescription)
            let f: String
            switch frozen {
            case true?: f = String(localized: "멈춤 (훅은 모든 도구 호출을 거부합니다)")
            case false?: f = String(localized: "멈춤 아님")
            case nil: f = FileManager.default.fileExists(atPath: HookFallback.defaultFreezeFileURL.path)
                ? String(localized: "읽을 수 없음 (훅은 거부합니다)") : String(localized: "기록 없음")
            }
            eprint(String(localized: "저장된 멈춤 상태: \(f)"))
            let hook = hookStateText()
            eprint(String(localized: "훅: \(hook)"))
        }
        return 1
    }
}

// MARK: - freeze

func runFreeze(_ args: [String]) -> Int32 {
    let joined = args.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    let reason = joined.isEmpty ? "명령줄에서 멈춤" : String(joined.prefix(200))
    switch ask(.freeze(reason: reason), timeout: 5) {
    case .success(.ok):
        oprint(String(localized: "멈췄습니다. 재개는 트랙패드 ✓나 Touch ID로만 할 수 있습니다."))
        return 0
    case .success(.error(let m)):
        eprint(String(localized: "코어가 멈추지 못했습니다: \(m)"))
    case .success(let other):
        let reply = String(describing: other)
        eprint(String(localized: "코어가 예상하지 못한 답을 보냈습니다: \(reply)"))
    case .failure(let e):
        eprint(e.localizedDescription)
    }
    // 코어가 멈추지 못하면 상태 파일에 직접 남긴다. 훅은 이 파일을 보고 거부하고, 코어는 다시 뜨며 복원한다
    do {
        try FreezeFile.markFrozen(reason: reason)
        AuditLog.shared.append(event: "freeze.cli-fallback", fields: ["reason": reason])
        oprint(String(localized: "코어 대신 멈춤 상태 파일에 기록했습니다. 훅은 모든 도구 호출을 거부합니다."))
        oprint(String(localized: "재개는 트랙패드 ✓나 Touch ID로만 할 수 있습니다."))
        return 0
    } catch {
        eprint(String(localized: "멈춤 상태 파일에도 쓰지 못했습니다: \(error.localizedDescription)"))
        return 1
    }
}

// MARK: - 설치

/// failure는 실패했을 때 앞에 붙일 한 마디 ("훅 설치 실패")
func attempt(_ failure: String, _ body: () throws -> Void) -> Int32 {
    do {
        try body()
        return 0
    } catch {
        eprint("\(failure): \(error.localizedDescription)")
        return 1
    }
}

/// message는 멈춤 중이라 거절할 때 보일 문장
func refuseWhileFrozen(_ message: String) -> Bool {
    guard frozenNow() else { return false }
    eprint(message)
    return true
}

func runInstallHook() -> Int32 {
    let path = ClaudeIntegration.cliPath
    let r = attempt(String(localized: "훅 설치 실패")) { try ClaudeIntegration.installHook(cliPath: path) }
    guard r == 0 else { return r }
    oprint(String(localized: "Claude Code 훅(PreToolUse, PermissionRequest, Notification, Stop)을 설치했습니다: \(ClaudeIntegration.defaultSettingsURL.path)"))
    oprint(String(localized: "명령: \(path) hook pre-tool-use"))
    oprint(String(localized: "이미 열려 있는 Claude Code 세션은 /hooks에서 확인하거나 다시 시작하세요."))
    if case .managed = ClaudeIntegration.hookState() {
        oprint(String(localized: "관리형 설정에도 Retouch 훅이 있습니다."))
    } else {
        oprint(String(localized: "에이전트가 훅을 지우지 못하게 하려면 관리형 설정에 넣으세요: retouch print-managed-hook"))
    }
    return 0
}

func runUninstallHook() -> Int32 {
    if refuseWhileFrozen(String(localized: "멈춤 중에는 훅을 제거할 수 없습니다. 트랙패드 ✓나 Touch ID로 재개한 뒤 다시 시도하세요.")) { return 1 }
    let r = attempt(String(localized: "훅 제거 실패")) { try ClaudeIntegration.uninstallHook() }
    guard r == 0 else { return r }
    oprint(String(localized: "사용자 설정에서 Retouch 훅을 뺐습니다."))
    if case .managed = ClaudeIntegration.hookState() {
        oprint(String(localized: "관리형 설정(/Library/Application Support/ClaudeCode/managed-settings.json)의 훅은 관리자가 직접 지워야 합니다."))
    }
    return 0
}

func runPrintManagedHook() -> Int32 {
    oprint(ClaudeIntegration.managedSettingsSnippet())
    eprint("")
    eprint(String(localized: "위 내용을 관리자 권한으로 /Library/Application Support/ClaudeCode/managed-settings.json에 넣으세요."))
    eprint(String(localized: "이미 파일이 있으면 hooks.PreToolUse 배열에 항목을 더하세요. 관리형 설정은 에이전트가 고칠 수 없습니다."))
    return 0
}

func runInstallMCP() -> Int32 {
    let r = attempt(String(localized: "MCP 서버 등록 실패")) { try ClaudeIntegration.installMCP() }
    guard r == 0 else { return r }
    oprint(String(localized: "Claude Code에 retouch MCP 서버를 등록했습니다 (~/.claude.json, 사용자 범위)."))
    oprint(String(localized: "Claude Code를 다시 시작하면 /mcp에 보입니다."))
    return 0
}

func runUninstallMCP() -> Int32 {
    let r = attempt(String(localized: "MCP 서버 등록 해제 실패")) { try ClaudeIntegration.uninstallMCP() }
    guard r == 0 else { return r }
    oprint(String(localized: "retouch MCP 서버 등록을 지웠습니다."))
    return 0
}

func runUninstall(_ args: [String]) -> Int32 {
    let support = AgentPaths.support
    guard args.contains("--yes") else {
        eprint(String(localized: "다음을 지웁니다:"))
        eprint(String(localized: "  - ~/.claude/settings.json의 Retouch 훅"))
        eprint(String(localized: "  - ~/.claude.json의 retouch MCP 서버"))
        eprint(String(localized: "  - Codex CLI, Grok Build, Antigravity CLI 설정에 넣은 Retouch 훅과 MCP 서버"))
        eprint("  - \(support.path)")
        eprint(String(localized: "정말 지우려면 retouch uninstall --yes"))
        return 64
    }
    if refuseWhileFrozen(String(localized: "멈춤 중에는 제거할 수 없습니다. 트랙패드 ✓나 Touch ID로 재개한 뒤 다시 시도하세요.")) { return 1 }
    var status: Int32 = 0
    if attempt(String(localized: "훅 제거 실패"), { try ClaudeIntegration.uninstallHook() }) == 0 {
        oprint(String(localized: "훅을 뺐습니다."))
    } else { status = 1 }
    if attempt(String(localized: "MCP 서버 등록 해제 실패"), { try ClaudeIntegration.uninstallMCP() }) == 0 {
        oprint(String(localized: "MCP 서버 등록을 지웠습니다."))
    } else { status = 1 }
    for agent in OtherAgents.supported where OtherAgents.status(agent).kind != .notConnected {
        if attempt(String(localized: "\(agent.displayName) 연결 해제 실패"), { try OtherAgents.disconnect(agent) }) == 0 {
            oprint(String(localized: "\(agent.displayName) 연결을 지웠습니다."))
        } else { status = 1 }
    }
    if FileManager.default.fileExists(atPath: support.path) {
        if attempt(String(localized: "설정 폴더 삭제 실패"), { try FileManager.default.removeItem(at: support) }) == 0 {
            oprint(String(localized: "지웠습니다: \(support.path)"))
        } else { status = 1 }
    }
    if case .managed = ClaudeIntegration.hookState() {
        oprint(String(localized: "관리형 설정의 훅은 관리자가 /Library/Application Support/ClaudeCode/managed-settings.json에서 직접 지워야 합니다."))
    }
    oprint("")
    oprint(String(localized: "손쉬운 사용 권한을 지우려면: tccutil reset Accessibility local.retouch.Retouch"))
    oprint(String(localized: "로그인 항목과 백그라운드 코어는 Retouch 앱의 설정에서 제거됩니다. 감사 기록은 \(AgentPaths.logs.path)에 남습니다."))
    return status
}

// MARK: - 진입점

var args = Array(CommandLine.arguments.dropFirst())
let command = args.isEmpty ? "help" : args.removeFirst()

switch command {
case "hook":
    runHook(args)
case "mcp":
    MCPServer().run()
    exit(0)
case "status":
    exit(runStatus(args))
case "freeze":
    exit(runFreeze(args))
case "install-hook":
    exit(runInstallHook())
case "uninstall-hook":
    exit(runUninstallHook())
case "print-managed-hook":
    exit(runPrintManagedHook())
case "install-mcp":
    exit(runInstallMCP())
case "uninstall-mcp":
    exit(runUninstallMCP())
case "uninstall":
    exit(runUninstall(args))
case "version", "--version", "-v":
    oprint(RetouchVersion.current)
    exit(0)
case "help", "--help", "-h":
    oprint(helpText)
    exit(0)
default:
    eprint(String(localized: "알 수 없는 명령: \(command)") + "\n")
    eprint(helpText)
    exit(64)
}
