import Foundation
import GestureEngine
import RetouchConfig
import RetouchIPC
import Testing

/// 기다리는 에이전트로 가기: 아무 제스처에나 붙일 수 있는 코어 동작이고, 기본은 문자 A
struct GoToAgentTests {
    @Test func isACoreActionThatAnyGestureMayUse() {
        let s = Semantic.focusWaitingAgent
        #expect(s.handledByCore && !s.isAgent)
        #expect(Semantic.agentFreeze.handledByCore && Semantic.tabNext.handledByCore == false)
        let a = GestureCatalog.info(GestureIDs.char("A"))
        #expect(a?.defaultSemantic == "focus.waitingAgent" && a?.defaultEnabled == true)
    }

    @Test func waitingStatusCarriesTheFolderAndStillReadsOldStatus() throws {
        let w = WaitingAgent(id: 7, name: "Claude Code", kind: .waiting, message: nil, since: Date(timeIntervalSince1970: 0), folder: "~/code/a")
        let back = try JSONDecoder().decode(WaitingAgent.self, from: JSONEncoder().encode(w))
        #expect(back.folder == "~/code/a")
        // 1.0.8 코어가 보낸 상태에는 folder가 없다
        let old = #"{"id":7,"name":"Claude Code","kind":"waiting","since":0}"#
        #expect(try JSONDecoder().decode(WaitingAgent.self, from: Data(old.utf8)).folder == nil)
    }
}
