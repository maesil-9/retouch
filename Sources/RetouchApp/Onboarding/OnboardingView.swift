import GestureEngine
import RetouchConfig
import RetouchIPC
import SwiftUI

/// 첫 실행 안내: 손쉬운 사용 허용, 로그인할 때 열기, 트랙패드 설정 점검, 연습해 보기.
/// 권한은 허용될 때까지 상태를 살펴 저절로 다음 단계로 넘어간다.
struct OnboardingView: View {
    static let doneKey = "onboardingDone"

    @Environment(AppState.self) private var state
    @State private var step = 0
    @State private var conflictsToken = 0
    @State private var practiceStart = Date()
    @State private var practiceHit: RecentGesture?

    private let titles = [
        String(localized: "손쉬운 사용 허용"),
        String(localized: "로그인할 때 열기"),
        String(localized: "트랙패드 설정 점검"),
        String(localized: "연습해 보기"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                if step == 0 && (!JitouchDetector.installedPaths.isEmpty || JitouchDetector.isRunning) {
                    JitouchCallout()
                }
                Text(titles[step]).font(.title2.bold())
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch step {
                        case 0: permissionStep
                        case 1: loginStep
                        case 2: conflictStep
                        default: practiceStep
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
                HStack {
                    Button("나중에") { finish() }
                    Spacer()
                    if step > 0 {
                        Button("이전") { step -= 1 }
                    }
                    if step < titles.count - 1 {
                        Button("다음") { step += 1 }
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("완료") { finish() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 560, minHeight: 420)
        .task(id: step) { await watch(step) }
    }

    // MARK: 왼쪽 단계 목록

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "hand.tap.fill").font(.title2).foregroundStyle(Color.accentColor)
                Text("시작하기").font(.title3.bold())
            }
            .padding(.bottom, 12)
            ForEach(titles.indices, id: \.self) { i in
                Button {
                    step = i
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: stepDone(i) ? "checkmark.circle.fill" : (i == step ? "circle.inset.filled" : "circle"))
                            .foregroundStyle(stepDone(i) ? Color.green : (i == step ? Color.accentColor : Color.secondary))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(titles[i]).fontWeight(i == step ? .semibold : .regular)
                            Text(stepStatus(i)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .background(i == step ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(16)
        .frame(width: 220)
        .background(Color.secondary.opacity(0.06))
    }

    private func stepDone(_ i: Int) -> Bool {
        switch i {
        case 0: state.axTrusted
        case 1: state.openAtLogin
        case 2: currentConflicts.isEmpty
        default: practiceHit != nil
        }
    }

    private func stepStatus(_ i: Int) -> String {
        switch i {
        case 0: return state.axTrusted ? String(localized: "허용됨") : String(localized: "필요")
        case 1: return state.openAtLogin ? String(localized: "켜짐") : String(localized: "꺼짐")
        case 2:
            let n = currentConflicts.count
            return n == 0 ? String(localized: "겹침 없음") : String(localized: "\(n)개 겹침")
        default: return practiceHit != nil ? String(localized: "성공") : String(localized: "시작")
        }
    }

    // MARK: 1. 손쉬운 사용

    @ViewBuilder private var permissionStep: some View {
        Text("Retouch가 제스처를 단축키와 클릭으로 바꿔 보내고, 제스처에 쓰인 탭이 클릭으로 새어 나가지 않게 막으려면 손쉬운 사용 권한이 필요합니다. 필요한 권한은 이것 하나입니다.")
            .fixedSize(horizontal: false, vertical: true)
        if state.axTrusted {
            Callout(.success, title: "허용됨", text: "메뉴 막대 앱과 코어가 같은 권한 항목을 씁니다. 다음 단계로 넘어갑니다.")
        } else {
            HStack {
                Button("허용하기…") { AXHelper.prompt() }
                    .buttonStyle(.borderedProminent)
                Button("시스템 설정 열기") { SystemLinks.accessibility() }
            }
            Footnote("시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서 Retouch를 켜세요. 켜면 저절로 다음 단계로 넘어갑니다.")
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("허용을 기다리는 중").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: 2. 로그인할 때 열기

    @ViewBuilder private var loginStep: some View {
        Text("제스처는 화면 없는 코어가 처리합니다. 코어는 로그인할 때 뜨고, 죽으면 바로 다시 뜹니다. 코어가 도는 동안 메뉴 막대에 아이콘이 보이고, 거기서 끄거나 설정을 열 수 있습니다.")
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("제스처 코어") {
                StatusDot(ok: state.coreAgent == .enabled, text: state.coreAgent.text, warn: state.coreAgent == .requiresApproval)
            }
            LabeledContent("코어 연결") {
                StatusDot(ok: state.coreReachable, text: state.coreReachable ? String(localized: "연결됨") : String(localized: "연결 안 됨"), warn: true)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        if !state.openAtLogin {
            Button("로그인할 때 열기 켜기") { state.setOpenAtLogin(true) }
                .buttonStyle(.borderedProminent)
        }
        if state.coreAgent == .requiresApproval {
            Callout(.warning, title: "시스템 설정에서 허용해야 합니다") {
                Text("시스템 설정 > 일반 > 로그인 항목에서 Retouch를 켜세요.")
                Button("로그인 항목 설정 열기…") { LoginItems.openSystemSettings() }
            }
        }
        if let e = state.loginError {
            Text(e).font(.callout).foregroundStyle(.red)
        }
    }

    // MARK: 3. 트랙패드 설정 점검

    private var currentConflicts: [Conflict] {
        _ = conflictsToken
        return SystemPrefs.conflicts(state.config)
    }

    @ViewBuilder private var conflictStep: some View {
        Text("macOS 기본 트랙패드 제스처와 겹치는 곳을 찾습니다. 설정은 읽기만 하고 바꾸지 않습니다.")
            .fixedSize(horizontal: false, vertical: true)
        let conflicts = currentConflicts
        if conflicts.isEmpty {
            Callout(.success, title: "겹치는 설정이 없습니다")
        }
        ForEach(conflicts) { c in
            Callout(.warning, title: "\(GestureCatalog.info(c.gesture)?.name ?? c.gesture.raw) ↔︎ \(c.system)", text: c.advice)
        }
        if SystemPrefs.tapToClick {
            Footnote("탭하여 클릭하기가 켜져 있습니다. 괜찮습니다. 제스처로 인식한 탭의 클릭은 Retouch가 버립니다.")
        }
        HStack {
            Button("트랙패드 설정 열기") { SystemLinks.trackpad() }
            Button("다시 점검") {
                TrackpadPrefs.synchronize()
                conflictsToken += 1
            }
        }
    }

    // MARK: 4. 연습해 보기

    private var nextTabName: String { GestureCatalog.info(GestureIDs.oneFixTapRight)?.name ?? "다음 탭" }

    @ViewBuilder private var practiceStep: some View {
        HStack(alignment: .center, spacing: 20) {
            NextTabIllustration()
                .frame(width: 180, height: 120)
            VStack(alignment: .leading, spacing: 8) {
                Text("다음 탭").font(.headline)
                Text("한 손가락을 트랙패드에 올려 둔 채, 그 오른쪽을 다른 손가락으로 가볍게 탭하세요.")
                    .fixedSize(horizontal: false, vertical: true)
                Footnote("Safari나 Finder처럼 탭이 있는 앱에서 다음 탭으로 넘어갑니다. 올려 둔 손가락을 그대로 두면 계속 탭해서 여러 탭을 넘길 수 있습니다.")
            }
        }
        if let hit = practiceHit {
            Callout(.success, title: "잘 됐습니다", text: "\(hit.name)\(hit.app.map { " (\($0))" } ?? "")를 인식했습니다. 왼쪽을 탭하면 이전 탭입니다.")
        } else if !state.coreReachable {
            Callout(.warning, title: "코어가 실행 중이 아닙니다", text: "이전 단계에서 로그인할 때 열기를 켜면 코어가 뜹니다.")
        } else if !state.axTrusted {
            Callout(.warning, title: "손쉬운 사용 권한이 필요합니다", text: "권한이 없으면 인식은 해도 동작을 보내지 못합니다.")
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("다음 탭을 기다리는 중").foregroundStyle(.secondary)
            }
        }
        if let r = state.status?.recent, practiceHit == nil, r.at > practiceStart {
            Footnote("방금 인식: \(r.name). 다음 탭을 해 보세요.")
        }
    }

    // MARK: 상태 살피기

    private func watch(_ step: Int) async {
        switch step {
        case 0:
            let wasTrusted = AXHelper.isTrusted
            state.axTrusted = wasTrusted
            guard !wasTrusted else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                state.axTrusted = AXHelper.isTrusted
                if state.axTrusted {
                    try? await Task.sleep(for: .milliseconds(700))
                    if !Task.isCancelled && self.step == 0 { self.step = 1 }
                    return
                }
            }
        case 1:
            while !Task.isCancelled {
                state.refreshLoginItems()
                await state.pollOnce()
                try? await Task.sleep(for: .seconds(1))
            }
        case 3:
            practiceStart = Date()
            while !Task.isCancelled && practiceHit == nil {
                await state.pollOnce()
                if let r = state.status?.recent, r.at > practiceStart, r.name == nextTabName {
                    practiceHit = r
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        default:
            return
        }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        WindowManager.shared.close(.onboarding)
    }
}

/// 다음 탭 손동작 그림: 왼쪽은 올려 둔 손가락, 오른쪽은 탭
struct NextTabIllustration: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.secondary.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.secondary.opacity(0.35)))
            HStack(spacing: 34) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 30, height: 30)
                    .overlay(Text("고정").font(.system(size: 9)).foregroundStyle(.white))
                ZStack {
                    Circle()
                        .stroke(Color.accentColor.opacity(pulse ? 0 : 0.6), lineWidth: 2)
                        .frame(width: pulse ? 52 : 30, height: pulse ? 52 : 30)
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .background(Circle().fill(Color.accentColor.opacity(0.2)))
                        .frame(width: 30, height: 30)
                        .overlay(Text("탭").font(.system(size: 9)))
                }
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.0).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}
