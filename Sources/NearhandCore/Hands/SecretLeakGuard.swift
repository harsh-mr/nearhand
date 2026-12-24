import Foundation

/// High-precision local secret scanner catching API keys, private keys, JWTs,
/// Luhn-valid cards, PAN/SSN, password assignments, and exact Vault secrets.
public enum SecretLeakGuard {
    private static let regexRules: [(SecretKind, String, String)] = [
        (.privateKey, "PEM Private Key", #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#),
        (.apiKey, "OpenAI API Key", #"\bsk-(?:proj-)?[A-Za-z0-9_\-]{20,}\b"#),
        (.apiKey, "Anthropic API Key", #"\bsk-ant-[A-Za-z0-9_\-]{20,}\b"#),
        (.apiKey, "AWS Access Key", #"\bAKIA[0-9A-Z]{16}\b"#),
        (.apiKey, "GitHub Token", #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{30,}\b"#),
        (.apiKey, "GitHub Fine-Grained Token", #"\bgithub_pat_[A-Za-z0-9_]{30,}\b"#),
        (.apiKey, "Stripe Live Key", #"\b(?:sk|rk)_live_[A-Za-z0-9]{20,}\b"#),
        (.apiKey, "Slack Token", #"\bxox[baprs]-[A-Za-z0-9\-]{16,}\b"#),
        (.apiKey, "Google API Key", #"\bAIza[0-9A-Za-z_\-]{35}\b"#),
        (.jwt, "JWT Token", #"\beyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{10,}\b"#),
        (.pan, "Indian PAN", #"\b[A-Z]{5}[0-9]{4}[A-Z]\b"#),
        (.ssn, "US SSN", #"\b(?!000|666|9\d\d)\d{3}-(?!00)\d{2}-(?!0000)\d{4}\b"#),
        (.passwordAssignment, "Password / Secret Assignment", #"(?i)\b(?:password|passwd|api_key|apikey|secret|client_secret|access_token)\s*[:=]\s*["']?([^\s"']{6,})["']?"#),
    ]

    public static func shouldWarn(bundleID: String, windowTitle: String = "", config: NearhandConfig) -> Bool {
        guard config.enablePrivacyGuard else { return false }
        let lowerBundle = bundleID.lowercased()
        if config.guardTargetApps.contains(where: { $0.lowercased() == lowerBundle }) {
            return true
        }
        let lowerTitle = windowTitle.lowercased()
        return ["chatgpt", "claude", "gemini", "perplexity", "slack", "discord", "whatsapp", "gmail", "outlook"]
            .contains { lowerTitle.contains($0) }
    }

    public static func scan(_ text: String, customSecrets: [String] = []) -> [LeakFinding] {
        var findings: [LeakFinding] = []
        let fullRange = NSRange(text.startIndex..., in: text)

        for (kind, label, pattern) in regexRules {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            for match in regex.matches(in: text, range: fullRange) {
                let targetRange: NSRange
                if kind == .passwordAssignment && match.numberOfRanges > 1 {
                    targetRange = match.range(at: 1)
                } else {
                    targetRange = match.range
                }
                guard let range = Range(targetRange, in: text) else { continue }
                let secret = String(text[range])
                findings.append(
                    LeakFinding(
                        kind: kind,
                        label: label,
                        maskedPreview: mask(secret),
                        redactedPlaceholder: kind.placeholder,
                        range: range
                    )
                )
            }
        }

        // Luhn-validated credit card detection (13–19 digits with optional spaces/dashes)
        if let ccRegex = try? NSRegularExpression(pattern: #"\b(?:\d[ -]*?){13,19}\b"#, options: []) {
            for match in ccRegex.matches(in: text, range: fullRange) {
                guard let range = Range(match.range, in: text) else { continue }
                let raw = String(text[range])
                let digits = raw.filter(\.isNumber)
                guard digits.count >= 13 && digits.count <= 19 && passesLuhn(digits) else { continue }
                findings.append(
                    LeakFinding(
                        kind: .creditCard,
                        label: "Credit Card",
                        maskedPreview: mask(digits),
                        redactedPlaceholder: SecretKind.creditCard.placeholder,
                        range: range
                    )
                )
            }
        }

        // Custom Touch ID Vault secrets (exact match, min length 6)
        for secret in customSecrets where secret.count >= 6 {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let found = text.range(of: secret, range: searchStart..<text.endIndex)
            {
                findings.append(
                    LeakFinding(
                        kind: .vaultSecret,
                        label: "Vault Secret",
                        maskedPreview: mask(secret),
                        redactedPlaceholder: SecretKind.vaultSecret.placeholder,
                        range: found
                    )
                )
                searchStart = found.upperBound
            }
        }

        return deduplicateOverlapping(findings, in: text)
    }

    public static func redact(_ text: String, findings: [LeakFinding]) -> String {
        guard !findings.isEmpty else { return text }
        var output = text
        let sorted = findings.sorted { $0.range.lowerBound > $1.range.lowerBound }
        for finding in sorted {
            output.replaceSubrange(finding.range, with: finding.redactedPlaceholder)
        }
        return output
    }

    public static func passesLuhn(_ digits: String) -> Bool {
        let numbers = digits.compactMap { $0.wholeNumberValue }
        guard numbers.count == digits.count, numbers.count >= 13 else { return false }
        var sum = 0
        for (offset, digit) in numbers.reversed().enumerated() {
            if offset % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }

    private static func mask(_ value: String) -> String {
        if value.count <= 6 {
            return String(repeating: "•", count: max(3, value.count))
        }
        let prefix = value.prefix(3)
        let suffix = value.suffix(3)
        return "\(prefix)••••\(suffix)"
    }

    private static func deduplicateOverlapping(_ findings: [LeakFinding], in text: String) -> [LeakFinding] {
        let sorted = findings.sorted {
            if $0.range.lowerBound != $1.range.lowerBound {
                return $0.range.lowerBound < $1.range.lowerBound
            }
            let len0 = text.distance(from: $0.range.lowerBound, to: $0.range.upperBound)
            let len1 = text.distance(from: $1.range.lowerBound, to: $1.range.upperBound)
            return len0 > len1
        }
        var kept: [LeakFinding] = []
        for finding in sorted {
            if let last = kept.last, finding.range.lowerBound < last.range.upperBound {
                continue
            }
            kept.append(finding)
        }
        return kept
    }
}
