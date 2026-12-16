//
//  PTFeedbackRedactor.swift
//  CrazyDashboard
//

import Foundation

nonisolated public enum PTFeedbackRedactor {
    private struct Rule: Sendable {
        let pattern: String
        let replacement: String
    }

    private static let rules: [Rule] = [
        .init(
            // Handle labelled secrets before other rules mutate their values.
            // JSON-quoted keys and quoted values can contain whitespace.
            pattern: #"(?i)(?:\b(?:authorization|api[_ -]?key|access[_ -]?token|refresh[_ -]?token|password)["']?\s*[:=：]\s*(?:"[^"\r\n]*"|'[^'\r\n]*'|(?:(?:bearer|basic)\s+)?[^\s,;]+)|\bbearer\s+[^\s,;]+)"#,
            replacement: "[REDACTED_SECRET]"
        ),
        .init(
            pattern: #"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#,
            replacement: "[REDACTED_EMAIL]"
        ),
        .init(
            pattern: #"(?i)\b(?:[0-9A-F]{2}[:-]){5}[0-9A-F]{2}\b"#,
            replacement: "[REDACTED_MAC]"
        ),
        .init(
            pattern: #"(?i)\b[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\b"#,
            replacement: "[REDACTED_UUID]"
        ),
        .init(
            pattern: #"(?i)\b(?=[A-HJ-NPR-Z0-9]{17}\b)(?=[A-HJ-NPR-Z0-9]*[0-9])(?=[A-HJ-NPR-Z0-9]*[A-HJ-NPR-Z])[A-HJ-NPR-Z0-9]{17}\b"#,
            replacement: "[REDACTED_VIN]"
        ),
        .init(
            // Explicit latitude/longitude fields need not be adjacent;
            // include JSON-quoted keys, exponent form and Chinese labels.
            pattern: #"(?i)(?:\b(?:latitude|longitude|lat|lon|lng)|纬度|经度|緯度|經度)["']?\s*[:=：]\s*["']?[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?"#,
            replacement: "[REDACTED_COORDINATE]"
        ),
        .init(
            pattern: #"(?<!\d)[+-]?(?:90(?:\.0+)?|[0-8]?\d(?:\.\d+)?)[,\s]+[+-]?(?:180(?:\.0+)?|1[0-7]\d(?:\.\d+)?|\d?\d(?:\.\d+)?)(?!\d)"#,
            replacement: "[REDACTED_COORDINATE]"
        ),
        .init(
            pattern: #"\b(?:\+?\d[\d\s().-]{7,}\d)\b"#,
            replacement: "[REDACTED_PHONE]"
        )
    ]

    // Immutable regexes are compiled once. Fail closed rather than silently
    // skip a privacy rule if a future edit introduces an invalid expression.
    private static let compiledRules: [(NSRegularExpression, String)]? = {
        do {
            return try rules.map {
                (try NSRegularExpression(pattern: $0.pattern), $0.replacement)
            }
        } catch {
            return nil
        }
    }()

    public static func redact(_ input: String) -> String {
        guard let compiledRules else { return "[REDACTED_TEXT]" }
        var output = input

        for (regex, replacement) in compiledRules {

            let range = NSRange(
                output.startIndex..<output.endIndex,
                in: output
            )

            output = regex.stringByReplacingMatches(
                in: output,
                range: range,
                withTemplate: replacement
            )
        }

        return output
    }
}
