import Foundation
import RetouchConfig
import RetouchIPC

/// 코어에 닿지 못했을 때 훅이 스스로 내리는 결정. 실패는 닫힌 쪽으로 간다.
public enum HookFallback {
    public static let frozenReason = "Retouch: 사람이 멈춤 (코어 응답 없음)"
    public static let unreadableReason = "Retouch: 멈춤 상태를 확인할 수 없음 (코어 응답 없음)"

    public static var defaultFreezeFileURL: URL { RetouchPaths.freezeState }

    /// - 파일 없음: 원래 흐름(passthrough). Retouch를 쓰지 않거나 한 번도 멈춘 적 없는 상태
    /// - 읽을 수 있고 멈춤: 거부
    /// - 읽을 수 있고 멈춤 아님: 원래 흐름
    /// - 있지만 읽을 수 없거나 깨짐: 거부
    public static func decide(freezeFileURL: URL) -> HookReply {
        var st = stat()
        if stat(freezeFileURL.path, &st) != 0 {
            let e = errno
            if e == ENOENT || e == ENOTDIR { return HookReply(decision: .passthrough) }
            return HookReply(decision: .deny, reason: unreadableReason)
        }
        switch FreezeFile.frozenFlag(at: freezeFileURL) {
        case true?: return HookReply(decision: .deny, reason: frozenReason)
        case false?: return HookReply(decision: .passthrough)
        case nil: return HookReply(decision: .deny, reason: unreadableReason)
        }
    }
}

/// 멈춤 상태 파일 (코어가 쓰고, 훅이 코어 없이 읽는다)
public enum FreezeFile {
    /// frozen 값만 읽는다 (날짜 형식이 바뀌어도 판단할 수 있게). 읽을 수 없거나 깨졌으면 nil
    public static func frozenFlag(at url: URL) -> Bool? {
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let n = obj["frozen"] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    public static func read(at url: URL = RetouchPaths.freezeState) -> FreezeState? {
        JSONFile.read(FreezeState.self, from: url)
    }

    /// 코어가 응답하지 않을 때 명령줄에서 멈춘다. 코어가 다시 뜨면 이 파일에서 멈춤을 복원한다.
    /// (멈추기만 한다. 풀기는 이 모듈 어디에도 없다)
    public static func markFrozen(reason: String, at url: URL = RetouchPaths.freezeState, now: Date = Date()) throws {
        var s = read(at: url) ?? FreezeState()
        if s.frozen { return }
        s.frozen = true
        s.since = now
        s.reason = reason
        try JSONFile.write(s, to: url)
    }
}

/// HookReply를 Claude Code PreToolUse 훅의 표준 출력으로 바꾼다
public enum HookOutput {
    public static let defaultAllowReason = "Retouch: 사람이 트랙패드로 승인함"
    public static let defaultDenyReason = "Retouch: 거부됨"

    /// allow, deny는 한 줄 JSON. passthrough는 빈 문자열 (아무것도 출력하지 않아 원래 확인 흐름으로 넘긴다)
    public static func render(_ reply: HookReply) -> String {
        let decision: String
        let fallbackReason: String
        switch reply.decision {
        case .passthrough: return ""
        case .allow: decision = "allow"; fallbackReason = defaultAllowReason
        case .deny: decision = "deny"; fallbackReason = defaultDenyReason
        }
        let reason = reply.reason.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackReason
        return JSONValue.object([
            JSONMember("hookSpecificOutput", .object([
                JSONMember("hookEventName", .string("PreToolUse")),
                JSONMember("permissionDecision", .string(decision)),
                JSONMember("permissionDecisionReason", .string(reason)),
            ])),
        ]).serialized()
    }
}

public enum HookInputError: Error, LocalizedError {
    case notJSONObject
    case missingToolName
    case unexpectedReply

    public var errorDescription: String? {
        switch self {
        case .notJSONObject: "훅 입력이 JSON 객체가 아닙니다"
        case .missingToolName: "훅 입력에 tool_name이 없습니다"
        case .unexpectedReply: "코어가 예상하지 못한 답을 보냈습니다"
        }
    }
}

/// Claude Code가 표준 입력으로 주는 PreToolUse 입력 읽기
public enum HookInput {
    public static func parse(_ data: Data, parentPID: Int32, parentPath: String?) throws -> HookRequest {
        guard let v = try? JSONParser.parse(data), case .object = v else { throw HookInputError.notJSONObject }
        guard let tool = v["tool_name"]?.stringValue, !tool.isEmpty else { throw HookInputError.missingToolName }
        // 키 순서를 지킨 채 원문 그대로 넘긴다 (승인 패널이 그대로 보여 준다)
        let input = v["tool_input"].map { $0.serialized() } ?? "{}"
        return HookRequest(toolName: tool, toolInputJSON: input, cwd: v["cwd"]?.stringValue,
                           sessionID: v["session_id"]?.stringValue, parentPID: parentPID, parentPath: parentPath)
    }
}

/// `retouch hook pre-tool-use`의 판단 과정. 명령줄 도구가 부르고, 테스트는 가짜 코어로 부른다.
/// 어떤 오류든 HookFallback으로 결정한다
public enum HookRunner {
    public static func decide(input: Data, parentPID: Int32, parentPath: String?,
                              core: (IPCRequest) throws -> IPCResponse,
                              freezeFileURL: URL, audit: AuditLog?) -> HookReply {
        var toolName = "?"
        do {
            let req = try HookInput.parse(input, parentPID: parentPID, parentPath: parentPath)
            toolName = req.toolName
            guard case .hook(let reply) = try core(.hook(req)) else { throw HookInputError.unexpectedReply }
            return reply
        } catch {
            let reply = HookFallback.decide(freezeFileURL: freezeFileURL)
            audit?.append(event: "hook.fallback", fields: [
                "tool": toolName,
                "decision": reply.decision.rawValue,
                "error": error.localizedDescription,
                "parentPID": String(parentPID),
                "parentPath": parentPath ?? "",
            ])
            return reply
        }
    }
}
