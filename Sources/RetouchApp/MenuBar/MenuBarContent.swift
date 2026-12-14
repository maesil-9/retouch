import AppKit
import Foundation
import RetouchConfig
import RetouchIPC
import SwiftUI

/// 메뉴 막대 아이콘. 평소에는 채운 손, 일시 정지나 꺼짐은 빈 손, 멈춤은 붉은 손, 문제가 있으면 경고 표시.
struct MenuBarLabel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Image(nsImage: icon)
            .accessibilityLabel(accessibilityText)
    }

    private enum Look { case normal, hollow, frozen, problem, waiting }

    private var look: Look {
        if state.isFrozen { return .frozen }
        guard state.didFirstPoll else { return .normal }
        guard let s = state.status else { return .problem }
        if !s.axTrusted || !s.eventTapActive || s.devices.contains(where: { !$0.alive }) { return .problem }
        if s.waiting?.isEmpty == false { return .waiting }
        if !s.enabled || state.pausedUntil != nil { return .hollow }
        return .normal
    }

    private var accessibilityText: String {
        switch look {
        case .normal: "Retouch"
        case .hollow: "Retouch 일시 정지"
        case .frozen: "Retouch 에이전트 멈춤"
        case .problem: "Retouch 확인 필요"
        case .waiting: "Retouch 에이전트가 기다림"
        }
    }

    private var icon: NSImage {
        let name: String
        switch look {
        case .normal: name = "hand.tap.fill"
        case .hollow: name = "hand.tap"
        case .frozen: name = "hand.raised.fill"
        case .problem: name = "exclamationmark.triangle"
        case .waiting: name = "ellipsis.bubble.fill"
        }
        let base = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityText) ?? NSImage()
        if look == .frozen || look == .waiting {
            let conf = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [look == .frozen ? .systemRed : .systemOrange]))
            let img = base.withSymbolConfiguration(conf) ?? base
            img.isTemplate = false
            return img
        }
        let img = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)) ?? base
        img.isTemplate = true
        return img
    }
}

