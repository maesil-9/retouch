import Foundation
import Security

/// 자기 코드 서명에서 팀 ID를 읽어 XPC 상대를 같은 팀으로 제한한다.
public enum CodeIdentity {
    public static var teamID: String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// 같은 팀이 서명한 Retouch 실행 파일만 받는다. 서명이 없으면(개발 중 임시 빌드) nil
    public static func peerRequirement() -> String? {
        guard let team = teamID else { return nil }
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and (identifier \"local.retouch.Retouch\" or identifier \"local.retouch.core\" or identifier \"local.retouch.cli\")"
    }

    /// 다른 프로세스의 실행 파일 경로와 서명 정보 (에이전트를 서명으로 기록할 때)
    public struct Signer: Codable, Sendable, Equatable {
        public var path: String?
        public var identifier: String?
        public var teamID: String?
        public var isApple: Bool
        public var display: String {
            let name = identifier ?? path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? String(localized: "알 수 없음")
            if let t = teamID { return String(localized: "\(name) (팀 \(t))") }
            return isApple ? "\(name) (Apple)" : String(localized: "\(name) (서명 확인 안 됨)")
        }
    }

    public static func signer(pid: Int32) -> Signer {
        var code: SecCode?
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        var path: String?
        var ident: String?
        var team: String?
        var apple = false
        if SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code {
            var staticCode: SecStaticCode?
            if SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode {
                var url: CFURL?
                if SecCodeCopyPath(staticCode, [], &url) == errSecSuccess, let u = url as URL? { path = u.path }
                var info: CFDictionary?
                if SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                   let d = info as? [String: Any] {
                    ident = d[kSecCodeInfoIdentifier as String] as? String
                    team = d[kSecCodeInfoTeamIdentifier as String] as? String
                }
                // 실행 중인 코드의 서명 상태로 판단한다. 정적 검사는 번들 리소스를 다 읽어 큰 앱에서 수 초 걸린다
                var req: SecRequirement?
                if SecRequirementCreateWithString("anchor apple" as CFString, [], &req) == errSecSuccess, let req {
                    apple = SecCodeCheckValidity(code, [], req) == errSecSuccess
                }
            }
        }
        return Signer(path: path, identifier: ident, teamID: team, isApple: apple)
    }
}
