import Foundation
import RetouchConfig
import RetouchIPC

/// 코어에 닿지 못했을 때 훅이 스스로 내리는 결정. 실패는 닫힌 쪽으로 간다.
public enum HookFallback {
    public static let frozenReason = String(localized: "Retouch: 사람이 멈춤 (코어 응답 없음)")
    public static let unreadableReason = String(localized: "Retouch: 멈춤 상태를 확인할 수 없음 (코어 응답 없음)")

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

/// HookReply를 에이전트별 도구 실행 전 훅의 표준 출력으로 바꾼다
public enum HookOutput {
    public static let defaultAllowReason = String(localized: "Retouch: 사람이 트랙패드로 승인함")
    public static let defaultDenyReason = String(localized: "Retouch: 거부됨")

    /// 빈 문자열이면 아무것도 출력하지 않는다
    /// - Claude Code 권한 요청(PermissionRequest): decision.behavior allow, deny(message). passthrough는 출력 없음 (원래 확인 창)
    /// - Claude Code: allow와 deny는 hookSpecificOutput. passthrough는 출력 없음 (원래 확인 흐름)
    /// - Codex CLI: deny만 hookSpecificOutput. allow와 passthrough는 출력 없음 (Codex의 승인 정책을 그대로 따른다)
    /// - Grok Build(옛 Cursor): 늘 JSON을 낸다 (잘못된 출력은 막힘으로 본다). passthrough는 permission 없이 이어 가기
    /// - Antigravity CLI: allow는 auto_approve, deny는 decision deny, passthrough는 출력 없음
    public static func render(_ reply: HookReply, agent: AgentKind = .claude, stage: HookStage = .preToolUse) -> String {
        let reason = reply.reason.flatMap { $0.isEmpty ? nil : $0 }
            ?? (reply.decision == .allow ? defaultAllowReason : defaultDenyReason)
        if stage == .permissionRequest {
            // 권한 요청 훅은 Claude Code에만 넣는다. 다른 에이전트라면 아무것도 바꾸지 않는다
            guard agent == .claude else { return "" }
            var decision: [JSONMember]
            switch reply.decision {
            case .passthrough: return ""
            case .allow: decision = [JSONMember("behavior", .string("allow"))]
            case .deny: decision = [JSONMember("behavior", .string("deny")), JSONMember("message", .string(reason))]
            }
            return JSONValue.object([
                JSONMember("hookSpecificOutput", .object([
                    JSONMember("hookEventName", .string("PermissionRequest")),
                    JSONMember("decision", .object(decision)),
                ])),
            ]).serialized()
        }
        switch agent {
        case .claude, .codex:
            let decision: String
            switch reply.decision {
            case .passthrough: return ""
            case .allow:
                if agent == .codex { return "" }
                decision = "allow"
            case .deny: decision = "deny"
            }
            return JSONValue.object([
                JSONMember("hookSpecificOutput", .object([
                    JSONMember("hookEventName", .string("PreToolUse")),
                    JSONMember("permissionDecision", .string(decision)),
                    JSONMember("permissionDecisionReason", .string(reason)),
                ])),
            ]).serialized()
        case .cursor:
            var m = [JSONMember("continue", .bool(true))]
            switch reply.decision {
            case .passthrough: break
            case .allow: m.append(JSONMember("permission", .string("allow")))
            case .deny:
                m.append(JSONMember("permission", .string("deny")))
                m.append(JSONMember("user_message", .string(reason)))
                m.append(JSONMember("agent_message", .string(reason)))
            }
            return JSONValue.object(m).serialized()
        case .antigravity:
            switch reply.decision {
            case .passthrough: return ""
            case .allow:
                return JSONValue.object([JSONMember("decision", .string("auto_approve")), JSONMember("reason", .string(reason))]).serialized()
            case .deny:
                return JSONValue.object([JSONMember("decision", .string("deny")), JSONMember("reason", .string(reason))]).serialized()
            }
        }
    }
}

public enum HookInputError: Error, LocalizedError {
    case notJSONObject
    case missingToolName
    case unexpectedReply

