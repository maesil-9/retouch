// swift-tools-version: 6.0
import PackageDescription

// 순수 로직(엔진, 문자 인식, 설정, IPC 형식)은 Swift 6 엄격 동시성으로,
// C, AppKit, CGEventTap과 맞닿는 시스템 타깃은 우선 Swift 5 모드로 빌드한다.
let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Retouch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RetouchCore", targets: ["RetouchCore"]),
        .executable(name: "RetouchApp", targets: ["RetouchApp"]),
        .executable(name: "retouch", targets: ["retouch"]),
        .executable(name: "mtrecord", targets: ["mtrecord"]),
    ],
    targets: [
        // 비공개 MultitouchSupport는 이 C 타깃과 TouchKit에서만 다룬다
        .target(name: "CMultitouch", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .target(name: "TouchKit", dependencies: ["CMultitouch", "GestureEngine"], swiftSettings: v5),

        // 순수 Swift
        .target(name: "GestureEngine"),
        .target(name: "CharacterRecognizer"),
        .target(name: "RetouchConfig", dependencies: ["GestureEngine"]),
        .target(name: "RetouchIPC", dependencies: ["RetouchConfig"]),

        // 시스템 연동
        .target(name: "EventGate", dependencies: ["GestureEngine", "RetouchConfig"], swiftSettings: v5),
        .target(name: "ActionKit", dependencies: ["RetouchConfig"], swiftSettings: v5),
        .target(name: "AgentBridge", dependencies: ["RetouchIPC", "RetouchConfig"], swiftSettings: v5),
        .target(
            name: "RetouchCoreKit",
            dependencies: ["TouchKit", "GestureEngine", "CharacterRecognizer", "RetouchConfig", "RetouchIPC",
                           "EventGate", "ActionKit", "AgentBridge"],
            swiftSettings: v5),

        // 실행 파일
        .executableTarget(name: "RetouchCore", dependencies: ["RetouchCoreKit"], swiftSettings: v5),
        .executableTarget(name: "RetouchApp", dependencies: ["RetouchConfig", "RetouchIPC", "GestureEngine", "AgentBridge", "CharacterRecognizer"], swiftSettings: v5),
        .executableTarget(name: "retouch", dependencies: ["AgentBridge", "RetouchIPC"], swiftSettings: v5),
        .executableTarget(name: "mtrecord", dependencies: ["TouchKit", "GestureEngine"], swiftSettings: v5),

        .testTarget(name: "GestureEngineTests", dependencies: ["GestureEngine", "CharacterRecognizer", "RetouchConfig"]),
        .testTarget(name: "CharacterRecognizerTests", dependencies: ["CharacterRecognizer"]),
        .testTarget(name: "RetouchConfigTests", dependencies: ["RetouchConfig"]),
        .testTarget(name: "AgentBridgeTests", dependencies: ["AgentBridge", "RetouchIPC"]),
        .testTarget(name: "RetouchCoreKitTests", dependencies: ["RetouchCoreKit", "RetouchIPC", "RetouchConfig", "TouchKit", "EventGate", "GestureEngine", "CharacterRecognizer"], swiftSettings: v5),
    ]
)
