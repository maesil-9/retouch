import AgentBridge
import GestureEngine
import RetouchConfig
import RetouchIPC
import SwiftUI

/// 에이전트 화면. 위에서부터 지금 상태, 연결, 승인, 알림, 안전 기능, 제스처, 앱 구분, 안내.
/// 긴 설명은 구역 제목 옆 ⓘ에 두고, 화면에는 고를 것만 둔다.
struct AgentPane: View {
    @Environment(AppState.self) private var state
    @State private var confirmDisconnect: AgentKind?

    var body: some View {
        Form {
            AgentStatusSection()
            AgentConnectionSection(confirmDisconnect: $confirmDisconnect)
            AgentApprovalSection()
            AgentNotifySection()
            AgentSafetySection()
            AgentGestureSection()
            AgentAppsSection()
            AgentAboutSection()
        }
        .formStyle(.grouped)
        .task { await state.refreshHookState() }
        .confirmationDialog(Text("\(confirmDisconnect?.displayName ?? "") 연결을 끊을까요?"),
                            isPresented: Binding(get: { confirmDisconnect != nil }, set: { if !$0 { confirmDisconnect = nil } })) {
            Button("연결 해제", role: .destructive) {
                if let k = confirmDisconnect {
                    if k == .claude { state.disconnectClaude() } else { state.disconnectOther(k) }
                }
                confirmDisconnect = nil
            }
        } message: {
            if confirmDisconnect == .claude {
                Text("연결을 끊으면 멈춤 중에도 Claude Code의 도구 호출을 막지 못하고, 트랙패드 승인과 '이거'도 쓸 수 없습니다.")
            } else {
                Text("연결을 끊으면 멈춤 중에도 그 에이전트의 도구 호출을 막지 못합니다. 입력 차단과 프로세스 정지는 그대로 동작합니다.")
            }
        }
    }
}

// MARK: - 지금 상태

private struct AgentStatusSection: View {
    @Environment(AppState.self) private var state

    private struct Look {
        var symbol: String
        var color: Color
        var title: LocalizedStringKey
        var subtitle: Text
    }

    private var look: Look {
        guard state.didFirstPoll else {
            return Look(symbol: "ellipsis", color: .gray, title: "확인 중", subtitle: Text("코어에 묻는 중입니다"))
        }
        guard let s = state.status else {
            return Look(symbol: "bolt.horizontal.circle", color: .gray, title: "코어에 연결되지 않음",
                        subtitle: Text("코어가 떠야 멈추고 승인할 수 있습니다"))
        }
        if s.freeze.frozen {
            let sub: Text
            if let since = s.freeze.since {
                sub = Text("\(Fmt.time(since))부터 · \(s.freeze.reason.map(FreezeState.displayReason) ?? String(localized: "이유 없음"))")
            } else {
                sub = Text("트랙패드에 ✓를 그리면 다시 움직입니다")
            }
            return Look(symbol: "hand.raised.fill", color: .red, title: "에이전트 멈춤", subtitle: sub)
        }
        if !state.config.agent.safetyEnabled {
            return Look(symbol: "shield.slash", color: .gray, title: "안전 기능 꺼짐", subtitle: Text("멈추기와 트랙패드 승인이 동작하지 않습니다"))
        }
        if s.control == .human {
            return Look(symbol: "person.fill", color: .blue, title: "사람이 조작 중",
                        subtitle: Text("사람 우선: 에이전트 입력을 잠시 막았습니다"))
        }
        if let w = s.waiting, !w.isEmpty {
            return Look(symbol: "ellipsis.bubble.fill", color: .orange, title: "에이전트가 기다립니다",
                        subtitle: Text(verbatim: w.map(\.name).joined(separator: ", ")))
        }
        return Look(symbol: "checkmark.shield.fill", color: .green, title: "지켜보는 중",
                    subtitle: Text("에이전트가 조작할 수 있습니다. 언제든 멈출 수 있습니다."))
    }

