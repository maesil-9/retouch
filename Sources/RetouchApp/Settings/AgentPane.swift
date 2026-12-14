import AgentBridge
import GestureEngine
import RetouchConfig
import RetouchIPC
import SwiftUI

/// 에이전트 안전 기능, 승인 허용 목록, Claude Code 연결, 위협 모델과 한계.
struct AgentPane: View {
    @Environment(AppState.self) private var state
    @State private var showSnippet = false
    @State private var showDetails = false
    @State private var confirmDisconnect = false

    static let threatModel = "Retouch는 실수하거나 화면을 잘못 읽은 에이전트를 사람이 즉시 세우는 안전장치다. 같은 사용자 계정에서 셸을 쥔 채 작정하고 우회하는 프로그램을 가두는 보안 경계는 아니다."

    static let limitations = "브라우저 확장형 에이전트(페이지 안에서 DOM 이벤트로 조작), 원격 VM에서 도는 에이전트, 접근성 API(AXPress 등)로 직접 조작하는 에이전트는 OS 입력 경로를 거치지 않으므로 입력 차단으로 멈출 수 없다. 그 프로세스를 확인할 수 있으면 SIGSTOP으로 세우고, 호스트 훅이 있으면 그쪽으로 멈추며, 둘 다 안 되면 멈출 수 없다. Universal Control이나 화면 공유로 원격 조작하는 사람의 입력도 합성 입력으로 보여 멈춤 중에는 막힌다. 어느 프로세스든 보안 입력을 켜 두면 그동안 이벤트 탭은 키보드 이벤트를 받지 못한다(마우스는 받는다). Retouch는 이를 알아채고, 그동안은 에이전트 프로세스 정지로 멈춤을 유지한다."

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                Text(Self.threatModel)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Footnote("에이전트를 믿을 수 없다면 다른 macOS 사용자, VM, 샌드박스에서 돌리세요.")
            } header: {
                Text("Retouch가 하는 일")
            }

            statusSection

            connectionSection

            approvalSection

            Section {
                Toggle("에이전트 안전 기능", isOn: $state.config.agent.safetyEnabled)
                Footnote("끄려면 트랙패드에 ✓를 그려 확인해야 합니다. 켜기 스위치와 1시간 일시 정지는 고전 제스처만 멈추고, 이 기능은 그대로 둡니다.")
                Toggle("손바닥으로 덮어 멈추기", isOn: $state.config.agent.freezeOnPalm)
                LabeledContent("멈춤 단축키") {
                    KeyComboField(combo: $state.config.agent.freezeShortcut)
                        .frame(maxWidth: 320)
                }
                Picker("사람 우선", selection: $state.config.agent.humanFirst) {
                    Text("사람이 조작하면 에이전트 멈추기").tag(HumanFirst.freeze)
                    Text("끔").tag(HumanFirst.off)
                }
                Footnote("에이전트가 조작하는 중에 사람이 키보드나 트랙패드를 쓰면, 에이전트를 멈추고 사람에게 넘깁니다.")
                Toggle("멈출 때 에이전트 프로세스 정지", isOn: $state.config.agent.stopProcesses)
                Footnote("셸, 파일, 네트워크처럼 입력이 아닌 경로를 쓰는 에이전트를 위해, 확인된 에이전트 프로세스를 SIGSTOP으로 세우고 재개할 때 깨웁니다.")
                Toggle("Touch ID로 재개", isOn: $state.config.agent.touchIDResume)
                Footnote("생체 인증만 받습니다. 암호로는 풀 수 없습니다. 트랙패드에 그린 ✓로는 언제나 재개할 수 있습니다.")
                Toggle("지켜보기 오버레이", isOn: $state.config.agent.watchOverlay)
                Stepper(value: $state.config.agent.logDays, in: 1...365) {
                    LabeledContent("로그 보관 기간") { Text("\(state.config.agent.logDays)일") }
                }
            } header: {
                Text("안전 기능")
            } footer: {
                Footnote("멈추기는 어디서든 할 수 있지만, 풀기와 승인은 트랙패드에 그린 ✓나 Touch ID로만 합니다. 메뉴, 명령줄, 마우스로 그린 획으로는 풀 수 없습니다.")
            }

            Section("에이전트 제스처") {
                ForEach(GestureCatalog.agent) { info in
                    AgentGestureRow(info: info)
                }
            }

            Section {
                StringListEditor(items: $state.config.agent.notAgents, placeholder: "번들 id", showsApps: true, allowsAppPicker: true)
            } header: {
                Text("에이전트로 보지 않을 앱")
            } footer: {
                Footnote("Keyboard Maestro 같은 자동화 앱입니다. 사람 우선과 울타리에서만 빠지고, 멈춤에는 예외가 없습니다.")
            }

            Section {
                StringListEditor(items: $state.config.agent.knownAgents, placeholder: "번들 id 또는 실행 파일 이름", showsApps: true,
                                 allowsAppPicker: true)
            } header: {
                Text("에이전트로 보는 앱")
            } footer: {
                Footnote("이 앱이 합성 입력을 보내면 에이전트로 봅니다. 훅과 MCP로 연결한 프로세스는 저절로 더해집니다.")
            }

            otherClientsSection

            Section("한계") {
                Text(Self.limitations)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .task { await state.refreshHookState() }
        .confirmationDialog("Claude Code 연결을 끊을까요?", isPresented: $confirmDisconnect) {
            Button("연결 해제", role: .destructive) { state.disconnectClaude() }
        } message: {
            Text("연결을 끊으면 멈춤 중에도 Claude Code의 도구 호출을 막지 못하고, 트랙패드 승인과 '이거'도 쓸 수 없습니다.")
        }
    }

    // MARK: 지금 상태

    @ViewBuilder private var statusSection: some View {
        Section("지금 상태") {
            if state.isFrozen {
                Callout(.danger, title: "에이전트 멈춤 중") {
                    if let f = state.status?.freeze {
                        if let since = f.since { Text("\(Fmt.time(since))부터 · \(f.reason ?? "이유 없음")") }
                        if !f.stoppedPIDs.isEmpty {
                            Text("정지한 프로세스: \(f.stoppedPIDs.map(String.init).joined(separator: ", "))")
                                .font(.system(.caption, design: .monospaced))
                        }
                    }
                    Text("트랙패드에 ✓를 그리면 다시 움직입니다.")
                    if state.config.agent.touchIDResume {
                        Button("계속 (Touch ID)") { state.resumeWithTouchID() }
                            .disabled(!state.coreReachable)
                    }
                }
            } else {
                LabeledContent("제어") { Text(controlText).foregroundStyle(.secondary) }
                Button("에이전트 멈추기") { state.freezeAgents() }
            }
            if let p = state.status?.pendingApproval {
                LabeledContent("승인 대기") {
                    Text("\(p.tool) · \(p.agent)").font(.system(.body, design: .monospaced))
                }
                Footnote("화면 가운데 승인 패널을 보고 트랙패드에 ✓(허용)나 ✗(거부)를 그리세요. \(Fmt.relative(p.expires)) 거부됩니다.")
            }
            if let s = state.status {
                if s.secureInput {
                    Label("보안 입력이 켜져 있습니다. 그동안은 키보드 차단 대신 에이전트 프로세스 정지로 멈춥니다.",
                          systemImage: "lock.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                if !s.eventTapActive {
                    Label("이벤트 탭이 꺼져 있어 입력 차단이 동작하지 않습니다. 멈춤은 프로세스 정지와 훅으로 유지합니다.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var controlText: String {
        guard let s = state.status else { return state.didFirstPoll ? "코어에 연결되지 않음" : "확인 중" }
        switch s.control {
        case .agent: return "에이전트가 조작할 수 있음"
        case .human: return "사람 우선: 사람이 조작 중"
        case .frozen: return "멈춤"
        }
    }

    // MARK: 에이전트 연결

    @ViewBuilder private var connectionSection: some View {
        Section {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "terminal")
                    .font(.title3)
                    .frame(width: 28)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude Code").fontWeight(.medium)
                    Text(connectionDetail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                StatusDot(ok: connectionKind == .connected, text: connectionTitle, warn: connectionKind != .connected)
            }
            HStack {
                switch connectionKind {
                case .connected:
                    Button("연결 해제…", role: .destructive) { confirmDisconnect = true }
                        .disabled(state.claude?.hookIsManaged == true)
                case .stale:
                    Button("다시 연결") { state.connectClaude() }.buttonStyle(.borderedProminent)
                case .notConnected, .partial:
                    Button("Claude Code에 연결") { state.connectClaude() }.buttonStyle(.borderedProminent)
                }
                Spacer()
            }
            if state.claudeNeedsRestart {
                Callout(.info, title: "Claude Code를 다시 시작하세요") {
                    Text("이미 열려 있는 Claude Code 세션은 새 설정을 읽지 못합니다. 세션을 끝내고 다시 시작하면 적용됩니다.")
                }
            }
            if let e = state.integrationError {
                Text(e).font(.caption).foregroundStyle(.red)
            }
            Footnote("연결하면 Retouch가 Claude Code 설정 파일(~/.claude/settings.json, ~/.claude.json)에 훅과 MCP 서버를 넣습니다. 그러면 멈춤 중에 Claude Code의 도구 호출을 막고, 아래 목록에 맞는 호출을 트랙패드 ✓와 ✗로 승인하고, '이거'로 가리킨 것을 Claude Code가 가져갈 수 있습니다.")

            DisclosureGroup("자세히", isExpanded: $showDetails) {
                detailRows.padding(.top, 4)
            }
        } header: {
            Text("에이전트 연결")
        }
    }

    private var connectionKind: ClaudeConnection.Kind { state.claude?.kind ?? .notConnected }

    private var connectionTitle: String {
        switch connectionKind {
        case .connected: "연결됨"
        case .partial: "일부만 연결됨"
        case .stale: "다시 연결 필요"
        case .notConnected: "연결 안 됨"
        }
    }

    private var connectionDetail: String {
        switch connectionKind {
        case .connected:
            if let seen = state.status?.hookSeen { return "마지막 호출 \(Fmt.relative(seen))" }
            return "아직 호출 없음. Claude Code가 도구를 한 번 쓰면 여기에 표시됩니다"
        case .partial:
            return state.hookState == .notInstalled ? "MCP만 있고 훅이 없습니다" : "훅만 있고 MCP가 없습니다"
        case .stale:
            if state.claude?.hookIsManaged == true { return "관리형 설정의 훅이 다른 위치의 Retouch를 가리킵니다. 관리자 권한으로 고쳐야 합니다" }
            return "다른 위치의 Retouch에 연결되어 있습니다. 앱을 옮겼다면 다시 연결하세요"
        case .notConnected:
            return state.claude?.claudeFound == false ? "이 맥에서 Claude Code를 쓴 흔적이 없습니다. 설치한 뒤 연결하세요" : "연결하면 트랙패드로 멈추고 승인할 수 있습니다"
        }
    }

    /// 훅과 MCP를 따로 보고 고치는 곳 (대부분은 위의 단추 하나로 충분하다)
    @ViewBuilder private var detailRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("PreToolUse 훅") {
                StatusDot(ok: hookInstalled, text: hookText, warn: !hookInstalled)
            }
            if let cmd = hookCommand {
                Text(cmd)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            LabeledContent("MCP 서버") {
                StatusDot(ok: state.mcpInstalled, text: state.mcpInstalled ? "등록됨" : "등록 안 됨", warn: true)
            }
            LabeledContent("연결된 MCP 클라이언트") {
                let clients = state.status?.mcpClients ?? []
                Text(clients.isEmpty ? "없음" : clients.joined(separator: ", ")).foregroundStyle(.secondary)
            }
            Footnote("훅은 멈춤 중에 모든 도구 호출을 거부하고, 허용 목록에 맞는 호출을 트랙패드로 결정합니다. 코어가 응답하지 않으면 저장된 멈춤 상태를 읽어 판단합니다. MCP는 '이거'로 가리킨 컨텍스트 받기, 현재 단계 공유, 멈춤 상태 조회만 합니다. 승인 도구는 없습니다.")

            DisclosureGroup("관리형 설정으로 넣기 (관리자 권한 필요)", isExpanded: $showSnippet) {
                VStack(alignment: .leading, spacing: 8) {
                    Footnote("셸을 가진 에이전트가 훅을 지우기 어렵게 하려면, 아래 조각을 관리형 설정 파일 /Library/Application Support/ClaudeCode/managed-settings.json에 넣으세요. 이 파일은 관리자 권한이 있어야 고칠 수 있습니다.")
                    CopyableCode(text: ClaudeIntegration.managedSettingsSnippet())
                }
                .padding(.top, 4)
            }

            LabeledContent("명령줄 도구") {
                Text(ClaudeIntegration.cliPath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    // MARK: 승인 허용 목록

    @ViewBuilder private var approvalSection: some View {
        @Bindable var state = state
        Section {
            StringListEditor(items: $state.config.agent.gestureApproval, placeholder: "예: Bash(npm test:*)",
                             emptyText: "비어 있습니다. 모든 승인은 Claude Code의 원래 확인 창으로 갑니다.",
                             monospaced: true, validate: ApprovalPattern.validate)
        } header: {
            Text("트랙패드로 승인할 도구")
        } footer: {
            Footnote("도구 이름과 인자 패턴으로 적습니다. 예: Bash(npm test:*)는 npm test로 시작하는 명령, Edit(src/**)는 src 폴더 안의 파일 편집입니다. Retouch는 결제나 삭제 같은 위험을 스스로 판별할 수 없으므로, Bash나 컴퓨터 유즈 도구처럼 무엇이든 하는 도구를 통째로 넣을 수는 없습니다. 목록에 맞는 호출은 화면 가운데 승인 패널에 실제 인자와 함께 뜨고, 트랙패드 ✓로 허용, ✗나 60초 경과로 거부합니다. 목록에 없는 호출은 Claude Code의 원래 확인 창으로 갑니다.")
        }
    }

    // MARK: 다른 MCP 클라이언트

    @ViewBuilder private var otherClientsSection: some View {
        Section {
            Footnote("MCP를 지원하는 다른 에이전트도 Retouch의 MCP 서버를 쓸 수 있습니다. 그 에이전트의 MCP 설정 파일에 아래 조각을 넣으세요. 멈춤은 연결과 상관없이 모든 에이전트에 걸립니다.")
            CopyableCode(text: ClaudeIntegration.mcpConfigSnippet())
        } header: {
            Text("다른 에이전트 (MCP)")
        }
    }

    private var hookInstalled: Bool { state.hookState != .notInstalled }

    private var hookCommand: String? {
        switch state.hookState {
        case .installed(let c), .managed(let c): c
        case .notInstalled: nil
        }
    }

    private var hookText: String {
        switch state.hookState {
        case .notInstalled: "설치 안 됨"
        case .installed: state.status?.hookSeen == nil ? "설치됨, 아직 호출 없음" : "사용 중"
        case .managed: "관리형 설정으로 설치됨"
        }
    }
}

/// 에이전트 제스처 한 줄. ✓와 ✗는 재개와 거부의 유일한 손 경로라 끌 수 없다
struct AgentGestureRow: View {
    @Environment(AppState.self) private var state
    let info: GestureInfo

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            GestureIcon(raw: info.id.raw, tint: .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.name).fontWeight(.medium)
                Text(info.how).font(.callout).foregroundStyle(.secondary)
                if let note = info.note {
                    Text(note).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            if info.id == GestureIDs.check || info.id == GestureIDs.cross {
                Text("항상 켜짐").font(.callout).foregroundStyle(.secondary)
            } else if info.id == GestureIDs.palm {
                Toggle(info.name, isOn: Binding(get: { state.config.agent.freezeOnPalm },
                                                set: { state.config.agent.freezeOnPalm = $0 }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            } else {
                Toggle(info.name, isOn: state.gestureEnabledBinding(info.id).binding)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
        }
    }
}

/// 제스처 승인 허용 목록의 패턴 검사. 도구를 통째로 넣는 것은 막는다
enum ApprovalPattern {
    static func validate(_ p: String) -> String? {
        guard let open = p.firstIndex(of: "("), p.hasSuffix(")") else {
            return "도구 이름과 인자 패턴을 함께 쓰세요. 예: Bash(npm test:*). 도구를 통째로 넣을 수는 없습니다"
        }
        let name = p[..<open].trimmingCharacters(in: .whitespaces)
        let args = String(p[p.index(after: open)..<p.index(before: p.endIndex)])
        if name.isEmpty { return "도구 이름이 없습니다" }
        if name.contains("*") || name.contains("?") { return "도구 이름에는 와일드카드를 쓸 수 없습니다" }
        let lower = name.lowercased()
        if lower == "computer" || lower.contains("computer-use") || lower.contains("computer_use") || lower.contains("computeruse") {
            return "컴퓨터 유즈 도구는 무엇이든 할 수 있어 제스처 승인에 넣을 수 없습니다"
        }
        let meaningful = args.filter { !"*:/ .\t".contains($0) }
        if meaningful.isEmpty {
            return "이 패턴은 모든 호출에 맞습니다. 범위를 좁히세요. 예: Bash(npm test:*), Edit(src/**)"
        }
        return nil
    }
}
