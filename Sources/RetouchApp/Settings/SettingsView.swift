import GestureEngine
import RetouchConfig
import SwiftUI

/// 설정 창. macOS 시스템 설정처럼 왼쪽에 목록, 오른쪽에 묶음 양식.
struct SettingsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<SettingsPane?>(get: { state.settingsPane }, set: { if let p = $0 { state.settingsPane = p } })) {
                ForEach(SettingsPane.allCases) { pane in
                    Label {
                        Text(pane.title)
                    } icon: {
                        Image(systemName: pane.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(pane.tint.gradient, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .tag(pane)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            VStack(spacing: 0) {
                SettingsBanners()
                paneView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle(state.settingsPane.title)
        }
        .frame(minWidth: 680, minHeight: 460)
        .task {
            state.refreshLoginItems()
            await state.pollOnce(refreshIntegration: true)
        }
    }

    @ViewBuilder private var paneView: some View {
        switch state.settingsPane {
        case .general: GeneralPane()
        case .trackpad: GestureListPane(family: .trackpad)
        case .magicMouse: GestureListPane(family: .magicMouse)
        case .characters: CharactersPane()
        case .agent: AgentPane()
        case .apps: AppsPane()
        case .advanced: AdvancedPane()
        }
    }
}

/// 모든 화면 위쪽에 보이는 알림: 코어 연결, 확인 대기 중인 안전 설정 변경, 일회성 알림
struct SettingsBanners: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 8) {
            if state.didFirstPoll && !state.coreReachable {
                Callout(.warning, title: "코어가 실행 중이 아닙니다") {
                    Text("설정은 저장되지만, 코어가 떠야 제스처와 멈춤이 동작합니다.")
                    HStack {
                        if state.coreAgent == .requiresApproval {
                            Button("로그인 항목 설정 열기…") { LoginItems.openSystemSettings() }
                        } else if state.coreAgent == .enabled {
                            Text("등록되어 있습니다. 다시 뜨는 중일 수 있습니다.").font(.callout).foregroundStyle(.secondary)
                            Button("다시 확인") { Task { await state.pollOnce() } }
                        } else {
                            Button("코어 시작") { state.startCore() }
                        }
                        if let e = state.loginError { Text(e).font(.caption).foregroundStyle(.red) }
                    }
                }
            }
            if let changes = state.status?.pendingSafetyChanges, !changes.isEmpty {
                SafetyPendingCallout(changes: changes)
            }
            if let n = state.notice {
                Callout(.info, text: n)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, hasAny ? 12 : 0)
    }

    private var hasAny: Bool {
        (state.didFirstPoll && !state.coreReachable) || !(state.status?.pendingSafetyChanges.isEmpty ?? true) || state.notice != nil
    }
}

/// 사람의 ✓ 확인을 기다리는 안전 설정 변경
struct SafetyPendingCallout: View {
    let changes: [String]

    var body: some View {
        Callout(.warning, title: "에이전트 설정 변경은 트랙패드에 ✓를 그려 확인해야 적용됩니다") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(changes, id: \.self) { c in
                    Text("• \(c)").font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
            }
            Text("확인 패널이 화면 가운데에 뜹니다. 그리기 자세로 ✓를 그리면 적용되고, 그 전까지는 이전 설정이 유지됩니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

extension GestureFamily {
    var title: String {
        switch self {
        case .trackpad: String(localized: "트랙패드")
        case .magicMouse: "Magic Mouse"
        case .character: String(localized: "문자 인식")
        case .agent: String(localized: "에이전트")
        }
    }

    var tint: Color {
        switch self {
        case .trackpad: .blue
        case .magicMouse: .indigo
        case .character: .purple
        case .agent: .red
        }
    }

    var gestures: [GestureInfo] {
        switch self {
        case .trackpad: GestureCatalog.trackpad
        case .magicMouse: GestureCatalog.magicMouse
        case .character: GestureCatalog.characters
        case .agent: GestureCatalog.agent
        }
    }

    static let classic: [GestureFamily] = [.trackpad, .magicMouse, .character]
}
