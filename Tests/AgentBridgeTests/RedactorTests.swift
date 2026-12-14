import Foundation
import Testing
@testable import AgentBridge

@Suite struct RedactorTests {
    @Test(arguments: [
        ("key sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123", "key sk-a…[가림]"),
        ("OPENAI=sk-proj-AbCdEfGhIjKlMnOpQrStUv", "OPENAI=sk-p…[가림]"),
        ("ghp_abcdefghijklmnopqrstuvwxyz0123456789", "ghp_…[가림]"),
        ("gho_ABCDEFGHIJKLMNOPQRSTUVWX", "gho_…[가림]"),
        ("github_pat_11ABCDEFG0123456789_abcdefghijklmnop", "gith…[가림]"),
        ("slack xoxb-1234567890-abcdefghij", "slack xoxb…[가림]"),
        ("id AKIAIOSFODNN7EXAMPLE end", "id AKIA…[가림] end"),
    ])
    func knownTokenFormats(_ input: String, _ expected: String) {
        #expect(Redactor.redact(input) == expected)
    }

    @Test func bearerKeepsSchemeAndFourChars() {
        let out = Redactor.redact("Authorization: Bearer eyJhbGciOi.payload-part_xyz")
        #expect(out == "Authorization: Bearer eyJh…[가림]")
    }

    @Test func keyValueSecrets() {
        #expect(Redactor.redact("password=hunter2") == "password=…[가림]")
        #expect(Redactor.redact("curl -u x --data 'token=abcdefghijklmnop1234&x=1'") == "curl -u x --data 'token=abcd…[가림]&x=1'")
        #expect(Redactor.redact("SECRET: verysecretvalue99") == "SECRET: very…[가림]")
        #expect(Redactor.redact("MY_API_KEY=shortkey") == "MY_API_KEY=…[가림]")
    }

    @Test func jsonValues() {
        let out = Redactor.redact(#"{"password": "correct horse battery staple", "user": "kim"}"#)
        #expect(out == #"{"password": "corr…[가림]", "user": "kim"}"#)
        let esc = Redactor.redact(#"{"token":"ab\"cdefghijklmnop"}"#)
        #expect(esc == #"{"token":"ab\"…[가림]"}"#)
    }

    @Test func longHexAndBase64Runs() {
        let hex = "deadbeef00112233445566778899aabbccddeeff"
        #expect(Redactor.redact("sha \(hex)") == "sha dead…[가림]")
        let b64 = "QWxhZGRpbjpvcGVuIHNlc2FtZQ9aB3cD4eF5gH6iJ7kL8mN9oP0qR1sT2uV3wX=="
        #expect(Redactor.redact("blob \(b64) end") == "blob QWxh…[가림] end")
        let lowerDigits = "a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5p6q7r8"
        #expect(Redactor.redact(lowerDigits) == "a1b2…[가림]")
    }

    @Test func leavesOrdinaryTextAlone() {
        let samples = [
            "/Users/alice/code/retouch/Sources/AgentBridge/AuditLog.swift",
            "/private/tmp/build-501/scratch/out.txt",
            "this_is_a_very_long_function_name_without_any_digits",
            "550e8400-e29b-41d4-a716-446655440000",
            "Retouch: 사람이 멈춤 (코어 응답 없음)",
            "npm test -- --watch",
            "max_tokens: 1024 and short abc123",
            "",
        ]
        for s in samples { #expect(Redactor.redact(s) == s, "\(s)") }
    }

    @Test func secretSegmentInsidePathIsMasked() {
        let token = "AbCdEfGh1234IjKlMnOp5678QrStUvWx90YZ"
        let out = Redactor.redact("/api/v1/keys/\(token)/info")
        #expect(out == "/api/v1/keys/AbCd…[가림]")
    }

    @Test func idempotent() {
        let once = Redactor.redact("password=correcthorsebattery sk-ant-abcdefghijklmnopqrstu")
        #expect(Redactor.redact(once) == once)
    }
}
