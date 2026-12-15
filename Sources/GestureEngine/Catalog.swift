import Foundation

/// 제스처 목록. 설정 화면, 기본 설정, 엔진이 같은 열쇠를 쓰도록 여기에만 적는다.
public enum GestureFamily: String, Sendable, Codable, CaseIterable {
    case trackpad, magicMouse, character, agent
}

public struct GestureInfo: Sendable, Identifiable {
    public var id: GestureID
    public var family: GestureFamily
    public var name: String
    public var how: String
    /// 기본 의미 동작 (RetouchConfig의 Semantic 원시값). nil이면 사용자 지정
    public var defaultSemantic: String?
    public var defaultEnabled: Bool
    /// 설정 화면에 덧붙일 설명 (클릭 지연, 실험 기능 등)
    public var note: String?

    public init(_ id: GestureID, _ family: GestureFamily, _ name: String, _ how: String, _ semantic: String?,
                enabled: Bool = true, note: String? = nil) {
        self.id = id; self.family = family; self.name = name; self.how = how
        self.defaultSemantic = semantic; self.defaultEnabled = enabled; self.note = note
    }
}

public enum GestureIDs {
    // 트랙패드
    public static let oneFixTapRight: GestureID = "trackpad.oneFix.tapRight"
    public static let oneFixTapLeft: GestureID = "trackpad.oneFix.tapLeft"
    public static let threeFingerTap: GestureID = "trackpad.threeFingerTap"
    public static let indexFixSlide2Down: GestureID = "trackpad.indexFix.slide2Down"
    public static let indexFixSlide2Up: GestureID = "trackpad.indexFix.slide2Up"
    public static let indexPressSlide2Down: GestureID = "trackpad.indexPress.slide2Down"
    public static let twoFixDoubleTap: GestureID = "trackpad.twoFix.doubleTap"
    public static let fourTapLeftToRight: GestureID = "trackpad.fourTap.leftToRight"
    public static let fourTapRightToLeft: GestureID = "trackpad.fourTap.rightToLeft"
    public static let indexFixMiddleSlideDown: GestureID = "trackpad.indexFix.middleSlideDown"
    public static let fourFingerTap: GestureID = "trackpad.fourFingerTap"

    // Magic Mouse
    public static let mouseMiddleFixTapNear: GestureID = "mouse.middleFix.indexTapNear"
    public static let mouseMiddleFixTapFar: GestureID = "mouse.middleFix.indexTapFar"
    public static let mouseMiddleFixClick: GestureID = "mouse.middleFix.indexClick"
    public static let mouseThumbFixMove: GestureID = "mouse.thumbFix.move"
    public static let mouseIndexFixMiddleTap: GestureID = "mouse.indexFix.middleTap"
    public static let mouseMiddleFixSlideLeft: GestureID = "mouse.middleFix.indexSlideLeft"
    public static let mouseMiddleFixSlideRight: GestureID = "mouse.middleFix.indexSlideRight"
    public static let mouseIndexFixSlideLeft: GestureID = "mouse.indexFix.middleSlideLeft"
    public static let mouseIndexFixSlideRight: GestureID = "mouse.indexFix.middleSlideRight"
    public static let mouseTwoFingerMove: GestureID = "mouse.twoFinger.moveResize"
    public static let mouseThreeSlideUp: GestureID = "mouse.threeSlideUp"
    public static let mouseThreeSlideDown: GestureID = "mouse.threeSlideDown"
    public static let mouseTwoFixSlideLeft: GestureID = "mouse.twoFix.indexSlideLeft"
    public static let mouseTwoFixSlideRight: GestureID = "mouse.twoFix.indexSlideRight"

    // 에이전트 (원시 접촉)
    public static let palm: GestureID = "agent.palm"
    public static let threeHold: GestureID = "agent.threeHold"
    public static let fourHold: GestureID = "agent.fourHold"

    // 그리기 진행 (엔진 내부). 끝나면 문자 인식기가 char.*, stroke.*, agent.check 등으로 바꾼다
    public static let drawStroke: GestureID = "draw.stroke"

    // 문자와 획 (CharacterRecognizer의 결과)
    public static func char(_ c: Character) -> GestureID { GestureID("char.\(c)") }
    public static let strokeUp: GestureID = "stroke.up"
    public static let strokeDown: GestureID = "stroke.down"
    public static let strokeLeft: GestureID = "stroke.left"
    public static let strokeRight: GestureID = "stroke.right"
    public static let strokeSlashUp: GestureID = "stroke.slashUp"
    public static let strokeSlashDown: GestureID = "stroke.slashDown"
    public static let check: GestureID = "agent.check"
    public static let cross: GestureID = "agent.cross"
    public static let question: GestureID = "agent.question"
    public static let rect: GestureID = "agent.rect"
}

