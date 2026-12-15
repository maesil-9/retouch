import Foundation
@testable import RetouchCoreKit
import Testing

/// 에이전트가 도는 앱에서 그 에이전트의 창 고르기
struct HostWindowTests {
    @Test func picksTheOnlyWindowNamedAfterTheFolder() {
        let titles = ["retouch — claude — 120×40", "website — zsh — 80×24", "Downloads"]
        #expect(HostWindow.pick(titles, folder: "/Users/x/code/retouch", home: "/Users/x") == 0)
        #expect(HostWindow.pick(titles, folder: "/Users/x/code/website/", home: "/Users/x") == 1)
        // 두 창이 맞거나, 홈 폴더처럼 가려낼 수 없으면 고르지 않는다
        #expect(HostWindow.pick(["retouch 1", "retouch 2"], folder: "/w/retouch", home: "/Users/x") == nil)
        #expect(HostWindow.pick(["x — zsh"], folder: "/Users/x", home: "/Users/x") == nil)
        #expect(HostWindow.pick(["a"], folder: "/w/a", home: "/Users/x") == nil)
        #expect(HostWindow.pick(["other"], folder: "/w/retouch", home: "/Users/x") == nil)
    }
}
