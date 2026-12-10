import Foundation

public enum LogRedactor: Sendable {
    private struct RedactionRule: @unchecked Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, template: String, options: NSRegularExpression.Options = []) {
            do {
                self.regex = try NSRegularExpression(pattern: pattern, options: options)
            } catch {
                preconditionFailure("Invalid LogRedactor regex pattern: \(pattern) — \(error)")
            }
            self.template = template
        }
    }

    private static let secretKeyAlternation =
        "access_token|access-token|accessToken|refresh_token|refresh-token|refreshToken|" +
        "id_token|id-token|idToken|client_secret|client-secret|clientSecret|" +
        "api_key|api-key|apiKey|primaryApiKey|cookie|password|authorization|" +
        "code_verifier|code-verifier|codeVerifier|session_key|session-key|sessionKey"

    private static let rules: [RedactionRule] = [
        // 1. /usr/bin/security hex password payloads (-X "<HEX>" / -X '<HEX>' / -X <HEX>) and -w values.
        RedactionRule(
            #"(-X\s+)(?:"[0-9A-Fa-f]+"|'[0-9A-Fa-f]+'|[0-9A-Fa-f]{6,})"#,
            template: "$1<redacted-hex>"
        ),
        RedactionRule(
            #"(\bsecurity\b[^\r\n]*?\s-w\s+)(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\S+)"#,
            template: "$1<redacted>",
            options: [.caseInsensitive]
        ),

        // 2. HTTP Authorization & Cookie headers.
        RedactionRule(
            #"\b(authorization)\s*[:=]\s*(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|(?:Bearer|Basic|Token|Digest|OAuth)\s+\S+|\S+)"#,
            template: "$1: <redacted>",
            options: [.caseInsensitive]
        ),
        RedactionRule(
            #"\b(Bearer)\s+[A-Za-z0-9._~+/=-]+"#,
            template: "$1 <redacted>",
            options: [.caseInsensitive]
        ),
        RedactionRule(
            #"\b(set-cookie|cookie)\s*:\s*[^\r\n]+"#,
            template: "$1: <redacted>",
            options: [.caseInsensitive]
        ),

        // 3. JSON / dictionary / key-value / query-string secret fields.
        RedactionRule(
            #"("(?:(?:\#(secretKeyAlternation)))"\s*:\s*)"(?:[^"\\]|\\.)*""#,
            template: #"$1"<redacted>""#,
            options: [.caseInsensitive]
        ),
        RedactionRule(
            #"('(?:(?:\#(secretKeyAlternation)))'\s*:\s*)'(?:[^'\\]|\\.)*'"#,
            template: "$1'<redacted>'",
            options: [.caseInsensitive]
        ),
        RedactionRule(
            #"\b((?:\#(secretKeyAlternation))\s*[:=]\s*)(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|[^\s&,;}"']+)"#,
            template: "$1<redacted>",
            options: [.caseInsensitive]
        ),
        // One-time OAuth authorization code query parameter.
        RedactionRule(
            ##"([?&]code=)[^&\s"'#]+"##,
            template: "$1<redacted>",
            options: [.caseInsensitive]
        ),

        // 4. Standalone JWTs (3-part base64url).
        RedactionRule(
            #"\beyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_=-]+"#,
            template: "<redacted-jwt>"
        ),

        // 5. Provider token & key signatures (Anthropic, OpenAI/Codex, Google OAuth).
        RedactionRule(
            #"\bsk-ant-[A-Za-z0-9_-]+"#,
            template: "<redacted-token>"
        ),
        RedactionRule(
            #"\bsk-[A-Za-z0-9_-]{12,}"#,
            template: "<redacted-token>"
        ),
        RedactionRule(
            #"\bsess-[A-Za-z0-9_-]+"#,
            template: "<redacted-token>"
        ),
        RedactionRule(
            #"\bya29\.[A-Za-z0-9._-]+"#,
            template: "<redacted-token>"
        ),
        RedactionRule(
            #"(?<![A-Za-z0-9_./-])1//[A-Za-z0-9._-]+"#,
            template: "<redacted-token>"
        ),
        // Google OAuth client secret; `+` is a superset of the 16+ char signature and also catches truncated fragments.
        RedactionRule(
            #"\bGOCSPX-[A-Za-z0-9_-]+"#,
            template: "<redacted-token>"
        ),
        // Google API key ("AIza" + at least 30 base64url characters).
        RedactionRule(
            #"AIza[0-9A-Za-z_-]{30,}"#,
            template: "<redacted-token>"
        ),

        // 6. Full email addresses.
        RedactionRule(
            #"\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#,
            template: "<redacted-email>",
            options: [.caseInsensitive]
        ),

        // 7. Personal macOS home paths.
        RedactionRule(
            #"/private/Users/[^/\s"',)\]}]+"#,
            template: "~"
        ),
        RedactionRule(
            #"/Users/[^/\s"',)\]}]+"#,
            template: "~"
        ),
    ]

    public static func redact(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var output = input
        for rule in rules {
            let fullRange = NSRange(output.startIndex..<output.endIndex, in: output)
            output = rule.regex.stringByReplacingMatches(
                in: output,
                options: [],
                range: fullRange,
                withTemplate: rule.template
            )
        }
        return output
    }
}