public enum GestureCatalog {
    public static let trackpad: [GestureInfo] = [
        .init(GestureIDs.oneFixTapRight, .trackpad, String(localized: "다음 탭"), String(localized: "한 손가락을 올려둔 채, 그 오른쪽을 다른 손가락으로 탭"), "tab.next"),
        .init(GestureIDs.oneFixTapLeft, .trackpad, String(localized: "이전 탭"), String(localized: "한 손가락을 올려둔 채, 그 왼쪽을 탭"), "tab.previous"),
        .init(GestureIDs.threeFingerTap, .trackpad, String(localized: "링크를 새 탭에서 열기"),
              String(localized: "커서를 링크에 두고 세 손가락으로 빠르게 탭. 또는 검지를 올린 채 중지와 약지로 탭"), "link.openInNewTab"),
        .init(GestureIDs.indexFixSlide2Down, .trackpad, String(localized: "탭 닫기"), String(localized: "검지를 올린 채 중지와 약지를 아래로 밀기"), "tab.close"),
        .init(GestureIDs.indexFixSlide2Up, .trackpad, String(localized: "닫은 탭 다시 열기"), String(localized: "검지를 올린 채 중지와 약지를 위로 밀기"), "tab.reopen",
              note: String(localized: "세 손가락 쓸어넘기기(Mission Control)가 켜져 있으면 겹칩니다. 시스템 쪽을 네 손가락으로 바꾸세요")),
        .init(GestureIDs.indexPressSlide2Down, .trackpad, String(localized: "앱 종료"), String(localized: "검지로 누른 채 중지와 약지를 아래로 밀기"), "app.quit",
              enabled: false, note: String(localized: "켜면 트랙패드 클릭이 최대 0.25초 늦게 전달됩니다")),
        .init(GestureIDs.twoFixDoubleTap, .trackpad, String(localized: "새로고침"), String(localized: "중지와 약지를 올린 채 검지로 두 번 탭"), "page.reload"),
        .init(GestureIDs.fourTapLeftToRight, .trackpad, String(localized: "최소화"), String(localized: "검지, 중지, 약지, 새끼 순서로 닿은 뒤 함께 떼기"), "window.minimize"),
        .init(GestureIDs.fourTapRightToLeft, .trackpad, String(localized: "확대"), String(localized: "새끼, 약지, 중지, 검지 순서로 닿은 뒤 함께 떼기"), "window.zoom"),
        .init(GestureIDs.indexFixMiddleSlideDown, .trackpad, String(localized: "창 이동과 크기 조절"),
              String(localized: "커서를 창 위에 두고 검지를 올린 채 중지를 아래로 밀어 시작. 중지 탭으로 이동과 크기 조절 전환, 다시 밀어 끝"), "window.moveResize"),
        .init(GestureIDs.fourFingerTap, .trackpad, String(localized: "네 손가락 탭"), String(localized: "네 손가락으로 동시에 탭"), nil),
    ]

    public static let magicMouse: [GestureInfo] = [
        .init(GestureIDs.mouseMiddleFixTapNear, .magicMouse, String(localized: "다음 탭"), String(localized: "중지를 올린 채 검지로 그 가까이를 탭"), "tab.next"),
        .init(GestureIDs.mouseMiddleFixTapFar, .magicMouse, String(localized: "이전 탭"), String(localized: "중지를 올린 채 검지로 멀리 탭"), "tab.previous"),
        .init(GestureIDs.mouseMiddleFixClick, .magicMouse, String(localized: "링크를 새 탭에서 열기"), String(localized: "중지를 올린 채 검지를 살짝 구부려 가운데를 클릭"),
              "link.openInNewTab", note: String(localized: "켜면 Magic Mouse 클릭이 최대 0.25초 늦게 전달됩니다")),
        .init(GestureIDs.mouseThumbFixMove, .magicMouse, String(localized: "빠른 탭 전환"), String(localized: "엄지를 올린 채 커서를 원하는 탭 아래로 옮긴 뒤 엄지 떼기 (Safari)"),
              "tab.selectUnderCursor", enabled: false, note: String(localized: "실험 기능")),
        .init(GestureIDs.mouseIndexFixMiddleTap, .magicMouse, String(localized: "커서 위 탭 선택"), String(localized: "검지를 올린 채 중지로 탭 (Safari)"),
              "tab.selectUnderCursor", enabled: false, note: String(localized: "실험 기능")),
        .init(GestureIDs.mouseMiddleFixSlideLeft, .magicMouse, String(localized: "탭 닫기"), String(localized: "중지를 올린 채 검지를 왼쪽으로 밀기"), "tab.close"),
        .init(GestureIDs.mouseMiddleFixSlideRight, .magicMouse, String(localized: "새로고침"), String(localized: "중지를 올린 채 검지를 오른쪽으로 밀기"), "page.reload"),
        .init(GestureIDs.mouseIndexFixSlideLeft, .magicMouse, String(localized: "최소화"), String(localized: "검지를 올린 채 중지를 왼쪽으로 밀기"), "window.minimize"),
        .init(GestureIDs.mouseIndexFixSlideRight, .magicMouse, String(localized: "확대"), String(localized: "검지를 올린 채 중지를 오른쪽으로 밀기"), "window.zoom"),
        .init(GestureIDs.mouseTwoFingerMove, .magicMouse, String(localized: "창 이동과 크기 조절"),
              String(localized: "커서를 창 위에 두고 검지와 중지를 양쪽 모서리에 올려 이동. 한 손가락을 들면 크기 조절"), "window.moveResize"),
        .init(GestureIDs.mouseThreeSlideUp, .magicMouse, String(localized: "데스크톱 보기"), String(localized: "검지, 중지, 약지로 위로 밀기"), "desktop.show"),
        .init(GestureIDs.mouseThreeSlideDown, .magicMouse, "Mission Control", String(localized: "검지, 중지, 약지로 아래로 밀기"), "missionControl"),
        .init(GestureIDs.mouseTwoFixSlideLeft, .magicMouse, String(localized: "왼쪽 스페이스로"), String(localized: "중지와 약지를 올린 채 검지를 왼쪽으로 밀고, 떼기 전에 멈추기"), "space.left"),
        .init(GestureIDs.mouseTwoFixSlideRight, .magicMouse, String(localized: "오른쪽 스페이스로"), String(localized: "중지와 약지를 올린 채 검지를 오른쪽으로 밀고, 떼기 전에 멈추기"), "space.right"),
    ]

