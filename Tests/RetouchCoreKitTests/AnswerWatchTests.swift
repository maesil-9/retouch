import Foundation
@testable import RetouchCoreKit
import RetouchIPC
import Testing

/// 사람이 에이전트 창의 확인에 답했으면 패널을 내린다
@MainActor
struct AnsweredElsewhereTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("retouch-answer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func transcript() throws -> URL {
        let f = dir.appendingPathComponent("session.jsonl")
        try Data(#"{"type":"user","message":{"content":"hi"}}"#.utf8 + [0x0A]).write(to: f)
        return f
    }

    func append(_ f: URL, _ line: String) throws {
        let h = try FileHandle(forWritingTo: f)
        try h.seekToEnd()
        try h.write(contentsOf: Data((line + "\n").utf8))
        try h.close()
    }

    func pre(_ id: String, _ input: String) -> HookRequest {
        HookRequest(toolName: "Bash", toolInputJSON: input, cwd: "/tmp/p", sessionID: "s", parentPID: 1, parentPath: nil, toolUseID: id)
    }

    func permission(_ input: String, transcript: URL?) -> HookRequest {
        HookRequest(toolName: "Bash", toolInputJSON: input, cwd: "/tmp/p", sessionID: "s", parentPID: 1, parentPath: nil,
                    stage: .permissionRequest, transcriptPath: transcript?.path)
    }

    @Test func resultInTranscriptWithdrawsThePanel() throws {
        let f = try transcript()
        let q = ApprovalQueue()
        var how: ApprovalQueue.How?
        var reply: HookReply?
        q.onDecided = { _, r, h in how = h; reply = r }
        let input = #"{"command":"touch x","description":"d"}"#
        q.toolCallStarted(pre("toolu_AAA1", input))
        // 권한 확인 훅에는 tool_use_id가 없다. 키 순서가 달라도 같은 호출로 본다
        _ = q.submit(permission(#"{"description":"d","command":"touch x"}"#, transcript: f), agent: "a", agentPID: 0, matched: "") { _ in }
        #expect(q.visible)
        // 호출 자체가 적힌 줄이나 다른 호출의 결과로는 내리지 않는다
        try append(f, #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_AAA1","name":"Bash"}]}}"#)
        try append(f, #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_OTHER","content":"ok"}]}}"#)
        q.tick(now: Date())
        #expect(q.visible)
        // 사람이 거부하면 곧바로 결과가 적힌다
        try append(f, #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_AAA1","is_error":true,"content":"The user doesn't want to proceed"}]}}"#)
        q.tick(now: Date())
        #expect(!q.visible)
        #expect(how == .answeredElsewhere && reply?.decision == .passthrough)
    }

    @Test func subagentResultsAreInTheirOwnFile() throws {
        let f = try transcript()
        let sub = dir.appendingPathComponent("session/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let q = ApprovalQueue()
        let input = #"{"command":"touch y"}"#
        var p = pre("toolu_BBB2", input); p.threadID = "a1b2"
        q.toolCallStarted(p)
        var req = permission(input, transcript: f); req.threadID = "a1b2"
        _ = q.submit(req, agent: "a", agentPID: 0, matched: "") { _ in }
        let subFile = sub.appendingPathComponent("agent-a1b2.jsonl")
        try append(f, "")
        FileManager.default.createFile(atPath: subFile.path, contents: nil)
        try append(subFile, #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_BBB2"}]}}"#)
        q.tick(now: Date())
        #expect(!q.visible)
    }

    @Test func badTranscriptPathsAreIgnored() throws {
        #expect(AnswerWatch.usableTranscript("relative.jsonl") == nil)
        #expect(AnswerWatch.usableTranscript("/etc/passwd") == nil)
        #expect(AnswerWatch.usableTranscript(dir.path + "/../x.jsonl") == nil)
        #expect(AnswerWatch.usableTranscript(dir.appendingPathComponent("missing.jsonl").path) == nil)
        #expect(AnswerWatch.usableTranscript(try transcript().path) != nil)
        #expect(!AnswerWatch.plausibleID("../x") && AnswerWatch.plausibleID("toolu_01Ab-c"))
    }

    @Test func startedCommandWithdrawsBeforeItFinishes() throws {
        let marker = "retouch-answer-\(UInt32.random(in: 0...UInt32.max))"
        let command = "sleep 3; echo '\(marker) done'"
        let input = String(data: try JSONSerialization.data(withJSONObject: ["command": command]), encoding: .utf8)!
        var watch = try #require(AnswerWatch(request: permission(input, transcript: nil), toolUseID: nil, agentPID: getpid()))
        var answered = watch.answered()
        #expect(!answered)
        // 다른 명령이 떠도 아니다
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sh")
        other.arguments = ["-c", "sleep 2; echo \(marker)-other"]
        try other.run()
        defer { other.terminate() }
        usleep(100_000)
        answered = watch.answered()
        #expect(!answered)
        // 에이전트가 하듯 셸에 따옴표를 바꿔 넘겨도 알아본다
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", "eval '" + command.replacingOccurrences(of: "'", with: "'\\''") + "' < /dev/null"]
        try p.run()
        defer { p.terminate() }
        usleep(100_000)
        answered = watch.answered()
        #expect(answered)
    }
}
