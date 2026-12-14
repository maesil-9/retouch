import Foundation
import GestureEngine

/// macOS 트랙패드 설정을 읽어 겹치는 제스처를 찾는다. 읽기만 하고 바꾸지 않는다.
public struct Conflict: Sendable, Identifiable, Equatable {
    public var id: String { gesture.raw + system }
    public var gesture: GestureID
    public var system: String
    public var advice: String
}

public enum SystemPrefs {
    static let domains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]

    public static func int(_ key: String) -> Int? {
        for d in domains {
            if let v = CFPreferencesCopyValue(key as CFString, d as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Int {
                return v
            }
        }
        return nil
    }

    public static var tapToClick: Bool { int("Clicking") == 1 }
    /// 2면 찾아보기 및 데이터 탐지기
    public static var threeFingerTap: Int { int("TrackpadThreeFingerTapGesture") ?? 0 }
    public static var threeFingerVerticalSwipe: Int { int("TrackpadThreeFingerVertSwipeGesture") ?? 0 }
    public static var threeFingerHorizontalSwipe: Int { int("TrackpadThreeFingerHorizSwipeGesture") ?? 0 }
    public static var threeFingerDrag: Bool { int("TrackpadThreeFingerDrag") == 1 }
    public static var smartZoom: Bool { int("TrackpadTwoFingerDoubleTapGesture") == 1 }

    public static var threeFingerDragAccessibility: Bool {
        let v = CFPreferencesCopyValue("TrackpadThreeFingerDrag" as CFString, "com.apple.AppleMultitouchTrackpad" as CFString,
                                       kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Int
        return v == 1 || threeFingerDrag
    }

    public static func conflicts(_ config: RetouchConfiguration) -> [Conflict] {
        var out: [Conflict] = []
        func on(_ g: GestureID) -> Bool { config.enabled && config.devices.trackpad && config.isEnabled(g) }
        if on(GestureIDs.threeFingerTap) && threeFingerTap == 2 {
            out.append(Conflict(gesture: GestureIDs.threeFingerTap, system: String(localized: "찾아보기 및 데이터 탐지기: 세 손가락으로 탭"),
                                advice: String(localized: "시스템 설정 > 트랙패드 > 찾아보기 및 데이터 탐지기를 '강제 클릭'으로 바꾸세요")))
        }
        if (on(GestureIDs.indexFixSlide2Up) || on(GestureIDs.indexFixSlide2Down)) && threeFingerVerticalSwipe == 2 {
            out.append(Conflict(gesture: GestureIDs.indexFixSlide2Up, system: String(localized: "세 손가락 쓸어올리기 (Mission Control)"),
                                advice: String(localized: "검지를 올린 채 두 손가락으로 위로 밀면 Mission Control이 열립니다. 시스템 설정 > 트랙패드 > 추가 제스처에서 네 손가락으로 바꾸세요")))
        }
        if (on(GestureIDs.indexFixMiddleSlideDown) || on(GestureIDs.threeHold)) && threeFingerDragAccessibility {
            out.append(Conflict(gesture: GestureIDs.indexFixMiddleSlideDown, system: String(localized: "손쉬운 사용의 세 손가락 드래그"),
                                advice: String(localized: "세 손가락 드래그를 쓰면 창 이동과 '이거'가 잘 인식되지 않습니다")))
        }
        return out
    }
}