    public var errorDescription: String? {
        switch self {
        case .notJSONObject: String(localized: "훅 입력이 JSON 객체가 아닙니다")
        case .missingToolName: String(localized: "훅 입력에 tool_name이 없습니다")
        case .unexpectedReply: String(localized: "코어가 예상하지 못한 답을 보냈습니다")
        }
    }
}

/// 에이전트가 표준 입력으로 주는 도구 실행 전 훅 입력 읽기
public enum HookInput {
    public static func parse(_ data: Data, agent: AgentKind = .claude, stage: HookStage = .preToolUse,
                             parentPID: Int32, parentPath: String?) throws -> HookRequest {
        guard let v = try? JSONParser.parse(data), case .object = v else { throw HookInputError.notJSONObject }
        var tool: String?
        var input: JSONValue?
        var cwd = v["cwd"]?.stringValue
        var session = v["session_id"]?.stringValue
        var thread: String?
        var toolUseID: String?
        var transcript: String?
        switch agent {
        case .claude, .codex:
            tool = v["tool_name"]?.stringValue
            input = v["tool_input"]
            // Claude Code의 하위 에이전트는 대화(session_id)를 같이 쓰고 agent_id로 갈린다
            if agent == .claude {
                thread = v["agent_id"]?.stringValue
                toolUseID = v["tool_use_id"]?.stringValue
                transcript = v["transcript_path"]?.stringValue
            }
        case .cursor:
            tool = v["tool_name"]?.stringValue
            input = v["tool_input"]
            // tool_input이 JSON 문자열로 올 때가 있다
            if let s = input?.stringValue, let parsed = try? JSONParser.parse(Data(s.utf8)), case .object = parsed { input = parsed }
            session = v["conversation_id"]?.stringValue
            if cwd == nil { cwd = v["workspace_roots"]?.elements?.first?.stringValue }
            // 셸 도구는 Claude Code의 이름으로 맞춘다 (허용 목록의 Bash(…) 패턴이 그대로 맞게)
            if tool == "Shell", input?["command"]?.stringValue != nil { tool = "Bash" }
        case .antigravity:
            tool = v["toolCall"]?["name"]?.stringValue
            input = v["toolCall"]?["args"]
            session = v["conversationId"]?.stringValue
            if cwd == nil { cwd = v["workspacePaths"]?.elements?.first?.stringValue }
            if tool == "run_command", let cmd = input?["CommandLine"]?.stringValue {
                // 명령마다 작업 폴더(Cwd)를 따로 준다
                if let dir = input?["Cwd"]?.stringValue, !dir.isEmpty { cwd = dir }
                tool = "Bash"
                input = .object([JSONMember("command", .string(cmd))])
            }
        }
        guard let tool, !tool.isEmpty else { throw HookInputError.missingToolName }
        // 키 순서를 지킨 채 원문 그대로 넘긴다 (승인 패널이 그대로 보여 준다)
        return HookRequest(toolName: tool, toolInputJSON: input.map { $0.serialized() } ?? "{}", cwd: cwd,
                           sessionID: session, parentPID: parentPID, parentPath: parentPath,
                           agentKind: agent == .claude ? nil : agent, stage: stage == .preToolUse ? nil : stage, threadID: thread,
                           toolUseID: toolUseID, transcriptPath: transcript)
    }
}

/// 에이전트의 알림 훅과 멈춤 훅 입력 읽기. 알릴 것이 아니면 nil
public enum NoticeInput {
    /// Claude Code Notification 훅에서 사람을 기다린다는 뜻인 종류
    static let waitingTypes: Set<String> = ["permission_prompt", "idle_prompt", "elicitation_dialog", "elicitation_url_dialog",
                                            "agent_needs_input"]

    /// event: "notification" 또는 "stop"
    public static func parse(_ data: Data, event: String, agent: AgentKind, parentPID: Int32) -> AgentNotice? {
        guard let v = try? JSONParser.parse(data), case .object = v else { return nil }
        func clean(_ s: String?) -> String? {
            guard let s else { return nil }
            let t = MCPServer.sanitizeStep(s)
            return t.isEmpty ? nil : String(t.prefix(160))
        }
        switch event {
        case "notification":
            // Claude Code만 이 훅을 쓴다. 종류가 없으면(예전 버전) 기다림으로 본다
            if let type = v["notification_type"]?.stringValue, !waitingTypes.contains(type) { return nil }
            return AgentNotice(kind: .waiting, agent: agent, message: clean(v["message"]?.stringValue), parentPID: parentPID)
        case "stop":
            switch agent {
            case .claude, .codex:
                // 다른 멈춤 훅이 일을 이어 가게 한 뒤의 멈춤은 다시 알리지 않는다
                if v["stop_hook_active"]?.boolValue == true { return nil }
            case .cursor:
                // 사람이 멈췄거나 오류로 끝난 것은 알리지 않는다
                if let s = v["status"]?.stringValue, s != "completed" { return nil }
            case .antigravity:
                if v["fullyIdle"]?.boolValue == false { return nil }
            }
            return AgentNotice(kind: .done, agent: agent, message: nil, parentPID: parentPID)
        default:
            return nil
        }
    }
}

/// `retouch hook pre-tool-use`와 `permission-request`의 판단 과정. 명령줄 도구가 부르고, 테스트는 가짜 코어로 부른다.
/// 어떤 오류든 HookFallback으로 결정한다
public enum HookRunner {
    public static func decide(input: Data, agent: AgentKind = .claude, stage: HookStage = .preToolUse, parentPID: Int32,
                              parentPath: String?, core: (IPCRequest) throws -> IPCResponse,
                              freezeFileURL: URL, audit: AuditLog?) -> HookReply {
        var toolName = "?"
        do {
            let req = try HookInput.parse(input, agent: agent, stage: stage, parentPID: parentPID, parentPath: parentPath)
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
