import Foundation
import RetouchConfig

public enum RetouchVersion {
    /// 앱 번들의 버전. 번들 밖(개발 빌드)이면 개발 표시
    public static var current: String {
        if let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !v.isEmpty {
            if let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, !b.isEmpty, b != v {
                return "\(v) (\(b))"
            }
            return v
        }
        return "1.0.12-dev"
    }
}

/// 명령줄 도구가 RetouchConfig에 직접 기대지 않도록 쓰는 경로
public enum AgentPaths {
    public static var support: URL { RetouchPaths.support }
    public static var logs: URL { RetouchPaths.logs }
    public static var audit: URL { RetouchPaths.audit }
    public static var freezeState: URL { RetouchPaths.freezeState }
}
