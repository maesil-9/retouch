/// 의미 동작. 실행할 때 맨 앞 앱에 맞는 키로 번역한다 (ActionKit).
public enum Semantic: String, Codable, Sendable, CaseIterable {
    case tabNext = "tab.next"
    case tabPrevious = "tab.previous"
    case tabClose = "tab.close"
    case tabReopen = "tab.reopen"
    case tabNew = "tab.new"
    case tabSelectUnderCursor = "tab.selectUnderCursor"
    case linkOpenInNewTab = "link.openInNewTab"
    case pageReload = "page.reload"
    case appQuit = "app.quit"
    case windowMinimize = "window.minimize"
    case windowZoom = "window.zoom"
    case windowMoveResize = "window.moveResize"
    case windowMaximize = "window.maximize"
    case windowRestore = "window.restore"
    case windowLeftHalf = "window.leftHalf"
    case windowRightHalf = "window.rightHalf"
    case desktopShow = "desktop.show"
    case missionControl = "missionControl"
    case spaceLeft = "space.left"
    case spaceRight = "space.right"
    case editCopy = "edit.copy"
    case editPaste = "edit.paste"
    case fileNew = "file.new"
    case fileOpen = "file.open"
    case fileSave = "file.save"
    case launchBrowser = "app.launchBrowser"
    case launchFinder = "app.launchFinder"
    case agentFreeze = "agent.freeze"
    case agentResume = "agent.resume"
    case agentDeny = "agent.deny"
    case agentPoint = "agent.point"
    case agentAsk = "agent.ask"
    case agentWatch = "agent.watch"
    case agentFence = "agent.fence"
    case focusWaitingAgent = "focus.waitingAgent"
    case none = "none"

    public var name: String {
        switch self {
        case .tabNext: String(localized: "다음 탭")
        case .tabPrevious: String(localized: "이전 탭")
        case .tabClose: String(localized: "탭 닫기")
        case .tabReopen: String(localized: "닫은 탭 다시 열기")
        case .tabNew: String(localized: "새 탭")
        case .tabSelectUnderCursor: String(localized: "커서 위 탭 선택")
        case .linkOpenInNewTab: String(localized: "링크를 새 탭에서 열기 (⌘-클릭)")
        case .pageReload: String(localized: "새로고침")
        case .appQuit: String(localized: "앱 종료")
        case .windowMinimize: String(localized: "최소화")
        case .windowZoom: String(localized: "확대")
        case .windowMoveResize: String(localized: "창 이동과 크기 조절")
        case .windowMaximize: String(localized: "최대화")
        case .windowRestore: String(localized: "최대화 해제")
        case .windowLeftHalf: String(localized: "왼쪽 절반으로")
        case .windowRightHalf: String(localized: "오른쪽 절반으로")
        case .desktopShow: String(localized: "데스크톱 보기")
        case .missionControl: "Mission Control"
        case .spaceLeft: String(localized: "왼쪽 스페이스로")
        case .spaceRight: String(localized: "오른쪽 스페이스로")
        case .editCopy: String(localized: "복사")
        case .editPaste: String(localized: "붙여넣기")
        case .fileNew: String(localized: "새로 만들기")
        case .fileOpen: String(localized: "열기")
        case .fileSave: String(localized: "저장")
        case .launchBrowser: String(localized: "기본 브라우저 실행")
        case .launchFinder: String(localized: "Finder 실행")
        case .agentFreeze: String(localized: "에이전트 멈추기")
        case .agentResume: String(localized: "계속, 승인")
        case .agentDeny: String(localized: "거부")
        case .agentPoint: String(localized: "이거 (가리킨 것 보내기)")
        case .agentAsk: String(localized: "물어보기")
        case .agentWatch: String(localized: "지켜보기")
        case .agentFence: String(localized: "울타리")
        case .focusWaitingAgent: String(localized: "기다리는 에이전트로 가기")
        case .none: String(localized: "없음")
        }
    }

    /// 에이전트 안전 동작은 다른 제스처에 붙일 수 없다 (붙이면 승인 경로가 흐려진다)
    public var isAgent: Bool { rawValue.hasPrefix("agent.") }

    /// 키나 클릭으로 바꾸지 않고 코어가 직접 하는 동작. 에이전트 안전 동작과 달리 아무 제스처에나 붙일 수 있다
    public var handledByCore: Bool { isAgent || self == .focusWaitingAgent }
}