    public static let characters: [GestureInfo] = {
        let defaults: [Character: (String, String)] = [
            "A": (String(localized: "기다리는 에이전트로 가기"), "focus.waitingAgent"),
            "B": (String(localized: "기본 브라우저 실행"), "app.launchBrowser"), "F": (String(localized: "Finder 실행"), "app.launchFinder"),
            "N": (String(localized: "새로 만들기"), "file.new"), "O": (String(localized: "열기"), "file.open"),
            "S": (String(localized: "저장"), "file.save"), "T": (String(localized: "새 탭"), "tab.new"),
        ]
        // I와 X는 따로 두지 않는다. 세로로 내려 긋는 획은 '아래로 긋기'(원본의 I와 같은 붙여넣기)이고,
        // 한 획 X는 에이전트 거부(✗)로 읽는다. 내 글씨 학습으로도 열지 않는다 (HandwritingBook.trainableIDs)
        var list: [GestureInfo] = "ABCDEFGHJKLMNOPQRSTUVWYZ".map { c in
            let d = defaults[c]
            let letter = String(c)
            return GestureInfo(GestureIDs.char(c), .character, String(localized: "문자 \(letter)"), String(localized: "그리기 자세로 \(letter) 쓰기"),
                               d?.1, enabled: d != nil)
        }
        list += [
            .init(GestureIDs.strokeUp, .character, String(localized: "위로 긋기"), String(localized: "그리기 자세로 위로 긋기"), "edit.copy"),
            .init(GestureIDs.strokeDown, .character, String(localized: "아래로 긋기"), String(localized: "그리기 자세로 아래로 긋기"), "edit.paste"),
            .init(GestureIDs.strokeSlashUp, .character, String(localized: "/ 위로"), String(localized: "왼쪽 아래에서 오른쪽 위로 긋기"), "window.maximize"),
            .init(GestureIDs.strokeSlashDown, .character, String(localized: "/ 아래로"), String(localized: "오른쪽 위에서 왼쪽 아래로 긋기"), "window.restore"),
            .init(GestureIDs.strokeLeft, .character, String(localized: "왼쪽"), String(localized: "왼쪽으로 긋기"), "window.leftHalf"),
            .init(GestureIDs.strokeRight, .character, String(localized: "오른쪽"), String(localized: "오른쪽으로 긋기"), "window.rightHalf"),
        ]
        return list
    }()

    public static let agent: [GestureInfo] = [
        .init(GestureIDs.palm, .agent, String(localized: "멈춰"), String(localized: "손바닥 전체로 트랙패드를 덮기. 내장 트랙패드는 손가락까지 편 손 전체로"), "agent.freeze"),
        .init(GestureIDs.check, .agent, String(localized: "계속, 승인"), String(localized: "그리기 자세로 체크 표시"), "agent.resume"),
        .init(GestureIDs.cross, .agent, String(localized: "거부"), String(localized: "X 그리기"), "agent.deny"),
        .init(GestureIDs.threeHold, .agent, String(localized: "이거"), String(localized: "커서를 대상 위에 두고 세 손가락으로 1.2초 누르기"), "agent.point"),
        .init(GestureIDs.question, .agent, String(localized: "물어보기"), String(localized: "물음표 그리기"), "agent.ask"),
        .init(GestureIDs.fourHold, .agent, String(localized: "지켜보기"), String(localized: "네 손가락으로 0.5초 누르기"), "agent.watch"),
        .init(GestureIDs.rect, .agent, String(localized: "울타리 (실험)"), String(localized: "커서를 창 위에 두고 사각형 그리기"), "agent.fence", enabled: false,
              note: String(localized: "실험 기능. 에이전트 입력을 그 창 안으로만 제한합니다")),
    ]

    public static let all: [GestureInfo] = trackpad + magicMouse + characters + agent

    public static func info(_ id: GestureID) -> GestureInfo? { all.first { $0.id == id } }
}