/// 메뉴 막대 메뉴 (.menu 형식이라 NSMenu로 그려진다)
struct MenuBarContent: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let n = state.notice {
            Text(n)
            Divider()
        }

        if state.didFirstPoll && !state.coreReachable {
            coreDownSection
            Divider()
        }

        Toggle("제스처 켜기", isOn: Binding(get: { state.isEnabled }, set: { state.setEnabled($0) }))
        if let until = state.pausedUntil {
            Button("일시 정지 풀기 (\(Fmt.time(until))까지 정지 중)") { state.resumeFromPause() }
        } else {
            Button("1시간 동안 일시 정지") { state.pauseOneHour() }
                .disabled(!state.coreReachable || !state.isEnabled)
        }
        Text(recentText)

        warnings

        Divider()
        agentSection

        Divider()
        Button("터치 시각화 열기") { WindowManager.shared.show(.visualizer) }
        Button("설정…") { WindowManager.shared.show(.settings) }
            .keyboardShortcut(",", modifiers: .command)
        Divider()
        Button("Retouch 끄기") { state.quitRetouch() }
            .keyboardShortcut("q", modifiers: .command)
        Text("에이전트 안전 기능도 함께 꺼집니다. 다시 켜려면 Retouch 앱을 여세요")
    }

    // MARK: 코어가 없을 때

    @ViewBuilder private var coreDownSection: some View {
        Text("코어가 실행 중이 아닙니다")
        switch state.coreAgent {
        case .requiresApproval:
            Text("시스템 설정 > 일반 > 로그인 항목에서 Retouch를 허용하세요")
            Button("로그인 항목 설정 열기…") { LoginItems.openSystemSettings() }
        case .enabled:
            Text("등록되어 있습니다. 다시 뜨는 중일 수 있습니다")
            Button("다시 확인") { Task { await state.pollOnce() } }
        default:
            Button("코어 시작") { state.startCore() }
        }
    }

    // MARK: 경고

    @ViewBuilder private var warnings: some View {
        if let s = state.status {
            if !s.axTrusted {
                Button("손쉬운 사용 권한이 필요합니다…") { WindowManager.shared.show(.onboarding) }
            } else if !s.eventTapActive {
                Text("이벤트 탭이 꺼져 있습니다. 코어가 다시 켜는 중입니다")
            }
            ForEach(s.devices.filter { !$0.alive }) { d in
                Text("응답 없는 장치: \(d.name)")
            }
            if s.secureInput {
                Text("보안 입력이 켜져 있어 키보드를 볼 수 없습니다")
            }
            if s.configError != nil || state.configFileError != nil {
                Button("설정 파일 오류 보기…") { WindowManager.shared.showSettings(.advanced) }
            }
            if s.recording != nil {
                Button("녹화 중… (터치 시각화)") { WindowManager.shared.show(.visualizer) }
            }
        } else if state.configFileError != nil {
            Button("설정 파일 오류 보기…") { WindowManager.shared.showSettings(.advanced) }
        }
    }

    private var recentText: String {
        guard let r = state.status?.recent else { return "최근 인식: 없음" }
        if let app = r.app, !app.isEmpty { return "최근 인식: \(r.name) (\(app))" }
        return "최근 인식: \(r.name)"
    }

    // MARK: 에이전트

    @ViewBuilder private var agentSection: some View {
        Section("에이전트") {
            ForEach(state.status?.waiting ?? []) { w in
                Text("\(w.name): \(w.kind == .waiting ? "사람을 기다림" : "할 일을 마침") (\(Fmt.relative(w.since)))")
            }
            if let s = state.claudeConnectedSummary {
                Text("Claude Code: \(s)")
            } else {
                Button("Claude Code에 연결…") { WindowManager.shared.showSettings(.agent) }
            }
            if let s = state.status {
                Text("MCP 클라이언트 \(s.mcpClients.count)개 연결")
                if s.control == .human && !s.freeze.frozen {
                    Text("사람 우선: 지금은 사람이 조작 중")
                }
            }

            if state.isFrozen {
                Text(frozenText)
                if state.config.agent.touchIDResume {
                    Button("계속 (Touch ID)") { state.resumeWithTouchID() }
                        .disabled(!state.coreReachable)
                }
                Text("트랙패드에 ✓를 그려도 다시 움직입니다")
            } else {
                Button(freezeTitle) { state.freezeAgents() }
            }

            ForEach(Array((state.status?.grants ?? []).enumerated()), id: \.offset) { _, g in
                Text("묶음 승인: \(g.what) (\(Fmt.time(g.until))까지)")
            }
            if let p = state.status?.pendingApproval {
                Text("승인 대기: \(p.tool) · \(p.agent)")
                Text("트랙패드에 ✓를 그리면 허용, ✗는 거부 (\(Fmt.relative(p.expires)) 만료)")
            }

            if let changes = state.status?.pendingSafetyChanges, !changes.isEmpty {
                Button("확인을 기다리는 설정 변경 \(changes.count)개…") { WindowManager.shared.showSettings(.agent) }
            }
        }
    }

    private var freezeTitle: String {
        var ways: [String] = []
        if state.config.agent.freezeOnPalm { ways.append("손바닥") }
        if KeyCombo(state.config.agent.freezeShortcut) != nil { ways.append(KeyCombo.display(state.config.agent.freezeShortcut)) }
        return ways.isEmpty ? "에이전트 멈추기" : "에이전트 멈추기 (\(ways.joined(separator: ", ")))"
    }

    private var frozenText: String {
        guard let f = state.status?.freeze else { return "에이전트 멈춤 중" }
        var t = "에이전트 멈춤 중"
        if let since = f.since { t += " · \(Fmt.time(since))부터" }
        if !f.stoppedPIDs.isEmpty { t += " · 프로세스 \(f.stoppedPIDs.count)개 정지" }
        return t
    }
}