    var body: some View {
        let l = look
        Section {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(l.color.gradient)
                    Image(systemName: l.symbol)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(l.title).font(.title3.weight(.semibold))
                    l.subtitle.font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                actionButton
            }
            .padding(.vertical, 4)

            HStack(spacing: 18) {
                HowTo(title: "멈추기", items: freezeWays)
                HowTo(title: "풀기와 승인", items: resumeWays)
                Spacer(minLength: 0)
            }

            liveRows
        }
    }

    @ViewBuilder private var actionButton: some View {
        if state.isFrozen {
            if state.config.agent.touchIDResume {
                Button("Touch ID로 계속") { state.resumeWithTouchID() }
                    .controlSize(.large)
                    .disabled(!state.coreReachable)
            }
        } else if state.coreReachable {
            Button { state.freezeAgents() } label: {
                Label("멈추기", systemImage: "hand.raised.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
        }
    }

    private var freezeWays: [String] {
        var ways: [String] = []
        if state.config.agent.freezeOnPalm { ways.append(String(localized: "손바닥")) }
        if KeyCombo(state.config.agent.freezeShortcut) != nil { ways.append(KeyCombo.display(state.config.agent.freezeShortcut)) }
        ways.append(String(localized: "메뉴"))
        return ways
    }

    private var resumeWays: [String] {
        state.config.agent.touchIDResume ? ["✓", "Touch ID"] : ["✓"]
    }

    @ViewBuilder private var liveRows: some View {
        if let until = state.status?.autoApproveUntil {
            LiveRow(symbol: "checkmark.shield.fill", color: .orange, trailing: String(localized: "\(Fmt.time(until))까지")) {
                Text("자동 승인 중: 모든 승인 요청을 묻지 않고 허용합니다")
                Button("자동 승인 끝내기") { state.stopAutoApprove() }
                    .controlSize(.small)
            }
        }
        if let p = state.status?.pendingApproval {
            LiveRow(symbol: "checkmark.seal.fill", color: .orange, trailing: Fmt.relative(p.expires)) {
                if let n = p.count, n > 1 {
                    Text("승인 대기 \(n)개: \(p.tool) · \(p.agent) 외")
                } else {
                    Text("승인 대기: \(p.tool) · \(p.agent)")
                }
                Text("트랙패드에 ✓를 그리면 허용, X는 거부").font(.caption).foregroundStyle(.secondary)
            }
        }
        ForEach(state.status?.waiting ?? []) { w in
            LiveRow(symbol: w.kind == .waiting ? "ellipsis.bubble.fill" : "checkmark.circle.fill",
                    color: w.kind == .waiting ? .orange : .green, trailing: Fmt.relative(w.since)) {
                Text(w.kind == .waiting ? "\(w.name): 사람을 기다림" : "\(w.name): 할 일을 마침")
                if let m = w.message, !m.isEmpty {
                    Text(verbatim: m).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        ForEach(Array((state.status?.grants ?? []).enumerated()), id: \.offset) { _, g in
            LiveRow(symbol: "clock.badge.checkmark", color: .green, trailing: String(localized: "\(Fmt.time(g.until))까지")) {
                Text("묶음 승인").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: g.what).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            }
        }
        if let f = state.status?.freeze, f.frozen, !f.stoppedPIDs.isEmpty {
            LiveRow(symbol: "pause.circle.fill", color: .red, trailing: nil) {
                Text("정지한 프로세스 \(f.stoppedPIDs.count)개")
                Text(verbatim: f.stoppedPIDs.map(String.init).joined(separator: ", "))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
        if let s = state.status {
            if s.secureInput {
                LiveRow(symbol: "lock.fill", color: .orange, trailing: nil) {
                    Text("보안 입력이 켜져 있어, 멈추면 키보드 차단 대신 프로세스 정지로 멈춥니다")
                }
            }
            if !s.eventTapActive {
                LiveRow(symbol: "exclamationmark.triangle.fill", color: .orange, trailing: nil) {
                    Text("이벤트 탭이 꺼져 있습니다. 멈춤은 프로세스 정지와 훅으로 유지합니다")
                }
            }
        }
    }
}

/// "멈추기  손바닥 ⌃⌥⌘." 꼴의 짧은 안내
private struct HowTo: View {
    let title: LocalizedStringKey
    let items: [String]

    var body: some View {
        HStack(spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(items, id: \.self) { item in
                Text(verbatim: item)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
    }
}

/// 상태 구역의 한 줄: 아이콘, 내용, 오른쪽 시간
private struct LiveRow<Content: View>: View {
    let symbol: String
    let color: Color
    let trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) { content }
            Spacer(minLength: 8)
            if let trailing {
                Text(verbatim: trailing).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 연결

private struct AgentConnectionSection: View {
    @Environment(AppState.self) private var state
    @Binding var confirmDisconnect: AgentKind?
    @State private var showChannel = false
    @State private var showManual = false

    var body: some View {
        Section {
            claudeRow
            ForEach(OtherAgents.supported, id: \.self) { otherRow($0) }

            if state.claudeNeedsRestart {
                Label("이미 열려 있는 Claude Code 세션은 다시 시작해야 새 설정을 읽습니다", systemImage: "arrow.clockwise.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.blue)
            }
            if let e = state.integrationError {
                Text(verbatim: e).font(.caption).foregroundStyle(.red)
            }

            DisclosureGroup(isExpanded: $showChannel) {
                ChannelRows().padding(.top, 6)
            } label: {
                HStack(spacing: 8) {
                    Text("실행 중인 Claude Code 세션에 바로 보내기")
                    Pill("실험", color: .purple)
                }
            }

            DisclosureGroup("직접 설정", isExpanded: $showManual) {
                ManualRows().padding(.top, 6)
            }
        } header: {
            InfoHeader("에이전트 연결", info: "연결하면 Retouch가 그 에이전트의 사용자 설정 파일에 훅과 MCP 서버를 넣습니다. 그러면 멈춤 중에 도구 호출을 막고, 허용 목록에 맞는 호출을 트랙패드로 승인하고, 에이전트가 기다리거나 할 일을 마치면 알려 줍니다.\n\n연결하지 않아도 멈춤의 입력 차단과 프로세스 정지는 모든 에이전트에 걸립니다.")
        }
    }

    // MARK: Claude Code

    private var claudeKind: ClaudeConnection.Kind { state.claude?.kind ?? .notConnected }

    private var claudeRow: some View {
        let managed = state.claude?.hookIsManaged == true
        let kind = claudeKind
        return AgentRow(name: AgentKind.claude.displayName, symbol: "terminal", tint: .orange,
                         pill: pill(kind, found: state.claude?.claudeFound != false),
                         detail: claudeDetail(kind, managed: managed), note: nil,
                         primary: primaryTitle(kind, managedStale: managed && kind == .stale),
                         onPrimary: { state.connectClaude() },
                         onDisconnect: kind == .connected && !managed ? { confirmDisconnect = .claude } : nil)
    }

    private func claudeDetail(_ kind: ClaudeConnection.Kind, managed: Bool) -> String {
        switch kind {
        case .connected:
            if let seen = state.status?.hookSeen { return String(localized: "마지막 호출 \(Fmt.relative(seen))") }
            return String(localized: "아직 호출 없음")
        case .partial:
            return state.hookState == .notInstalled ? String(localized: "MCP만 있고 훅이 없습니다") : String(localized: "훅만 있고 MCP가 없습니다")
        case .stale:
            if managed { return String(localized: "관리형 설정의 훅이 다른 위치를 가리킵니다. 관리자 권한으로 고쳐야 합니다") }
            return String(localized: "다른 위치의 Retouch에 연결되어 있습니다")
        case .outdated:
            return String(localized: "다시 연결하면 기다림과 마침 알림이 켜집니다")
        case .notConnected:
            return state.claude?.claudeFound == false ? String(localized: "이 맥에서 쓴 흔적이 없습니다") : String(localized: "트랙패드로 멈추고 승인합니다")
        }
    }

    // MARK: 다른 에이전트

    private func otherRow(_ agent: AgentKind) -> some View {
        let s = state.otherAgents[agent]
        let kind = s?.kind ?? .notConnected
        let found = s?.found ?? false
        return AgentRow(name: agent.displayName, formerName: agent.formerName, symbol: Self.symbol(agent), tint: Self.tint(agent),
                         pill: pill(kind, found: found), detail: otherDetail(s), note: state.otherAgentNotes[agent],
                         // 이 맥에 없는 에이전트는 누를 수 없는 단추 대신 상태만 보인다
                         primary: kind == .notConnected && !found ? nil : primaryTitle(kind, managedStale: false),
                         onPrimary: { state.connectOther(agent) },
                         onDisconnect: kind == .connected ? { confirmDisconnect = agent } : nil)
    }

    private func otherDetail(_ s: OtherAgents.Status?) -> String {
        guard let s else { return String(localized: "확인 중") }
        switch s.kind {
        case .connected: return String(localized: "훅과 MCP 서버를 넣었습니다")
        case .partial: return String(localized: "일부만 연결되어 있습니다")
        case .stale, .outdated: return String(localized: "다른 위치의 Retouch에 연결되어 있습니다")
        case .notConnected: return s.found ? String(localized: "연결하면 트랙패드로 멈추고 승인합니다") : String(localized: "이 맥에서 쓴 흔적이 없습니다")
        }
    }

    static func symbol(_ agent: AgentKind) -> String {
        switch agent {
        case .claude: "terminal"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .cursor: "cursorarrow.rays"
        case .antigravity: "sparkles"
        }
    }

    static func tint(_ agent: AgentKind) -> Color {
        switch agent {
        case .claude: .orange
        case .codex: .gray
        case .cursor: .blue
        case .antigravity: .purple
        }
    }

    // MARK: 공통

    private func pill(_ kind: ClaudeConnection.Kind, found: Bool) -> Pill {
        switch kind {
        case .connected: Pill("연결됨", color: .green)
        case .partial: Pill("일부만", color: .orange)
        case .stale: Pill("다시 연결 필요", color: .orange)
        case .outdated: Pill("업데이트 필요", color: .orange)
        case .notConnected: found ? Pill("연결 안 됨", color: .secondary) : Pill("설치 안 됨", color: .secondary)
        }
    }

    private func primaryTitle(_ kind: ClaudeConnection.Kind, managedStale: Bool) -> LocalizedStringKey? {
        switch kind {
        case .connected: nil
        case .stale: managedStale ? nil : "다시 연결"
        case .outdated: "다시 연결"
        case .partial, .notConnected: "연결"
        }
    }
}

/// 에이전트 하나의 연결 줄: 아이콘, 이름과 상태, 한 줄 설명, 단추
private struct AgentRow: View {
    let name: String
    var formerName: String? = nil
    let symbol: String
    let tint: Color
    let pill: Pill
    let detail: String
    let note: String?
    let primary: LocalizedStringKey?
    let onPrimary: () -> Void
    let onDisconnect: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(verbatim: name).fontWeight(.medium).lineLimit(1)
                    if let formerName {
                        Text("옛 \(formerName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    pill
                }
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(verbatim: note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let primary {
                Button(primary, action: onPrimary)
                    .buttonStyle(.borderedProminent)
            }
            if let onDisconnect {
                Menu {
                    Button("연결 해제…", role: .destructive, action: onDisconnect)
                } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(Text("더 보기"))
            }
        }
        .padding(.vertical, 2)
    }
}

/// Claude Code 채널: '이거'와 물어보기를 실행 중인 세션에 바로 넣는다
private struct ChannelRows: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Claude Code를 이 명령으로 시작하면 '이거'로 가리킨 것이 그 세션에 바로 들어갑니다.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                InfoButton("채널은 Claude Code의 연구용 미리 보기 기능입니다. claude.ai 로그인이나 Console API 키가 있어야 하고, Team과 Enterprise 조직은 관리자가 채널을 허용해야 합니다. 이 명령으로 시작하지 않은 세션은 지금처럼 '이거'를 MCP로 가져갑니다.")
            }
            CopyableCode(text: "claude --dangerously-load-development-channels server:retouch")
            Toggle("물어보기도 그 세션으로 보내기", isOn: $state.config.agentAssist.askViaChannel)
            LabeledContent("기다리는 세션") {
                let l = state.status?.channelListeners ?? []
                if l.isEmpty {
                    Text("없음").foregroundStyle(.secondary)
                } else {
                    Text(verbatim: l.joined(separator: ", ")).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// 훅과 MCP를 따로 보고 고치는 곳 (대부분은 카드의 단추 하나로 충분하다)
private struct ManualRows: View {
    @Environment(AppState.self) private var state
    @State private var showManaged = false
    @State private var showSnippet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Claude Code 훅") {
                StatusDot(ok: hookInstalled, text: hookText, warn: !hookInstalled)
            }
            if let cmd = hookCommand {
                Text(verbatim: cmd)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            LabeledContent("Claude Code MCP 서버") {
                StatusDot(ok: state.mcpInstalled, text: state.mcpInstalled ? "등록됨" : "등록 안 됨", warn: true)
            }
            LabeledContent("연결된 MCP 클라이언트") {
                let clients = state.status?.mcpClients ?? []
                if clients.isEmpty {
                    Text("없음").foregroundStyle(.secondary)
                } else {
                    Text(verbatim: clients.joined(separator: ", ")).foregroundStyle(.secondary)
                }
            }
            LabeledContent("명령줄 도구") {
                Text(verbatim: ClaudeIntegration.cliPath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            DisclosureGroup("관리형 설정으로 넣기 (관리자 권한 필요)", isExpanded: $showManaged) {
                VStack(alignment: .leading, spacing: 8) {
                    Footnote("셸을 가진 에이전트가 훅을 지우기 어렵게 하려면, 이 조각을 /Library/Application Support/ClaudeCode/managed-settings.json에 넣으세요. 이 파일은 관리자 권한이 있어야 고칠 수 있습니다.")
                    CopyableCode(text: ClaudeIntegration.managedSettingsSnippet())
                }
                .padding(.top, 4)
            }
            DisclosureGroup("그 밖의 MCP 클라이언트", isExpanded: $showSnippet) {
                VStack(alignment: .leading, spacing: 8) {
                    Footnote("MCP를 지원하는 다른 에이전트도 Retouch의 MCP 서버를 쓸 수 있습니다. 그 에이전트의 MCP 설정 파일에 이 조각을 넣으세요.")
                    CopyableCode(text: ClaudeIntegration.mcpConfigSnippet())
                }
                .padding(.top, 4)
            }
        }
    }

    private var hookInstalled: Bool { state.hookState != .notInstalled }

    private var hookCommand: String? {
        switch state.hookState {
        case .installed(let c), .managed(let c): c
        case .notInstalled: nil
        }
    }

    private var hookText: LocalizedStringKey {
        switch state.hookState {
        case .notInstalled: "설치 안 됨"
        case .installed: state.status?.hookSeen == nil ? "설치됨, 아직 호출 없음" : "사용 중"
        case .managed: "관리형 설정으로 설치됨"
        }
    }
}

// MARK: - 승인

private struct AgentApprovalSection: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Section {
            Toggle(isOn: $state.config.agent.approvePermissionRequests) {
                TitleCaption("에이전트의 권한 확인을 트랙패드로", "Claude Code가 권한을 물으면 확인 창과 함께 승인 패널을 띄웁니다. 어느 쪽에서 답해도 됩니다")
            }
            StringListEditor(items: $state.config.agent.gestureApproval, placeholder: "예: Bash(npm test:*)",
                             emptyText: "비어 있으면 허용 목록으로 띄우는 호출은 없습니다",
                             monospaced: true, validate: ApprovalPattern.validate)
            Picker(selection: $state.config.agent.approvalGrantMinutes) {
                Text("끔").tag(0)
                ForEach([5, 10, 30, 60], id: \.self) { Text("\($0)분").tag($0) }
            } label: {
                TitleCaption("같은 요청 묶음 승인", "승인 패널에서 고르면 이 시간 동안 다시 묻지 않습니다")
            }
            Toggle(isOn: $state.config.agent.approveAllPending) {
                TitleCaption("쌓인 요청 한꺼번에 승인", "기다리는 요청을 한 패널에 모두 띄우고, ✓ 한 번으로 모두 허용, X 한 번으로 모두 거부합니다")
            }
            Picker(selection: $state.config.agent.autoApproveMinutes) {
                ForEach(AgentSettings.autoApproveChoices, id: \.self) { m in
                    Text(m == 0 ? String(localized: "끔") : Fmt.duration(minutes: m)).tag(m)
                }
            } label: {
                TitleCaption("자동 승인", "승인 패널의 상자를 누르거나 메뉴 막대의 '자동 승인 켜기'를 고른 뒤 ✓를 그리면, 이 시간 동안 모든 승인 요청을 묻지 않고 허용합니다. 멈추면 끝납니다")
            }
            if state.config.agent.autoApproveMinutes > 0 {
                Callout(.warning, text: "자동 승인 중에는 에이전트가 권한을 묻는 명령과 파일 편집을 사람이 보지 않고 허용합니다. 필요한 만큼만 짧게 켜세요.")
                Toggle(isOn: $state.config.agent.alwaysAskEnabled) {
                    TitleCaption("자동 승인 중에도 항상 묻기", "아래 목록에 맞는 요청은 자동 승인 중에도 승인 패널에 띄워 ✓를 받습니다")
                }
                if state.config.agent.alwaysAskEnabled {
                    StringListEditor(items: $state.config.agent.alwaysAsk, placeholder: "예: Bash(git push:*)",
                                     emptyText: "비어 있으면 자동 승인 중에 묻는 요청이 없습니다",
                                     monospaced: true, validate: AskList.validate)
                    if state.config.agent.alwaysAsk != AgentSettings.defaultAlwaysAsk {
                        Button("기본 목록으로 되돌리기") { state.config.agent.alwaysAsk = AgentSettings.defaultAlwaysAsk }
                    }
                }
            }
        } header: {
            InfoHeader("트랙패드로 승인", info: "에이전트의 권한 확인: Claude Code가 사람에게 권한을 물을 때(허용 규칙에 없는 명령, 파일 편집 등) 그 요청을 화면 가운데 승인 패널에도 띄웁니다. 트랙패드 ✓로 허용하고 X로 거부합니다. Claude Code 창에서 답해도 되고, 그러면 패널은 곧 내려갑니다. '에이전트 창에서 답하기'를 누르면 패널을 내리고 그 에이전트의 창으로 갑니다. 60초가 지나면 패널만 내립니다. Claude Code에서 이미 허용한 호출에는 뜨지 않습니다. 이 기능을 쓰려면 Claude Code 연결이 최신이어야 합니다.\n\n허용 목록: 목록에 맞는 도구 호출은 화면 가운데 승인 패널에 실제 인자와 함께 뜹니다. 트랙패드 ✓로 허용하고, X나 60초 경과로 거부합니다. 목록에 없는 호출은 에이전트의 원래 흐름을 따릅니다.\n\n패턴은 도구 이름과 인자로 적습니다. 예: Bash(npm test:*)는 npm test로 시작하는 명령, Edit(src/**)는 src 폴더 안의 파일 편집입니다. 결제나 삭제 같은 위험은 Retouch가 판별할 수 없으므로, Bash나 컴퓨터 유즈 도구를 통째로 넣을 수는 없습니다.\n\n묶음 승인: 승인 패널에서 '같은 요청은 다시 묻지 않기'를 누르고 ✓를 그리면, 정한 시간 동안 같은 에이전트의 같은 요청(같은 명령, 같은 파일)은 ✓ 없이 허용합니다. 멈추면 모두 거둡니다.\n\n쌓인 요청 한꺼번에 승인: 요청이 여럿 기다리면 한 패널에 모두 띄웁니다. ✓는 그리기 시작 1초 전부터 패널에 보이던 요청만 허용하고, 그 뒤에 들어온 요청은 패널에 남습니다.\n\n자동 승인: 승인 패널의 '자동 승인' 상자를 사람이 직접 누르고 ✓를 그리면, 정한 시간(최대 7일) 동안 모든 에이전트의 승인 요청을 묻지 않고 허용합니다. 그때 기다리던 요청도 함께 허용합니다. 기다리는 요청이 없을 때는 메뉴 막대의 '자동 승인 켜기'에서 정한 시간 안으로 고르면 화면 가운데 확인 패널이 뜨고, 패널을 보고 트랙패드에 ✓를 그리면 켜집니다. 메뉴를 누르는 것만으로는 켜지지 않습니다. 메뉴 막대 아이콘이 바뀌고, 멈추거나 메뉴에서 '자동 승인 끝내기'를 누르거나 Retouch를 다시 켜면 끝납니다. 허용한 요청은 모두 감사 기록에 남습니다.\n\n항상 묻기: 자동 승인 중에도 목록에 맞는 요청은 승인 패널에 띄워 ✓를 받습니다. Bash(git push:*)는 명령 어디에든 git push가 들어 있으면 맞고(cd x && git push, sudo git push도), Edit(…)과 Write(…)는 파일을 바꾸는 도구 모두에 맞습니다. 기본 목록은 원격에 올리기, 지우기, 관리자 권한, 키체인, 배포, 에이전트 설정과 SSH 키에 손대는 일입니다. rm처럼 지우는 명령은 지울 대상이 모두 임시 폴더(/tmp 등) 안이면 묻지 않습니다. 명령을 다르게 적으면(옵션 순서를 바꾸는 등) 놓칠 수 있습니다.\n\n이 구역을 바꾸면 트랙패드 ✓로 확인해야 적용됩니다.")
        }
    }
}

// MARK: - 알림

private struct AgentNotifySection: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Section {
            Toggle("에이전트가 사람을 기다릴 때", isOn: $state.config.agentAssist.notifyWaiting)
            Picker("계속 기다리면 다시 알리기", selection: $state.config.agentAssist.remindWaitingMinutes) {
                Text("끔").tag(0)
                ForEach([3, 5, 10, 15], id: \.self) { m in Text("\(m)분 뒤").tag(m) }
            }
            .disabled(!state.config.agentAssist.notifyWaiting)
            Toggle("에이전트가 할 일을 마쳤을 때", isOn: $state.config.agentAssist.notifyDone)
        } header: {
            InfoHeader("알림", info: "트랙패드 진동(손가락이 트랙패드에 닿아 있을 때), 커서 옆 알림, 메뉴 막대 아이콘으로 알립니다. 그 에이전트가 도는 앱(터미널 등)을 보고 있을 때는 알리지 않고, 그 앱으로 가면 메뉴 막대 표시가 사라집니다. 연결한 에이전트의 훅으로 알 수 있을 때만 알립니다.\n\n다시 알리기: 정한 시간이 지나도 그 에이전트로 가지 않았으면 한 번 더 알립니다.\n\n에이전트로 가기: 메뉴에서 기다리는 에이전트를 누르거나 '기다리는 에이전트로 가기'(기본은 A 그리기)를 쓰면 그 에이전트가 도는 앱으로 갑니다. 그 앱의 창 제목에 작업 폴더 이름이 든 창이 하나뿐이면 그 창을 맨 앞에 둡니다. 잇달아 쓰면 기다리는 다음 에이전트로 갑니다.")
        }
    }
}

// MARK: - 안전 기능

private struct AgentSafetySection: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Section {
            Toggle(isOn: $state.config.agent.safetyEnabled) {
                TitleCaption("에이전트 안전 기능", "끄려면 트랙패드에 ✓를 그려 확인합니다")
            }
            LabeledContent("멈춤 단축키") {
                KeyComboField(combo: $state.config.agent.freezeShortcut)
                    .frame(maxWidth: 300)
            }
            Toggle(isOn: Binding(get: { state.config.agent.humanFirst == .freeze },
                                 set: { state.config.agent.humanFirst = $0 ? .freeze : .off })) {
                TitleCaption("사람 우선", "에이전트가 조작하는 중에 사람이 키보드나 트랙패드를 쓰면 에이전트를 멈춥니다")
            }
            Toggle(isOn: $state.config.agent.stopProcesses) {
                TitleCaption("멈출 때 프로세스도 정지", "셸, 파일, 네트워크로 일하는 에이전트도 SIGSTOP으로 세웁니다")
            }
            Toggle(isOn: $state.config.agent.touchIDResume) {
                TitleCaption("Touch ID로 재개", "생체 인증만 받습니다. 암호로는 풀 수 없습니다")
            }
            Toggle("지켜보기 오버레이", isOn: $state.config.agent.watchOverlay)
            Stepper(value: $state.config.agent.logDays, in: 1...365) {
                LabeledContent("로그 보관 기간") { Text("\(state.config.agent.logDays)일") }
            }
        } header: {
            InfoHeader("안전 기능", info: "멈추기는 어디서든 할 수 있지만, 풀기와 승인은 트랙패드에 그린 ✓나 Touch ID로만 합니다. 메뉴, 명령줄, 마우스로 그린 획으로는 풀 수 없습니다.\n\n이 구역을 바꾸면 트랙패드 ✓로 확인해야 적용됩니다. 제스처 켜기 스위치와 1시간 일시 정지는 고전 제스처만 멈추고, 이 기능은 그대로 둡니다.")
        }
    }
}

// MARK: - 제스처

private struct AgentGestureSection: View {
    var body: some View {
        Section {
            ForEach(GestureCatalog.agent) { AgentGestureRow(info: $0) }
        } header: {
            InfoHeader("에이전트 제스처", info: "✓와 X는 재개, 승인, 거부의 유일한 손 경로라 끌 수 없습니다. ✓와 X, 물음표는 그리기 자세(넓게 벌린 두 손가락)로 그립니다.")
        }
    }
}

/// 에이전트 제스처 하나. ✓와 X는 재개와 거부의 유일한 손 경로라 끌 수 없다
struct AgentGestureRow: View {
    @Environment(AppState.self) private var state
    let info: GestureInfo

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            GestureIcon(raw: info.id.raw, tint: .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: info.name).fontWeight(.medium)
                Text(verbatim: info.how).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let note = info.note {
                    Text(verbatim: note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if info.id == GestureIDs.check || info.id == GestureIDs.cross {
                Text("항상 켜짐").font(.callout).foregroundStyle(.secondary)
            } else if info.id == GestureIDs.palm {
                Toggle(isOn: Binding(get: { state.config.agent.freezeOnPalm }, set: { state.config.agent.freezeOnPalm = $0 })) {
                    Text(verbatim: info.name)
                }
                .labelsHidden().toggleStyle(.switch)
            } else {
                Toggle(isOn: state.gestureEnabledBinding(info.id).binding) { Text(verbatim: info.name) }
                    .labelsHidden().toggleStyle(.switch)
            }
        }
    }
}

// MARK: - 앱 구분

private struct AgentAppsSection: View {
    @Environment(AppState.self) private var state
    @State private var showNot = false
    @State private var showKnown = false

    var body: some View {
        @Bindable var state = state
        Section {
            DisclosureGroup(isExpanded: $showNot) {
                StringListEditor(items: $state.config.agent.notAgents, placeholder: "번들 id", showsApps: true, allowsAppPicker: true)
            } label: {
                LabeledContent("에이전트로 보지 않을 앱") { Text("\(state.config.agent.notAgents.count)개").foregroundStyle(.secondary) }
            }
            DisclosureGroup(isExpanded: $showKnown) {
                StringListEditor(items: $state.config.agent.knownAgents, placeholder: "번들 id 또는 실행 파일 이름", showsApps: true,
                                 allowsAppPicker: true)
            } label: {
                LabeledContent("에이전트로 보는 앱") { Text("\(state.config.agent.knownAgents.count)개").foregroundStyle(.secondary) }
            }
        } header: {
            InfoHeader("앱 구분", info: "에이전트로 보지 않을 앱: Keyboard Maestro 같은 자동화 앱입니다. 사람 우선과 울타리에서만 빠지고, 멈춤에는 예외가 없습니다.\n\n에이전트로 보는 앱: 이 앱이 합성 입력을 보내면 에이전트로 봅니다. 훅과 MCP로 연결한 프로세스는 저절로 더해집니다.")
        }
    }
}

// MARK: - 안내

private struct AgentAboutSection: View {
    @State private var shown = false

    var body: some View {
        Section {
            DisclosureGroup("Retouch가 하는 일과 한계", isExpanded: $shown) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Retouch는 실수하거나 화면을 잘못 읽은 에이전트를 사람이 즉시 세우는 안전장치입니다. 같은 사용자 계정에서 셸을 쥔 채 작정하고 우회하는 프로그램을 가두는 보안 경계는 아닙니다. 에이전트를 믿을 수 없다면 다른 macOS 사용자, VM, 샌드박스에서 돌리세요.")
                    Text("브라우저 확장형 에이전트(페이지 안에서 DOM 이벤트로 조작), 원격 VM에서 도는 에이전트, 접근성 API(AXPress 등)로 직접 조작하는 에이전트는 OS 입력 경로를 거치지 않으므로 입력 차단으로 멈출 수 없습니다. 그 프로세스를 확인할 수 있으면 SIGSTOP으로 세우고, 호스트 훅이 있으면 그쪽으로 멈추며, 둘 다 안 되면 멈출 수 없습니다.")
                    Text("Universal Control이나 화면 공유로 원격 조작하는 사람의 입력도 합성 입력으로 보여 멈춤 중에는 막힙니다. 어느 프로세스든 보안 입력을 켜 두면 그동안 이벤트 탭은 키보드 이벤트를 받지 못합니다(마우스는 받습니다). Retouch는 이를 알아채고, 그동안은 에이전트 프로세스 정지로 멈춤을 유지합니다.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, 6)
            }
        }
    }
}

/// 제스처 승인 허용 목록의 패턴 검사. 도구를 통째로 넣는 것은 막는다
enum ApprovalPattern {
    static func validate(_ p: String) -> String? {
        guard let open = p.firstIndex(of: "("), p.hasSuffix(")") else {
            return String(localized: "도구 이름과 인자 패턴을 함께 쓰세요. 예: Bash(npm test:*). 도구를 통째로 넣을 수는 없습니다")
        }
        let name = p[..<open].trimmingCharacters(in: .whitespaces)
        let args = String(p[p.index(after: open)..<p.index(before: p.endIndex)])
        if name.isEmpty { return String(localized: "도구 이름이 없습니다") }
        if name.contains("*") || name.contains("?") { return String(localized: "도구 이름에는 와일드카드를 쓸 수 없습니다") }
        let lower = name.lowercased()
        if lower == "computer" || lower.contains("computer-use") || lower.contains("computer_use") || lower.contains("computeruse") {
            return String(localized: "컴퓨터 유즈 도구는 무엇이든 할 수 있어 제스처 승인에 넣을 수 없습니다")
        }
        let meaningful = args.filter { !"*:/ .\t".contains($0) }
        if meaningful.isEmpty {
            return String(localized: "이 패턴은 모든 호출에 맞습니다. 범위를 좁히세요. 예: Bash(npm test:*), Edit(src/**)")
        }
        return nil
    }
}
