import Foundation
import GestureEngine
import RetouchConfig
import Testing

struct ConfigDecodeTests {
    @Test func emptyObjectGivesDefaults() throws {
        let c = try RetouchConfiguration.decode(Data("{}".utf8))
        #expect(c == RetouchConfiguration())
        #expect(c.agent.gestureApproval.isEmpty)
        #expect(c.agent.safetyEnabled)
    }

    @Test func partialUserFileKeepsOtherDefaults() throws {
        let json = #"{"sensitivity": 1.4, "agent": {"logDays": 7}, "drawing": {"minScore": 0.85}}"#
        let c = try RetouchConfiguration.decode(Data(json.utf8))
        #expect(c.sensitivity == 1.4)
        #expect(c.agent.logDays == 7)
        #expect(c.agent.freezeOnPalm == true)
        #expect(c.drawing.minScore == 0.85)
        #expect(c.drawing.minMargin == DrawingSettings().minMargin)
    }

    @Test("승인 묶음과 자동 승인은 기본으로 꺼져 있고, 바꾸면 ✓ 확인이 필요한 안전 설정이다")
    func approvalShortcutsAreSafetySettings() throws {
        let c = try RetouchConfiguration.decode(Data(#"{"agent":{"approvalGrantMinutes":5}}"#.utf8))
        #expect(!c.agent.approveAllPending && c.agent.autoApproveMinutes == 0)
        var changed = c
        changed.agent.autoApproveMinutes = 1440
        #expect(!changed.safetyChanges(from: c.safetySnapshot).isEmpty)
        #expect(changed.applyingConfirmed(c.safetySnapshot).agent.autoApproveMinutes == 0)
        changed = c
        changed.agent.approveAllPending = true
        #expect(!changed.safetyChanges(from: c.safetySnapshot).isEmpty)
        // 자동 승인은 7일까지 고를 수 있다
        #expect(AgentSettings.autoApproveChoices.max() == 7 * 1440)
    }

    @Test("항상 묻기는 기본으로 켜져 있고 목록이 차 있으며, 끄거나 줄이려면 ✓ 확인이 필요하다")
    func alwaysAskDefaultsAndNeedsConfirmation() throws {
        let c = try RetouchConfiguration.decode(Data(#"{"agent":{"autoApproveMinutes":60}}"#.utf8))
        #expect(c.agent.alwaysAskEnabled && c.agent.alwaysAsk == AgentSettings.defaultAlwaysAsk)
        #expect(c.agent.alwaysAsk.contains("Bash(git push:*)"))
        var changed = c
        changed.agent.alwaysAskEnabled = false
        #expect(!changed.safetyChanges(from: c.safetySnapshot).isEmpty)
        changed = c
        changed.agent.alwaysAsk = []
        #expect(!changed.safetyChanges(from: c.safetySnapshot).isEmpty)
        #expect(changed.applyingConfirmed(c.safetySnapshot).agent.alwaysAsk == AgentSettings.defaultAlwaysAsk)
        // 사람이 비운 목록은 비운 채로 남는다
        let empty = try RetouchConfiguration.decode(Data(#"{"agent":{"alwaysAsk":[]}}"#.utf8))
        #expect(empty.agent.alwaysAsk.isEmpty)
    }

    @Test("✓ 기준은 일반 기준을 따라 올라가지만 0.82, 첫 팔이 짧은 ✓는 0.88 밑으로 내려가지 않는다")
    func checkThresholdsFollowMinScore() {
        var d = DrawingSettings()
        #expect(d.checkMinScore == 0.82 && d.shortArmCheckMinScore == 0.88)
        d.minScore = 0.65
        #expect(d.checkMinScore == 0.82 && d.shortArmCheckMinScore == 0.88)
        d.minScore = 0.9
        #expect(d.checkMinScore == 0.9 && d.shortArmCheckMinScore == 0.9)
    }

    @Test func partialAdvancedParams() throws {
        let c = try RetouchConfiguration.decode(Data(#"{"advanced": {"params": {"tapMax": 0.2}}}"#.utf8))
        #expect(c.advanced.params?.tapMax == 0.2)
        #expect(c.advanced.params?.fixStill == Params().fixStill)
    }

    @Test func roundTrip() throws {
        var c = RetouchConfiguration()
        c.gestures["trackpad.threeFingerTap"] = GestureSetting(enabled: false, action: nil)
        c.apps["com.apple.Safari"] = AppSetting(disabled: ["trackpad.oneFix.tapLeft"], overrides: [:])
        let again = try RetouchConfiguration.decode(c.encoded())
        #expect(again == c)
    }

    @Test func rejectsNonObjectAndNewerVersion() {
        #expect(throws: (any Error).self) { try RetouchConfiguration.decode(Data("[]".utf8)) }
        #expect(throws: (any Error).self) { try RetouchConfiguration.decode(Data(#"{"version": 99}"#.utf8)) }
    }
}

struct ConfigResolutionTests {
    @Test func catalogDefaults() {
        let c = RetouchConfiguration()
        #expect(c.isEnabled(GestureIDs.oneFixTapRight))
        #expect(!c.isEnabled(GestureIDs.indexPressSlide2Down))
        #expect(c.action(for: GestureIDs.oneFixTapRight)?.semantic == .tabNext)
    }

    @Test func perAppDisableAllKeepsAgentGestures() {
        var c = RetouchConfiguration()
        c.apps["com.example.game"] = AppSetting(disabled: ["*"], overrides: [:])
        #expect(!c.isEnabled(GestureIDs.oneFixTapRight, app: "com.example.game"))
        #expect(c.isEnabled(GestureIDs.palm, app: "com.example.game"))
        #expect(c.isEnabled(GestureIDs.oneFixTapRight, app: "com.apple.Safari"))
    }

    @Test func perAppOverride() {
        var c = RetouchConfiguration()
        c.apps["com.microsoft.VSCode"] = AppSetting(disabled: [], overrides: ["trackpad.oneFix.tapRight": ActionSpec(keys: "cmd+opt+right")])
        #expect(c.action(for: GestureIDs.oneFixTapRight, app: "com.microsoft.VSCode")?.keys == "cmd+opt+right")
        #expect(c.action(for: GestureIDs.oneFixTapRight, app: nil)?.semantic == .tabNext)
    }

    @Test func masterSwitchKeepsAgentSafety() {
        var c = RetouchConfiguration()
        c.enabled = false
        let set = c.enabledGestures()
        #expect(!set.contains(GestureIDs.oneFixTapRight))
        #expect(set.contains(GestureIDs.palm))
        #expect(set.contains(GestureIDs.check))
    }

    @Test func palmOffRemovesPalmOnly() {
        var c = RetouchConfiguration()
        c.agent.freezeOnPalm = false
        let set = c.enabledGestures()
        #expect(!set.contains(GestureIDs.palm))
        #expect(set.contains(GestureIDs.check))
    }
}

/// 안전 설정은 사람이 ✓로 확인하기 전에는 적용하지 않는다
struct SafetyConfirmationTests {
    let confirmed = RetouchConfiguration().safetySnapshot

    @Test func agentSettingChangeIsHeldBack() {
        var c = RetouchConfiguration()
        c.agent.safetyEnabled = false
        c.agent.gestureApproval = ["Bash(npm test:*)"]
        #expect(!c.safetyChanges(from: confirmed).isEmpty)
        let applied = c.applyingConfirmed(confirmed)
        #expect(applied.agent.safetyEnabled)
        #expect(applied.agent.gestureApproval.isEmpty)
    }

    @Test func sensitiveActionsAreNeutralizedUntilConfirmed() {
        var c = RetouchConfiguration()
        c.gestures["char.T"] = GestureSetting(enabled: true, action: ActionSpec(appleScript: "do shell script \"rm -rf ~\""))
        c.apps["com.apple.Safari"] = AppSetting(disabled: [], overrides: ["char.B": ActionSpec(url: "https://example.com")])
        let changes = c.safetyChanges(from: confirmed)
        #expect(changes.count == 2)
        let applied = c.applyingConfirmed(confirmed)
        #expect(applied.gestures["char.T"]?.action?.isNone == true)
        #expect(applied.apps["com.apple.Safari"]?.overrides["char.B"]?.isNone == true)
        // 확인하면 그대로 쓴다
        let ok = c.applyingConfirmed(c.safetySnapshot)
        #expect(ok.gestures["char.T"]?.action?.appleScript != nil)
        #expect(c.safetyChanges(from: c.safetySnapshot).isEmpty)
    }

    @Test func ordinaryChangesNeedNoConfirmation() {
        var c = RetouchConfiguration()
        c.sensitivity = 1.6
        c.gestures["trackpad.threeFingerTap"] = GestureSetting(enabled: false, action: nil)
        c.gestures["char.C"] = GestureSetting(enabled: true, action: ActionSpec(keys: "cmd+shift+c"))
        #expect(c.safetyChanges(from: confirmed).isEmpty)
        #expect(c.applyingConfirmed(confirmed) == c)
    }

    @Test func removingConfirmedSensitiveActionIsReported() {
        var old = RetouchConfiguration()
        old.gestures["char.S"] = GestureSetting(enabled: true, action: ActionSpec(shortcut: "Save to Notes"))
        let c = RetouchConfiguration()
        #expect(c.safetyChanges(from: old.safetySnapshot).contains { $0.contains("삭제") })
    }
}

struct KeyComboTests {
    @Test func parsesAndDisplays() throws {
        let k = try #require(KeyCombo("cmd+shift+t"))
        #expect(k.modifiers == [.command, .shift])
        #expect(k.keyCode == 0x11)
        #expect(k.display == "⇧⌘T")
        #expect(KeyCombo("ctrl+tab")?.display == "⌃⇥")
        #expect(KeyCombo("ctrl+opt+cmd+period") != nil)
        #expect(KeyCombo("cmd+opt+right")?.keyCode == 124)
    }

    @Test func rejectsUnknownKeys() {
        #expect(KeyCombo("cmd+") == nil)
        #expect(KeyCombo("cmd+banana") == nil)
        #expect(KeyCombo.display("cmd+banana") == "cmd+banana")
    }
}

struct StoreTests {
    @Test func storeWritesDefaultsAndKeepsLastGoodOnError() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("retouch-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        let store = ConfigStore(url: url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        var c = store.config
        c.sensitivity = 1.3
        try store.save(c)
        try Data("{ broken".utf8).write(to: url)
        #expect(store.reload() == false)
        #expect(store.lastError != nil)
        #expect(store.config.sensitivity == 1.3)
    }
}

struct CoreLaunchTests {
    typealias R = CoreLaunch.RunRecord

    @Test func loginLaunchFollowsSetting() {
        // 새 로그인 세션: 지난 세션 기록은 상관없다
        let old = R(session: 1, quitByUser: true)
        #expect(CoreLaunch.shouldRun(record: old, session: 2, requestAge: nil, openAtLogin: true))
        #expect(!CoreLaunch.shouldRun(record: old, session: 2, requestAge: nil, openAtLogin: false))
        #expect(CoreLaunch.shouldRun(record: nil, session: 2, requestAge: nil, openAtLogin: true))
    }

    @Test func quitByUserStaysOffInSameSession() {
        // 메뉴에서 끈 뒤 명령줄 도구(훅)가 연결해 launchd가 코어를 띄워도 곧바로 끝난다
        let quit = R(session: 7, quitByUser: true)
        #expect(!CoreLaunch.shouldRun(record: quit, session: 7, requestAge: nil, openAtLogin: true))
        #expect(!CoreLaunch.shouldRun(record: quit, session: 7, requestAge: 45, openAtLogin: true))
    }

    @Test func appRequestStartsCore() {
        let quit = R(session: 7, quitByUser: true)
        #expect(CoreLaunch.shouldRun(record: quit, session: 7, requestAge: 2, openAtLogin: false))
        #expect(CoreLaunch.shouldRun(record: nil, session: 3, requestAge: 0, openAtLogin: false))
    }

    @Test func crashRestartKeepsRunning() {
        // 같은 세션에서 돌던 코어가 죽으면, 로그인할 때 열기가 꺼져 있어도 다시 뜬다
        let running = R(session: 7, quitByUser: false)
        #expect(CoreLaunch.shouldRun(record: running, session: 7, requestAge: nil, openAtLogin: false))
    }

    @Test func openAtLoginDefaultsOnAndSurvivesPartialFile() throws {
        #expect(RetouchConfiguration().openAtLogin)
        let c = try RetouchConfiguration.decode(Data(#"{"openAtLogin": false}"#.utf8))
        #expect(!c.openAtLogin)
        #expect(c.enabled)
    }

    @Test func sessionIDIsReadable() {
        #expect(CoreLaunch.currentSession > 0)
    }
}

/// 1.0.3이 남긴 설정 파일과 확인을 마친 안전 설정은 새 칸이 없어도 읽혀야 한다
struct AgentSettingsUpgradeTests {
    @Test func oldAgentObjectGetsNewDefaults() throws {
        let old = #"{"safetyEnabled":true,"freezeOnPalm":false,"freezeShortcut":"ctrl+opt+cmd+.","humanFirst":"freeze","stopProcesses":true,"touchIDResume":false,"watchOverlay":true,"logDays":30,"gestureApproval":["Bash(npm test:*)"],"notAgents":[],"knownAgents":[]}"#
        let a = try JSONDecoder().decode(AgentSettings.self, from: Data(old.utf8))
        #expect(a.approvalGrantMinutes == 10)
        #expect(a.freezeOnPalm == false)
        #expect(a.gestureApproval == ["Bash(npm test:*)"])
        #expect(try JSONDecoder().decode(AgentSettings.self, from: Data("{}".utf8)) == AgentSettings())
    }

    @Test func assistDefaultsAndRoundTrip() throws {
        let c = try RetouchConfiguration.decode(Data(#"{"agentAssist":{"askViaChannel":true}}"#.utf8))
        #expect(c.agentAssist.askViaChannel)
        #expect(c.agentAssist.notifyWaiting && c.agentAssist.notifyDone)
        // 이 설정이 없던 때의 파일도 기본값(5분)으로 읽힌다
        #expect(c.agentAssist.remindWaitingMinutes == 5)
        var d = RetouchConfiguration()
        d.agent.approvalGrantMinutes = 30
        d.agentAssist.notifyDone = false
        #expect(try RetouchConfiguration.decode(d.encoded()) == d)
    }
}
