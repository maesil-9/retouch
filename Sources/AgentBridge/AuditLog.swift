import CryptoKit
import Foundation
import os
import RetouchConfig

/// 승인, 거부, 멈춤 기록. 한 줄에 하나씩 JSON(JSONL)으로 덧붙이고, 줄마다 앞 줄의 해시를 담아 변조를 드러낸다.
///
/// 한 줄: `{"event":…,"fields":{…},"hash":…,"prev":…,"ts":…}`
/// hash = SHA256(prev + 정규 JSON(hash를 뺀 기록)). 정규 JSON은 열쇠를 정렬한 공백 없는 JSON이다.
/// 첫 줄의 prev는 0 예순넷 개, 또는 정리(prune) 뒤라면 첫 줄이 `pruned` 기록이고 그 prev는 지운 마지막 줄의 해시다.
/// `pruned` 기록은 사슬 밖의 표지라서 다음 줄의 prev는 pruned의 prev와 같다.
///
/// 같은 계정의 프로그램이 사슬 전체를 다시 계산하는 것까지 막지는 못한다. 시스템 로그(os_log)에도 함께 남긴다.
public final class AuditLog: @unchecked Sendable {
    public static let shared = AuditLog()
    public static let genesis = String(repeating: "0", count: 64)
    public static let prunedEvent = "pruned"
    /// 필드 값 하나의 최대 길이 (도구 입력 전체가 몇 MB일 수 있다)
    public static let maxFieldLength = 2000

    public let url: URL
    private let lock = NSLock()
    private let logger = Logger(subsystem: "local.retouch", category: "audit")

    public init(url: URL = RetouchPaths.audit) {
        self.url = url
    }

    /// 기록을 덧붙인다. 필드 값은 가린 뒤 남긴다. 파일에 쓰지 못하면 false (시스템 로그에는 남는다)
    @discardableResult
    public func append(event: String, fields: [String: String] = [:], now: Date = Date()) -> Bool {
        var clean: [String: String] = [:]
        for (k, v) in fields {
            var r = Redactor.redact(v)
            if r.count > AuditLog.maxFieldLength { r = String(r.prefix(AuditLog.maxFieldLength)) + "…(잘림)" }
            clean[k] = r
        }
        let summary = clean.keys.sorted().map { "\($0)=\(clean[$0] ?? "")" }.joined(separator: " ")
        logger.log("\(event, privacy: .public) \(summary, privacy: .public)")

        lock.lock(); defer { lock.unlock() }
        do {
            return try withFileLock {
                let fd = open(url.path, O_RDWR | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw AuditError.io("열 수 없음 (errno \(errno))") }
                defer { close(fd) }
                let prev = AuditLog.chainHead(ofLastLineIn: fd) ?? AuditLog.genesis
                let record = AuditRecord.make(ts: AuditLog.timestamp(now), event: event, fields: clean, prev: prev)
                try AuditLog.writeAll(fd, Data((record.line + "\n").utf8))
                return true
            }
        } catch {
            logger.error("감사 기록 파일에 쓰지 못함: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// 사슬 검사. 파일이 없거나 비었으면 정상. 처음 어긋난 줄 번호(1부터)를 돌려준다
    public static func verify(url: URL) -> (ok: Bool, badLine: Int?) {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            if !FileManager.default.fileExists(atPath: url.path) { return (true, nil) }
            return (false, nil)
        }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        var expected = genesis
        for (i, raw) in lines.enumerated() {
            guard let r = AuditRecord.parse(Data(raw)), r.hash == r.computedHash else { return (false, i + 1) }
            if i == 0 {
                if r.event != prunedEvent && r.prev != genesis { return (false, 1) }
            } else {
                if r.event == prunedEvent || r.prev != expected { return (false, i + 1) }
            }
            expected = r.chainHead
        }
        return (true, nil)
    }

    /// days일보다 오래된 줄을 지운다. 남은 줄 앞에 `pruned` 기록을 둬 사슬을 거기서부터 검사할 수 있게 한다.
    /// 지운 줄 수를 돌려준다
    @discardableResult
    public func prune(olderThanDays days: Int, now: Date = Date()) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        return try withFileLock {
            guard let data = try? Data(contentsOf: url) else { return 0 }
            var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
            if lines.last?.isEmpty == true { lines.removeLast() }
            let cutoff = now.addingTimeInterval(-Double(max(0, days)) * 86400)

            var idx = 0
            var removedOld = 0
            var lastRemoved: AuditRecord?
            while idx < lines.count {
                guard let r = AuditRecord.parse(lines[idx]) else { break }
                if idx == 0 && r.event == AuditLog.prunedEvent {
                    // 앞선 정리 표지는 새 표지로 바꾼다 (그 시각은 정리한 때라 오래된 줄보다 새롭다)
                    idx += 1
                    continue
                }
                guard let t = AuditLog.parseTimestamp(r.ts), t < cutoff else { break }
                lastRemoved = r
                removedOld += 1
                idx += 1
            }
            guard removedOld > 0, let lastRemoved else { return 0 }

            let marker = AuditRecord.make(ts: AuditLog.timestamp(now), event: AuditLog.prunedEvent,
                                          fields: ["removed": String(removedOld), "before": AuditLog.timestamp(cutoff)],
                                          prev: lastRemoved.chainHead)
            var out = Data((marker.line + "\n").utf8)
            for l in lines[idx...] { out.append(l); out.append(0x0A) }
            try out.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            logger.log("감사 기록 정리: \(removedOld, privacy: .public)줄")
            return removedOld
        }
    }

    // MARK: - 내부

    enum AuditError: Error { case io(String) }

    /// 다른 프로세스(명령줄 도구)와 함께 쓰므로 옆의 잠금 파일로 flock 한다
    private func withFileLock<T>(_ body: () throws -> T) throws -> T {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lockPath = dir.appendingPathComponent("." + url.lastPathComponent + ".lock").path
        let lfd = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lfd >= 0 else { throw AuditError.io("잠금 파일을 열 수 없음 (errno \(errno))") }
        defer { close(lfd) }
        while flock(lfd, LOCK_EX) != 0 {
            if errno != EINTR { throw AuditError.io("잠글 수 없음 (errno \(errno))") }
        }
        defer { flock(lfd, LOCK_UN) }
        return try body()
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            guard let base = buf.baseAddress else { return }
            var off = 0
            while off < buf.count {
                let n = write(fd, base + off, buf.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw AuditError.io("쓰기 실패 (errno \(errno))")
                }
                off += n
            }
        }
    }

