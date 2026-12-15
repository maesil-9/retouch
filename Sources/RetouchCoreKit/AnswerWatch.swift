import Darwin
import Foundation
import RetouchIPC

/// 에이전트의 권한 확인에 사람이 에이전트 창에서 답했는지 알아본다.
/// Claude Code는 확인 창의 답을 훅에 알리지 않고 훅을 끝내지도 않으므로, 답이 남기는 흔적을 본다.
/// - 거부하면 곧바로, 허용하면 도구가 끝난 뒤 대화 기록(transcript)에 그 호출의 tool_result가 적힌다.
/// - Bash를 허용하면 그 명령을 돌리는 셸이 에이전트의 자식 프로세스로 곧바로 뜬다 (명령이 길면 기록보다 훨씬 이르다).
/// 잘못 알아봐도 패널만 내려가고 에이전트의 확인 창은 그대로 남는다.
struct AnswerWatch {
    private struct File {
        let path: String
        var offset: UInt64
        var carry = Data()
    }

    private let needle: Data?
    private var files: [File] = []
    private let command: String?
    private let agentPID: pid_t
    private var seenChildren: Set<pid_t>

    /// 한 번에 읽는 기록의 최대 크기와, 줄이 끝나지 않은 채 들고 있을 최대 크기
    static let readLimit = 4 << 20
    static let carryLimit = 8 << 20

    /// 알아볼 흔적이 없으면 nil (tool_use_id도 Bash 명령도 모를 때)
    init?(request: HookRequest, toolUseID: String?, agentPID: pid_t) {
        self.agentPID = agentPID
        if let id = toolUseID, Self.plausibleID(id), let path = Self.usableTranscript(request.transcriptPath) {
            needle = Data("\"tool_use_id\":\"\(id)\"".utf8)
            var paths = [path]
            // 하위 에이전트의 기록은 대화 폴더 안의 subagents/agent-<id>.jsonl에 따로 쌓인다
            if let t = request.threadID, Self.plausibleID(t) {
                paths.append(String(path.dropLast(".jsonl".count)) + "/subagents/agent-\(t).jsonl")
            }
            files = paths.map { File(path: $0, offset: Self.size(of: $0) ?? 0) }
        } else {
            needle = nil
        }
        if request.toolName == "Bash", agentPID > 0,
           let d = request.toolInputJSON.data(using: .utf8),
           let raw = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["command"] as? String {
            let c = Self.normalize(raw)
            command = c.isEmpty ? nil : String(c.prefix(200))
        } else {
            command = nil
        }
        seenChildren = command == nil ? [] : Set(AgentProcesses.children(of: agentPID))
        if needle == nil && command == nil { return nil }
    }

    /// 지금까지 쌓인 흔적으로 보아 답이 났는지
    mutating func answered() -> Bool {
        if command != nil, commandStarted() { return true }
        guard let needle else { return false }
        for k in files.indices where resultWritten(&files[k], needle: needle) { return true }
        return false
    }

    // MARK: 대화 기록

    private func resultWritten(_ f: inout File, needle: Data) -> Bool {
        guard let size = Self.size(of: f.path) else { return false }
        if size < f.offset { f.offset = size; f.carry = Data() }
        guard size > f.offset, let h = FileHandle(forReadingAtPath: f.path) else { return false }
        defer { try? h.close() }
        do { try h.seek(toOffset: f.offset) } catch { return false }
        let chunk = h.readData(ofLength: Int(min(size - f.offset, UInt64(Self.readLimit))))
        f.offset += UInt64(chunk.count)
        var buf = f.carry + chunk
        let marker = Data("\"tool_result\"".utf8)
        // 끝난 줄만 본다. tool_result 줄에 이 호출의 id가 있으면 답이 난 것이다
        while let nl = buf.firstIndex(of: 0x0A) {
            let line = buf[buf.startIndex..<nl]
            if line.range(of: needle) != nil, line.range(of: marker) != nil { return true }
            buf = buf[buf.index(after: nl)...]
        }
        f.carry = buf.count > Self.carryLimit ? Data() : Data(buf)
        return false
    }

    /// 대화 기록으로 쓸 수 있는 파일: 절대 경로의 .jsonl이고, 이 사용자의 보통 파일
    static func usableTranscript(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/"), path.hasSuffix(".jsonl"), !path.contains("\0"),
              !path.split(separator: "/").contains("..") else { return nil }
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() else { return nil }
        return path
    }

    static func size(of path: String) -> UInt64? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return UInt64(st.st_size)
    }

    /// 파일 이름에 넣어도 되는 id (영숫자, _, -)
    static func plausibleID(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 128 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    // MARK: Bash 명령을 돌리는 셸

    private mutating func commandStarted() -> Bool {
        guard let command else { return false }
        for pid in AgentProcesses.children(of: agentPID) where seenChildren.insert(pid).inserted {
            if let line = AgentProcesses.commandLine(pid), Self.normalize(line).contains(command) { return true }
        }
        return false
    }

    /// 따옴표와 역슬래시를 빼고 공백을 하나로. 에이전트가 명령을 셸에 넘기며 따옴표를 바꿔 적어도 맞게
    static func normalize(_ s: String) -> String {
        s.filter { $0 != "'" && $0 != "\"" && $0 != "\\" }
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
            .joined(separator: " ")
    }
}
