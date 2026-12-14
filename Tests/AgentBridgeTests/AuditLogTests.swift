import Foundation
import Testing
@testable import AgentBridge

@Suite struct AuditLogTests {
    func lines(_ url: URL) -> [String] {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    func rewrite(_ url: URL, _ lines: [String]) throws {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    @Test func appendBuildsVerifiableChain() throws {
        let tmp = try TempDir()
        let url = tmp.file("logs/audit.jsonl")
        let log = AuditLog(url: url)
        #expect(log.append(event: "freeze", fields: ["reason": "손바닥"]))
        #expect(log.append(event: "approve", fields: ["tool": "Bash", "input": #"{"command":"npm test"}"#]))
        #expect(log.append(event: "deny"))

        let ls = lines(url)
        #expect(ls.count == 3)
        let first = try #require(jsonObject(ls[0]))
        #expect(first["prev"] as? String == AuditLog.genesis)
        #expect(first["event"] as? String == "freeze")
        #expect((first["fields"] as? [String: String])?["reason"] == "손바닥")
        let second = try #require(jsonObject(ls[1]))
        #expect(second["prev"] as? String == first["hash"] as? String)
        #expect((first["hash"] as? String)?.count == 64)
        #expect(first["ts"] is String)

        let v = AuditLog.verify(url: url)
        #expect(v.ok)
        #expect(v.badLine == nil)

        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(perms?.intValue == 0o600)
    }

    @Test func fieldValuesAreRedacted() throws {
        let tmp = try TempDir()
        let url = tmp.file("audit.jsonl")
        let log = AuditLog(url: url)
        log.append(event: "approve", fields: ["input": "curl -H 'Authorization: Bearer sk-ant-abcdefghijklmnopqrstuvwxyz'"])
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("abcdefghijklmnopqrstuvwxyz"))
        #expect(text.contains("…[가림]"))
        #expect(AuditLog.verify(url: url).ok)
    }

    @Test func longFieldsAreTruncated() throws {
        let tmp = try TempDir()
        let url = tmp.file("audit.jsonl")
        AuditLog(url: url).append(event: "approve", fields: ["content": String(repeating: "가나다 ", count: 2000)])
        let rec = try #require(jsonObject(lines(url)[0]))
        let content = try #require((rec["fields"] as? [String: String])?["content"])
        #expect(content.count <= AuditLog.maxFieldLength + 10)
        #expect(content.hasSuffix("…(잘림)"))
    }

    @Test func missingOrEmptyFileVerifies() throws {
        let tmp = try TempDir()
        #expect(AuditLog.verify(url: tmp.file("none.jsonl")).ok)
        try write("", to: tmp.file("empty.jsonl"))
        #expect(AuditLog.verify(url: tmp.file("empty.jsonl")).ok)
    }

    @Test func detectsEditedField() throws {
        let tmp = try TempDir()
        let url = tmp.file("audit.jsonl")
        let log = AuditLog(url: url)
        for i in 0..<4 { log.append(event: "deny", fields: ["n": String(i)]) }
        var ls = lines(url)
        ls[1] = ls[1].replacingOccurrences(of: #""deny""#, with: #""allow""#)
        try rewrite(url, ls)
        let v = AuditLog.verify(url: url)
        #expect(!v.ok)
        #expect(v.badLine == 2)
    }

    @Test func detectsDeletedLine() throws {
        let tmp = try TempDir()
        let url = tmp.file("audit.jsonl")
        let log = AuditLog(url: url)
        for i in 0..<4 { log.append(event: "deny", fields: ["n": String(i)]) }
        var ls = lines(url)
        ls.remove(at: 2)
        try rewrite(url, ls)
        #expect(AuditLog.verify(url: url).badLine == 3)
    }

    @Test func detectsDeletedHeadAndInjectedKeysAndGarbage() throws {
        let tmp = try TempDir()
        let url = tmp.file("audit.jsonl")
        let log = AuditLog(url: url)
        for i in 0..<3 { log.append(event: "deny", fields: ["n": String(i)]) }
        let original = lines(url)

        try rewrite(url, Array(original.dropFirst()))
        #expect(AuditLog.verify(url: url).badLine == 1)

        var injected = original
        injected[1] = injected[1].replacingOccurrences(of: #"{"event""#, with: #"{"note":"x","event""#)
        try rewrite(url, injected)
        #expect(AuditLog.verify(url: url).badLine == 2)

        try rewrite(url, original + ["not json"])
        #expect(AuditLog.verify(url: url).badLine == 4)

        // 사슬 중간에 정리 표지를 끼워 넣을 수 없다
        var forged = original
        forged[2] = forged[2].replacingOccurrences(of: #""event":"deny""#, with: #""event":"pruned""#)
        try rewrite(url, forged)
        #expect(!AuditLog.verify(url: url).ok)
    }

    @Test func appendContinuesAfterCorruptTail() throws {
        let tmp = try TempDir()
        let url = tmp.file("audit.jsonl")
        let log = AuditLog(url: url)
        log.append(event: "a")
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data("garbage\n".utf8))
        try h.close()
        #expect(log.append(event: "b"))
        // 깨진 줄은 검사에서 드러나지만 기록은 계속된다
        #expect(AuditLog.verify(url: url).badLine == 2)
        #expect(lines(url).count == 3)
    }

    @Test func pruneKeepsChainVerifiable() throws {
        let tmp = try TempDir()
        let url = tmp.file("audit.jsonl")
        let log = AuditLog(url: url)
        let now = Date()
        let day = 86400.0
        log.append(event: "old1", now: now.addingTimeInterval(-40 * day))
        log.append(event: "old2", now: now.addingTimeInterval(-35 * day))
        log.append(event: "mid", now: now.addingTimeInterval(-10 * day))
        log.append(event: "new", now: now)
        let before = lines(url)
        let old2Hash = try #require(jsonObject(before[1])?["hash"] as? String)

        #expect(try log.prune(olderThanDays: 30, now: now) == 2)
        var ls = lines(url)
        #expect(ls.count == 3)
        let marker = try #require(jsonObject(ls[0]))
        #expect(marker["event"] as? String == AuditLog.prunedEvent)
        #expect(marker["prev"] as? String == old2Hash)
        #expect((marker["fields"] as? [String: String])?["removed"] == "2")
        #expect(ls[1] == before[2])
        #expect(AuditLog.verify(url: url).ok)

        // 정리 뒤에 덧붙여도 사슬이 이어진다
        log.append(event: "after", now: now)
        #expect(AuditLog.verify(url: url).ok)

        // 지울 것이 없으면 그대로
        #expect(try log.prune(olderThanDays: 30, now: now) == 0)
        #expect(lines(url).count == 4)

        // 두 번째 정리는 앞선 표지를 바꾼다
        #expect(try log.prune(olderThanDays: 30, now: now.addingTimeInterval(25 * day)) == 1)
        ls = lines(url)
        #expect(ls.count == 3)
        #expect(ls.filter { $0.contains(#""event":"pruned""#) }.count == 1)
        #expect(AuditLog.verify(url: url).ok)

        // 모두 지워도 표지 하나가 남고, 그 뒤에 이어 쓸 수 있다
        #expect(try log.prune(olderThanDays: 1, now: now.addingTimeInterval(400 * day)) == 2)
        #expect(lines(url).count == 1)
        #expect(AuditLog.verify(url: url).ok)
        log.append(event: "fresh", now: now.addingTimeInterval(400 * day))
        #expect(AuditLog.verify(url: url).ok)
        #expect(lines(url).count == 2)
    }

    @Test func prunedFileStillDetectsTampering() throws {
        let tmp = try TempDir()
        let url = tmp.file("audit.jsonl")
        let log = AuditLog(url: url)
        let now = Date()
        log.append(event: "old", now: now.addingTimeInterval(-100 * 86400))
        log.append(event: "keep1", fields: ["k": "v"], now: now)
        log.append(event: "keep2", now: now)
        try log.prune(olderThanDays: 30, now: now)
        var ls = lines(url)
        ls[1] = ls[1].replacingOccurrences(of: #""k":"v""#, with: #""k":"w""#)
        try rewrite(url, ls)
        #expect(AuditLog.verify(url: url).badLine == 2)
    }

    @Test func concurrentAppendsStayChained() throws {
        let tmp = try TempDir()
        let url = tmp.file("audit.jsonl")
        let a = AuditLog(url: url)
        let b = AuditLog(url: url)
        DispatchQueue.concurrentPerform(iterations: 40) { i in
            (i % 2 == 0 ? a : b).append(event: "e", fields: ["i": String(i)])
        }
        #expect(lines(url).count == 40)
        #expect(AuditLog.verify(url: url).ok)
    }
}
