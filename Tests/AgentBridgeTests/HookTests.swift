import Foundation
import RetouchIPC
import Testing
@testable import AgentBridge

@Suite struct HookFallbackTests {
    @Test func missingFilePassesThrough() throws {
        let tmp = try TempDir()
        #expect(HookFallback.decide(freezeFileURL: tmp.file("state/freeze.json")).decision == .passthrough)
        // 상위 경로가 파일인 경우도 '없음'
        try write("x", to: tmp.file("plain"))
        #expect(HookFallback.decide(freezeFileURL: tmp.file("plain/freeze.json")).decision == .passthrough)
    }

    @Test func frozenDenies() throws {
        let tmp = try TempDir()
        let url = tmp.file("freeze.json")
        try write(#"{"frozen":true,"since":787000000.5,"reason":"손바닥","stoppedPIDs":[123]}"#, to: url)
        let r = HookFallback.decide(freezeFileURL: url)
        #expect(r.decision == .deny)
        #expect(r.reason == "Retouch: 사람이 멈춤 (코어 응답 없음)")
    }

    @Test func notFrozenPassesThrough() throws {
        let tmp = try TempDir()
        let url = tmp.file("freeze.json")
        try write(#"{"frozen":false,"stoppedPIDs":[]}"#, to: url)
        #expect(HookFallback.decide(freezeFileURL: url).decision == .passthrough)
    }

    @Test(arguments: ["", "not json", "[]", #"{"frozen":"yes"}"#, #"{"frozen":1}"#, #"{"other":true}"#, #"{"frozen":tru"#])
    func corruptDenies(_ content: String) throws {
        let tmp = try TempDir()
        let url = tmp.file("freeze.json")
        try write(content, to: url)
        let r = HookFallback.decide(freezeFileURL: url)
        #expect(r.decision == .deny)
        #expect(r.reason == HookFallback.unreadableReason)
    }

    @Test func unreadableDenies() throws {
        let tmp = try TempDir()
        let url = tmp.file("freeze.json")
        try write(#"{"frozen":false}"#, to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        #expect(HookFallback.decide(freezeFileURL: url).decision == .deny)

        // 파일 자리에 폴더가 있어도 거부
        let dir = tmp.file("dir.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(HookFallback.decide(freezeFileURL: dir).decision == .deny)
    }

    @Test func markFrozenWritesStateTheFallbackReads() throws {
        let tmp = try TempDir()
        let url = tmp.file("state/freeze.json")
        try FreezeFile.markFrozen(reason: "명령줄", at: url)
        #expect(HookFallback.decide(freezeFileURL: url).decision == .deny)
        let s = try #require(FreezeFile.read(at: url))
        #expect(s.frozen)
        #expect(s.reason == "명령줄")
        #expect(s.since != nil)

        // 이미 멈춘 상태는 바꾸지 않는다 (세운 프로세스 목록을 지킨다)
        try write(#"{"frozen":true,"reason":"손바닥","stoppedPIDs":[42]}"#, to: url)
        try FreezeFile.markFrozen(reason: "다시", at: url)
        #expect(FreezeFile.read(at: url)?.stoppedPIDs == [42])
        #expect(FreezeFile.read(at: url)?.reason == "손바닥")
    }
}

@Suite struct HookOutputTests {
    func output(_ s: String) -> [String: String]? {
        jsonObject(s)?["hookSpecificOutput"] as? [String: String]
    }

    @Test func denyShape() throws {
        let s = HookOutput.render(HookReply(decision: .deny, reason: "Retouch: 사람이 멈춤"))
        #expect(!s.contains("\n"))
        let obj = try #require(jsonObject(s))
        #expect(obj.keys.sorted() == ["hookSpecificOutput"])
        #expect(output(s) == [
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": "Retouch: 사람이 멈춤",
        ])
    }

    @Test func allowShapeWithDefaultReason() {
        let o = output(HookOutput.render(HookReply(decision: .allow)))
        #expect(o?["permissionDecision"] == "allow")
        #expect(o?["hookEventName"] == "PreToolUse")
        #expect(o?["permissionDecisionReason"]?.isEmpty == false)
        #expect(output(HookOutput.render(HookReply(decision: .deny, reason: "")))?["permissionDecisionReason"]?.isEmpty == false)
    }

    @Test func reasonIsEscaped() {
        let o = output(HookOutput.render(HookReply(decision: .deny, reason: "a \"b\"\n\\c")))
        #expect(o?["permissionDecisionReason"] == "a \"b\"\n\\c")
    }

    @Test func passthroughIsEmpty() {
        #expect(HookOutput.render(HookReply(decision: .passthrough)) == "")
        #expect(HookOutput.render(HookReply(decision: .passthrough, reason: "x")) == "")
    }

    /// Claude Code PermissionRequest: {"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":…}}}
    @Test func permissionRequestShapes() throws {
        func parts(_ s: String) -> (event: String?, decision: [String: Any]?) {
            let o = jsonObject(s)?["hookSpecificOutput"] as? [String: Any]
            return (o?["hookEventName"] as? String, o?["decision"] as? [String: Any])
        }
        let allow = parts(HookOutput.render(HookReply(decision: .allow, reason: "✓"), stage: .permissionRequest))
        #expect(allow.event == "PermissionRequest")
        #expect(allow.decision?.keys.sorted() == ["behavior"])
        #expect(allow.decision?["behavior"] as? String == "allow")

        let deny = parts(HookOutput.render(HookReply(decision: .deny, reason: "Retouch: 사람이 거부"), stage: .permissionRequest))
        #expect(deny.event == "PermissionRequest")
        #expect(deny.decision?["behavior"] as? String == "deny")
        #expect(deny.decision?["message"] as? String == "Retouch: 사람이 거부")
        #expect(deny.decision?["interrupt"] == nil)
        let s = HookOutput.render(HookReply(decision: .deny), stage: .permissionRequest)
        #expect(!s.contains("permissionDecision") && !s.contains("\n"))

        // 원래 확인 창으로 넘길 때는 아무것도 내지 않는다. 다른 에이전트에는 이 훅을 넣지 않는다
        #expect(HookOutput.render(HookReply(decision: .passthrough), stage: .permissionRequest) == "")
        for agent in [AgentKind.codex, .cursor, .antigravity] {
            #expect(HookOutput.render(HookReply(decision: .allow), agent: agent, stage: .permissionRequest) == "")
        }
    }
}

@Suite struct HookInputTests {
    static let sample = """
    {"session_id":"abc-123","transcript_path":"/t.jsonl","cwd":"/work/p","hook_event_name":"PreToolUse",
     "tool_name":"Bash","tool_input":{"command":"npm test","description":"테스트","timeout":120000}}
    """

    @Test func parsesFields() throws {
        let r = try HookInput.parse(Data(Self.sample.utf8), parentPID: 77, parentPath: "/usr/local/bin/claude")
        #expect(r.toolName == "Bash")
        #expect(r.cwd == "/work/p")
        #expect(r.sessionID == "abc-123")
        #expect(r.parentPID == 77)
        #expect(r.parentPath == "/usr/local/bin/claude")
        #expect(r.toolInputJSON == #"{"command":"npm test","description":"테스트","timeout":120000}"#)
    }

    @Test func keepsToolUseIDAndTranscriptForAnsweredElsewhere() throws {
        let json = #"{"session_id":"s","transcript_path":"/Users/x/.claude/projects/p/s.jsonl","tool_name":"Bash","tool_input":{"command":"ls"},"tool_use_id":"toolu_01X"}"#
        let r = try HookInput.parse(Data(json.utf8), parentPID: 1, parentPath: nil)
        #expect(r.toolUseID == "toolu_01X" && r.transcriptPath == "/Users/x/.claude/projects/p/s.jsonl")
        // 다른 에이전트에서는 읽지 않는다
        let c = try HookInput.parse(Data(json.utf8), agent: .codex, parentPID: 1, parentPath: nil)
        #expect(c.toolUseID == nil && c.transcriptPath == nil)
    }

    @Test func missingToolInputBecomesEmptyObject() throws {
        let r = try HookInput.parse(Data(#"{"tool_name":"mcp__x__y"}"#.utf8), parentPID: 1, parentPath: nil)
        #expect(r.toolInputJSON == "{}")
        #expect(r.cwd == nil)
    }

    static let permissionSample = """
    {"session_id":"abc-123","transcript_path":"/t.jsonl","cwd":"/work/p","permission_mode":"default",
     "hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf node_modules"},
     "permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"rm -rf node_modules"}],
                                "behavior":"allow","destination":"localSettings"}]}
    """

    @Test func parsesPermissionRequest() throws {
        let r = try HookInput.parse(Data(Self.permissionSample.utf8), stage: .permissionRequest, parentPID: 77, parentPath: nil)
        #expect(r.isPermissionRequest)
        #expect(r.toolName == "Bash")
        #expect(r.sessionID == "abc-123")
        #expect(r.cwd == "/work/p")
        #expect(r.toolInputJSON == #"{"command":"rm -rf node_modules"}"#)
        // 도구 실행 전 훅은 stage를 비워 둔다 (예전 코어와 주고받는 꼴 그대로)
        let pre = try HookInput.parse(Data(Self.sample.utf8), parentPID: 77, parentPath: nil)
        #expect(pre.stage == nil && !pre.isPermissionRequest)
        let old = try JSONDecoder().decode(HookRequest.self, from: Data(#"{"toolName":"Bash","toolInputJSON":"{}","parentPID":1}"#.utf8))
        #expect(!old.isPermissionRequest)
        let round = try JSONDecoder().decode(HookRequest.self, from: JSONEncoder().encode(r))
        #expect(round.isPermissionRequest)
        // 하위 에이전트는 같은 대화에서 agent_id로 갈린다
        #expect(r.threadID == nil)
        let sub = try HookInput.parse(Data(#"{"session_id":"abc-123","agent_id":"a1","tool_name":"Bash","tool_input":{}}"#.utf8),
                                      parentPID: 77, parentPath: nil)
        #expect(sub.threadID == "a1")
        #expect(!sub.sameThread(as: r) && sub.sameThread(as: sub) && r.sameThread(as: pre))
        var noSession = r
        noSession.sessionID = nil
        #expect(!noSession.sameThread(as: noSession))
    }

    @Test(arguments: ["", "nope", "[]", #"{"tool_input":{}}"#, #"{"tool_name":""}"#, #"{"tool_name":5}"#])
    func rejectsBadInput(_ s: String) {
        #expect(throws: (any Error).self) { try HookInput.parse(Data(s.utf8), parentPID: 1, parentPath: nil) }
    }
}

@Suite struct HookRunnerTests {
    let input = Data(HookInputTests.sample.utf8)

    @Test func usesCoreReply() throws {
        let tmp = try TempDir()
        let seen = Box<HookRequest?>(nil)
        let r = HookRunner.decide(input: input, parentPID: 9, parentPath: "/p", core: { req in
            if case .hook(let h) = req { seen.value = h }
            return .hook(HookReply(decision: .allow, reason: "✓"))
        }, freezeFileURL: tmp.file("freeze.json"), audit: AuditLog(url: tmp.file("audit.jsonl")))
        #expect(r.decision == .allow)
        #expect(seen.value?.toolName == "Bash")
        #expect(seen.value?.parentPID == 9)
        #expect(!FileManager.default.fileExists(atPath: tmp.file("audit.jsonl").path))
    }

    @Test func coreErrorFallsBackToFreezeFile() throws {
        let tmp = try TempDir()
        let freeze = tmp.file("freeze.json")
        let auditURL = tmp.file("audit.jsonl")
        let unreachable: (IPCRequest) throws -> IPCResponse = { _ in throw CoreClientError.unreachable("없음") }

        #expect(HookRunner.decide(input: input, parentPID: 1, parentPath: nil, core: unreachable,
                                  freezeFileURL: freeze, audit: AuditLog(url: auditURL)).decision == .passthrough)

        try write(#"{"frozen":true}"#, to: freeze)
        let r = HookRunner.decide(input: input, parentPID: 1, parentPath: nil, core: unreachable,
                                  freezeFileURL: freeze, audit: AuditLog(url: auditURL))
        #expect(r.decision == .deny)
        #expect(r.reason == HookFallback.frozenReason)

        let text = try String(contentsOf: auditURL, encoding: .utf8)
        #expect(text.split(separator: "\n").count == 2)
        #expect(text.contains(#""event":"hook.fallback""#))
        #expect(text.contains(#""decision":"deny""#))
        #expect(AuditLog.verify(url: auditURL).ok)
    }

    @Test func permissionRequestReachesCoreAndFallsBackToAgent() throws {
        let tmp = try TempDir()
        let seen = Box<HookRequest?>(nil)
        let input = Data(HookInputTests.permissionSample.utf8)
        let r = HookRunner.decide(input: input, stage: .permissionRequest, parentPID: 9, parentPath: nil, core: { req in
            if case .hook(let h) = req { seen.value = h }
            return .hook(HookReply(decision: .allow))
        }, freezeFileURL: tmp.file("freeze.json"), audit: nil)
        #expect(r.decision == .allow)
        #expect(seen.value?.isPermissionRequest == true)
        // 코어가 없으면 멈춤 상태만 본다: 멈추지 않았으면 원래 확인 창
        let unreachable: (IPCRequest) throws -> IPCResponse = { _ in throw CoreClientError.unreachable("없음") }
        #expect(HookRunner.decide(input: input, stage: .permissionRequest, parentPID: 1, parentPath: nil, core: unreachable,
                                  freezeFileURL: tmp.file("freeze.json"), audit: nil).decision == .passthrough)
    }

    @Test func unexpectedReplyOrBadInputFallsBack() throws {
        let tmp = try TempDir()
        let freeze = tmp.file("freeze.json")
        try write(#"{"frozen":true}"#, to: freeze)
        let ok: (IPCRequest) throws -> IPCResponse = { _ in .ok }
        #expect(HookRunner.decide(input: input, parentPID: 1, parentPath: nil, core: ok,
                                  freezeFileURL: freeze, audit: nil).decision == .deny)
        #expect(HookRunner.decide(input: Data("garbage".utf8), parentPID: 1, parentPath: nil,
                                  core: { _ in .hook(HookReply(decision: .allow)) },
                                  freezeFileURL: freeze, audit: nil).decision == .deny)
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
