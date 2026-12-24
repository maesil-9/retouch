import Foundation
import RetouchIPC

/// 앱과 명령줄 도구가 붙는 Mach 서비스. 같은 팀이 서명한 Retouch 실행 파일만 받는다.
final class XPCServer: NSObject, NSXPCListenerDelegate {
    private let listener = NSXPCListener(machServiceName: RetouchIPC.machServiceName)
    private weak var core: Core?

    init(core: Core) {
        self.core = core
        super.init()
        listener.delegate = self
    }

    func start() { listener.resume() }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        if let req = CodeIdentity.peerRequirement() {
            c.setCodeSigningRequirement(req)
        }
        c.exportedInterface = NSXPCInterface(with: RetouchCoreProtocol.self)
        c.exportedObject = Handler(core: core, peerPID: c.processIdentifier)
        c.resume()
        return true
    }

    final class Handler: NSObject, RetouchCoreProtocol {
        weak var core: Core?
        let peerPID: pid_t

        init(core: Core?, peerPID: pid_t) { self.core = core; self.peerPID = peerPID }

        func send(_ request: Data, reply: @escaping (Data) -> Void) {
            let respond: (IPCResponse) -> Void = { r in
                reply((try? JSONEncoder().encode(r)) ?? Data())
            }
            guard let req = try? JSONDecoder().decode(IPCRequest.self, from: request) else {
                respond(.error(String(localized: "요청을 읽지 못함")))
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, let core = self.core else { respond(.error(String(localized: "코어가 준비되지 않음"))); return }
                core.route(req, peerPID: self.peerPID, respond: respond)
            }
        }
    }
}

extension Core {
    /// 요청을 처리한다. 재개(풀기)는 Touch ID만 받는다. 명령줄과 MCP에는 풀기, 승인, 동작 실행 통로가 없다.
    func route(_ req: IPCRequest, peerPID: pid_t, respond: @escaping (IPCResponse) -> Void) {
        switch req {
        case .status: respond(.status(status()))
        case .visualizer: respond(.visualizer(visualizer()))
        case .pause(let s): pause(seconds: s); respond(.ok)
        case .setEnabled(let on): setEnabled(on); respond(.ok)
        case .freeze(let reason):
            let who = AgentProcesses.path(of: peerPID).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "?"
            freeze(reason: who == "retouch" ? "명령줄: \(reason)" : "메뉴: \(reason)")
            respond(.ok)
        case .resumeWithTouchID: resumeWithTouchID(respond)
        case .reloadConfig: reloadConfig(); respond(.ok)
        case .startRecording(let expect, let n): startRecording(expect: expect, note: n); respond(.recording(path: nil))
        case .stopRecording: respond(.recording(path: stopRecording()))
        case .hook(let h): hook(h, peerPID: peerPID) { respond(.hook($0)) }
        case .mcpHello(let name, let ppid, _): mcpHello(name: name, parentPID: ppid, peerPID: peerPID); respond(.ok)
        case .mcpGetPointedContext: respond(.pointedContext(mcpPointed(peerPID: peerPID)))
        case .mcpReportStep(_, let text, let progress): mcpStep(peerPID: peerPID, text: text, progress: progress); respond(.ok)
        case .mcpGetControlState: respond(.controlState(controlState))
        case .agentNotice(let n): agentNotice(n, peerPID: peerPID); respond(.ok)
        case .mcpWaitEvent: mcpWaitEvent(peerPID: peerPID, respond: respond)
        case .quit:
            guard isSettingsApp(peerPID) else {
                respond(.error(String(localized: "Retouch 끄기는 메뉴 막대에서만 할 수 있습니다")))
                return
            }
            requestQuit(respond)
        case .trainingBegin, .trainingStatus, .trainingRemove, .trainingEnd, .handwritingDelete:
            // 학습 중에는 그린 글자를 실행하지 않으므로 학습을 열고 이어 가는 것은 설정 앱만 한다
            guard isSettingsApp(peerPID) else {
                respond(.error(String(localized: "문자 학습은 설정 창에서만 할 수 있습니다")))
                return
            }
            respond(training(req))
        case .handwriting: respond(.handwriting(handwritingEntries()))
        case .stopAutoApprove:
            let who = AgentProcesses.path(of: peerPID).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "pid \(peerPID)"
            stopAutoApprove(by: who == "RetouchApp" ? "메뉴" : who)
            respond(.ok)
        case .startAutoApprove(let minutes):
            // 켜는 것은 확인 패널을 보고 그린 트랙패드 ✓로만 하지만, 패널을 띄우는 것도 메뉴 막대 앱에서 온 것만 받는다
            guard isSettingsApp(peerPID) else {
                respond(.error(String(localized: "자동 승인은 메뉴 막대에서만 켤 수 있습니다")))
                return
            }
            respond(offerAutoApprove(minutes: minutes))
        case .goToAgent(let pid):
            // 앱을 앞으로 가져오는 일이므로 메뉴(설정 앱)에서 온 것만 받는다
            guard isSettingsApp(peerPID) else { respond(.error(String(localized: "메뉴에서만 할 수 있습니다"))); return }
            goToAgent(pid: pid_t(pid))
            respond(.ok)
        }
    }

    private func training(_ req: IPCRequest) -> IPCResponse {
        switch req {
        case .trainingBegin(let id): trainingBegin(id)
        case .trainingStatus: .training(trainingStatus())
        case .trainingRemove(let i): trainingRemove(i)
        case .trainingEnd(let save): trainingEnd(save: save)
        case .handwritingDelete(let id): handwritingDelete(id)
        default: .error("unexpected")
        }
    }

    /// 요청을 보낸 프로세스가 Retouch 설정 앱(메뉴 막대 앱)인지
    private func isSettingsApp(_ pid: pid_t) -> Bool {
        AgentProcesses.path(of: pid).map { URL(fileURLWithPath: $0).lastPathComponent } == "RetouchApp"
    }
}
