import Foundation
@testable import NearhandCore
import XCTest

final class SecretLeakGuardTests: XCTestCase {
    func testDetectsAPIKeysJWTAndPrivateKeys() {
        let openAI = "sk-proj-1234567890abcdefghijklmnop"
        let aws = "AKIAIOSFODNN7EXAMPLE"
        let github = "ghp_1234567890abcdef1234567890abcdef1234"
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"

        let text = "key=\(openAI) aws=\(aws) gh=\(github) jwt=\(jwt)"
        let findings = SecretLeakGuard.scan(text)
        XCTAssertGreaterThanOrEqual(findings.count, 4)

        let redacted = SecretLeakGuard.redact(text, findings: findings)
        XCTAssertFalse(redacted.contains(openAI))
        XCTAssertFalse(redacted.contains(aws))
        XCTAssertFalse(redacted.contains(github))
        XCTAssertFalse(redacted.contains(jwt))
    }

    func testDetectsValidLuhnCardAndRejectsInvalidNumber() {
        let validCard = "4111 1111 1111 1111"
        let invalidCard = "4111 1111 1111 1112"

        XCTAssertTrue(SecretLeakGuard.passesLuhn("4111111111111111"))
        XCTAssertFalse(SecretLeakGuard.passesLuhn("4111111111111112"))

        let validFindings = SecretLeakGuard.scan("Card: \(validCard)")
        XCTAssertTrue(validFindings.contains { $0.kind == .creditCard })

        let invalidFindings = SecretLeakGuard.scan("Order: \(invalidCard)")
        XCTAssertFalse(invalidFindings.contains { $0.kind == .creditCard })
    }

    func testDetectsPANSSNVaultSecretsAndRedactsCleanly() {
        let text = "PAN ABCDE1234F SSN 123-45-6789 Addr MySecretApartment99"
        let findings = SecretLeakGuard.scan(text, customSecrets: ["MySecretApartment99"])

        XCTAssertTrue(findings.contains { $0.kind == .pan })
        XCTAssertTrue(findings.contains { $0.kind == .ssn })
        XCTAssertTrue(findings.contains { $0.kind == .vaultSecret })

        let redacted = SecretLeakGuard.redact(text, findings: findings)
        XCTAssertFalse(redacted.contains("ABCDE1234F"))
        XCTAssertFalse(redacted.contains("123-45-6789"))
        XCTAssertFalse(redacted.contains("MySecretApartment99"))
    }
}
