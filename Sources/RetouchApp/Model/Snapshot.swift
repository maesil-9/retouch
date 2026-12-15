import AppKit
import RetouchConfig
import RetouchIPC
import SwiftUI

/// 개발용: `RetouchApp --snapshot 폴더`로 띄우면 창을 화면에 올리지 않고 설정, 첫 실행 안내, 터치 시각화를
/// PNG로 그린 뒤 끝난다. 메뉴 막대 아이콘도 만들지 않고, 설정은 임시 폴더의 것을 쓴다.
/// `--dark`는 어두운 모양, `--tall`은 설정 창을 길게 그려 스크롤 아래까지 담는다.
/// 언어는 `-AppleLanguages '(en)'`처럼 고른다.
@MainActor
enum Snapshot {
    static let directory: String? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }()

    static var active: Bool { directory != nil }
    private static let dark = CommandLine.arguments.contains("--dark")
    private static let tall = CommandLine.arguments.contains("--tall")

    /// AppState를 만들기 전에 불러야 한다
    static func prepareHome() {
        guard let dir = directory else { return }
        let home = URL(fileURLWithPath: dir).appendingPathComponent("home", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        RetouchPaths.overrideHome = home
    }

    static func run() {
        guard let dir = directory else { return }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let state = AppState.shared
        var jobs: [(String, NSSize, () -> AnyView)] = []
        for pane in SettingsPane.allCases {
            jobs.append(("settings-\(pane.rawValue)", NSSize(width: 820, height: tall ? 2600 : 600), {
                state.settingsPane = pane
                return AnyView(SettingsView().environment(state))
            }))
        }
        jobs.append(("onboarding", NSSize(width: 620, height: 500), { AnyView(OnboardingView().environment(state)) }))
        jobs.append(("training", NSSize(width: 560, height: 470), { AnyView(TrainingSheet(id: "agent.check", preview: demoTraining).background(Color(nsColor: .windowBackgroundColor))) }))
        jobs.append(("handwriting", NSSize(width: 620, height: 330), {
            let m = HandwritingModel()
            m.entries = ["agent.check": demoChecks.map { $0.map { [$0.x, $0.y] } }]
            return AnyView(Form { Section(String(localized: "계속, 승인")) { HandwritingRows(id: "agent.check", model: m) } }
                .formStyle(.grouped).environment(state))
        }))
        jobs.append(("visualizer", NSSize(width: 960, height: 600), { AnyView(VisualizerView().environment(state)) }))
        jobs.append(("menu", NSSize(width: 360, height: 640), {
            AnyView(VStack(alignment: .leading, spacing: 6) { MenuBarContent().environment(state) }
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        }))
        render(jobs, index: 0, to: out)
    }

    /// 학습 창 그림에 쓰는 획 (mm, y 위쪽)
    private static let demoChecks: [[SIMD2<Float>]] = [
        [SIMD2(0, 10), SIMD2(3, 5), SIMD2(6, 0), SIMD2(11, 12), SIMD2(15, 29)],
        [SIMD2(0, 9), SIMD2(5, 0), SIMD2(10, 11), SIMD2(16, 27)],
        [SIMD2(0, 12), SIMD2(2, 6), SIMD2(5, 1), SIMD2(7, 0), SIMD2(12, 13), SIMD2(17, 26)],
    ]

    private static var demoTraining: TrainingStatus {
        func raw(_ p: [SIMD2<Float>]) -> [[Float]] { p.map { [$0.x, $0.y] } }
        var samples = demoChecks.enumerated().map { k, p in
            TrainingSampleInfo(points: raw(p), problem: nil, beforeID: "agent.check", beforeScore: [0.74, 0.79, 0.91][k],
                               beforeAccepted: k == 2)
        }
        samples.append(TrainingSampleInfo(points: raw([SIMD2(0, 0), SIMD2(10, 10.5), SIMD2(20, 21)]), problem: .straightLine,
                                          beforeID: "stroke.slashUp", beforeScore: 0.97, beforeAccepted: true))
        samples.append(TrainingSampleInfo(points: raw([SIMD2(0, 20), SIMD2(10, 0), SIMD2(20, 20)]), problem: .tooClose(id: "char.V", score: 0.93),
                                          beforeID: "char.V", beforeScore: 0.93, beforeAccepted: true))
        return TrainingStatus(id: "agent.check", samples: samples, saved: 0, paused: nil)
    }

    private static func render(_ jobs: [(String, NSSize, () -> AnyView)], index: Int, to out: URL) {
        guard index < jobs.count else {
            FileHandle.standardError.write("스냅숏 \(jobs.count)개를 \(out.path)에 저장\n".data(using: .utf8)!)
            exit(0)
        }
        let (name, size, make) = jobs[index]
        let host = NSHostingView(rootView: make())
        host.frame = NSRect(origin: .zero, size: size)
        // 화면 밖의 창. 앞으로 올리지 않는다
        let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                         styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        w.contentView = host
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.layoutSubtreeIfNeeded()
        // SwiftUI가 한 번 그릴 시간을 준다
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: out.appendingPathComponent("\(name).png"))
                }
            }
            w.contentView = nil
            render(jobs, index: index + 1, to: out)
        }
    }
}