    /// 마지막 줄만 뒤에서부터 읽어 사슬 머리를 얻는다. 마지막 줄이 깨졌으면 그 바이트의 해시를 쓴다
    static func chainHead(ofLastLineIn fd: Int32) -> String? {
        let size = lseek(fd, 0, SEEK_END)
        guard size > 0 else { return nil }
        var end = Int(size)
        var buf: [UInt8] = []
        var trimmed = false
        let chunk = 16 * 1024
        let limit = 64 * 1024 * 1024
        while true {
            let start = max(0, end - chunk)
            var piece = [UInt8](repeating: 0, count: end - start)
            let n = piece.withUnsafeMutableBytes { pread(fd, $0.baseAddress, end - start, off_t(start)) }
            guard n == end - start else { return nil }
            buf = piece + buf
            if !trimmed {
                while let l = buf.last, l == 0x0A || l == 0x0D { buf.removeLast() }
                if !buf.isEmpty { trimmed = true }
            }
            if trimmed, let nl = buf.lastIndex(of: 0x0A) {
                buf = Array(buf[(nl + 1)...])
                break
            }
            if start == 0 || buf.count > limit { break }
            end = start
        }
        guard !buf.isEmpty else { return nil }
        if let r = AuditRecord.parse(Data(buf)) { return r.chainHead }
        return sha256Hex(Data(buf))
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func timestamp(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }

    static func parseTimestamp(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

/// 감사 기록 한 줄
struct AuditRecord: Equatable {
    var ts: String
    var event: String
    var fields: [String: String]
    var prev: String
    var hash: String

    static func make(ts: String, event: String, fields: [String: String], prev: String) -> AuditRecord {
        var r = AuditRecord(ts: ts, event: event, fields: fields, prev: prev, hash: "")
        r.hash = r.computedHash
        return r
    }

    private var fieldsValue: JSONValue {
        .object(fields.keys.sorted().map { JSONMember($0, .string(fields[$0] ?? "")) })
    }

    /// hash를 뺀 정규 JSON (열쇠 정렬, 공백 없음)
    var canonicalBody: String {
        JSONValue.object([
            JSONMember("event", .string(event)),
            JSONMember("fields", fieldsValue),
            JSONMember("prev", .string(prev)),
            JSONMember("ts", .string(ts)),
        ]).serialized()
    }

    var computedHash: String { AuditLog.sha256Hex(Data((prev + canonicalBody).utf8)) }

    /// 다음 줄의 prev가 될 값. pruned 표지는 사슬 밖이라 자기 prev를 넘긴다
    var chainHead: String { event == AuditLog.prunedEvent ? prev : hash }

    var line: String {
        JSONValue.object([
            JSONMember("event", .string(event)),
            JSONMember("fields", fieldsValue),
            JSONMember("hash", .string(hash)),
            JSONMember("prev", .string(prev)),
            JSONMember("ts", .string(ts)),
        ]).serialized()
    }

    static func parse(_ data: Data) -> AuditRecord? {
        // 알려진 다섯 열쇠만 있어야 한다 (해시에 들지 않는 열쇠를 몰래 더하지 못하게)
        guard let v = try? JSONParser.parse(data), v.members?.count == 5,
              let ts = v["ts"]?.stringValue, let event = v["event"]?.stringValue,
              let prev = v["prev"]?.stringValue, let hash = v["hash"]?.stringValue,
              let fm = v["fields"]?.members else { return nil }
        var fields: [String: String] = [:]
        for m in fm {
            guard let s = m.value.stringValue, fields[m.key] == nil else { return nil }
            fields[m.key] = s
        }
        return AuditRecord(ts: ts, event: event, fields: fields, prev: prev, hash: hash)
    }
}
