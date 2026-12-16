//
//  PTFeedbackPrivacySanitizer.swift
//  CrazyDashboard
//

import Foundation

nonisolated public enum PTFeedbackPrivacySanitizer {
    public static let maximumTitleCharacters = 120
    public static let maximumBodyCharacters = 6_000

    /// Server and iOS both enforce a whitelist. Keep this intentionally small.
    public static let allowedDiagnosticKeys: Set<String> = [
        "lowPowerMode",
        "thermalState",
        "preferredLanguage",
        "interfaceIdiom",
        "dashboardConnectionState",
        "obdConnectionState",
        "lastVehicleErrorCategory",
        "musicAuthorizationState",
        "cloudAccountState"
    ]

    public static func sanitize(
        draft: PTFeedbackDraft,
        context: PTFeedbackContext,
        diagnostics: PTFeedbackDiagnosticsSnapshot?,
        telemetrySessionID: UUID?,
        telemetrySessionOffsetMilliseconds: Int64? = nil
    ) throws -> PTFeedbackUploadPayload {
        let title = normalized(
            PTFeedbackRedactor.redact(draft.title),
            maxCharacters: maximumTitleCharacters
        )

        let body = normalized(
            PTFeedbackRedactor.redact(draft.body),
            maxCharacters: maximumBodyCharacters
        )

        guard !title.isEmpty else {
            throw PTFeedbackError.invalidTitle
        }

        guard !body.isEmpty else {
            throw PTFeedbackError.invalidBody
        }

        // Do not inspect optional diagnostic content when the user opted out.
        let safeDiagnostics = draft.includeDiagnostics ? diagnostics.map {
            sanitizeDiagnostics($0)
        } : nil

        let shouldLinkTelemetry =
            draft.linkCurrentTelemetrySession
            && telemetrySessionID != nil

        let safeOffset: Int64?
        if shouldLinkTelemetry,
           let telemetrySessionOffsetMilliseconds {
            safeOffset = max(0, telemetrySessionOffsetMilliseconds)
        } else {
            safeOffset = nil
        }

        return .init(
            schemaVersion: PTFeedbackConfiguration.payloadSchemaVersion,
            feedbackID: draft.feedbackID,
            category: draft.category,
            module: draft.module,
            title: title,
            body: body,
            app: .init(
                version: safeMetadata(context.appVersion, maxCharacters: 32, pattern: versionPattern),
                build: safeMetadata(context.appBuild, maxCharacters: 32, pattern: versionPattern)
            ),
            environment: .init(
                osVersion: safeMetadata(context.osVersion, maxCharacters: 32, pattern: versionPattern),
                deviceClass: safeMetadata(context.deviceClass, maxCharacters: 32, pattern: #"^(?:iPhone|iPad|CarPlay|other|unknown)$"#),
                localeIdentifier: safeMetadata(
                    context.localeIdentifier, maxCharacters: 64, pattern: localePattern
                ),
                vehicleFamily: safeVehicleFamily(context.vehicleFamily)
            ),
            diagnostics: .init(
                included: draft.includeDiagnostics && safeDiagnostics != nil,
                summary: draft.includeDiagnostics
                    ? safeDiagnostics?.values ?? [:]
                    : [:]
            ),
            telemetry: .init(
                linked: shouldLinkTelemetry,
                sessionID: shouldLinkTelemetry
                    ? telemetrySessionID
                    : nil,
                sessionOffsetMilliseconds: safeOffset
            )
        )
    }

    public static func safeVehicleFamily(
        _ value: String
    ) -> String {
        let sanitized = PTFeedbackRedactor.redact(value)

        guard !sanitized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              sanitized.count <= 40,
              !sanitized.contains("[REDACTED_") else {
            return "unknown"
        }

        return normalized(
            sanitized,
            maxCharacters: 40
        )
    }

    private static func sanitizeDiagnostics(
        _ snapshot: PTFeedbackDiagnosticsSnapshot
    ) -> PTFeedbackDiagnosticsSnapshot {
        var output: [String: String] = [:]

        for (key, value) in snapshot.values {
            guard allowedDiagnosticKeys.contains(key) else {
                continue
            }

            // Diagnostics are coarse states, not arbitrary free-form messages.
            // Reject unexpected values rather than truncating potentially identifying text.
            if let safeValue = safeDiagnosticValue(key: key, value: value) {
                output[key] = safeValue
            }
        }

        return .init(values: output)
    }

    private static let versionPattern = #"^(?:unknown|[0-9]+(?:\.[0-9]+){0,5})$"#
    // Foundation locale identifiers may carry script/region or ICU keywords.
    // Keep the base language identifier; drop free-form keyword values.
    private static let localePattern = #"^[A-Za-z]{2,8}(?:[-_][A-Za-z0-9]{1,8}){0,5}$"#

    private static func safeMetadata(_ value: String, maxCharacters: Int, pattern: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = pattern == localePattern
            ? String(trimmed.prefix(while: { $0 != "@" }))
            : trimmed
        guard candidate.count <= maxCharacters,
              candidate.range(of: pattern, options: .regularExpression) != nil,
              PTFeedbackRedactor.redact(candidate) == candidate else { return "unknown" }
        return candidate
    }

    static func safeDiagnosticValue(key: String, value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch key {
        case "lowPowerMode":
            return ["true", "false"].contains(trimmed) ? trimmed : nil
        case "thermalState":
            return ["0", "1", "2", "3", "nominal", "fair", "serious", "critical", "unknown"].contains(trimmed) ? trimmed : nil
        case "preferredLanguage":
            let candidate = safeMetadata(trimmed, maxCharacters: 64, pattern: localePattern)
            return candidate == "unknown" ? nil : candidate
        case "interfaceIdiom":
            return ["phone", "pad", "carPlay", "other", "unknown"].contains(trimmed) ? trimmed : nil
        case "dashboardConnectionState", "obdConnectionState":
            return ["unknown", "connected", "connecting", "disconnected", "disconnecting", "unavailable", "idle", "failed", "ready", "reconnecting"].contains(trimmed) ? trimmed : nil
        case "lastVehicleErrorCategory":
            // No arbitrary error strings or diagnostic identifiers.
            return ["unknown", "none", "timeout", "connection", "permission", "unavailable", "transport", "authentication", "unsupported", "other"].contains(trimmed) ? trimmed : nil
        case "musicAuthorizationState":
            return ["unknown", "notDetermined", "denied", "restricted", "authorized"].contains(trimmed) ? trimmed : nil
        case "cloudAccountState":
            return ["unknown", "available", "noAccount", "restricted", "couldNotDetermine", "temporarilyUnavailable"].contains(trimmed) ? trimmed : nil
        default:
            return nil
        }
    }

    private static func normalized(
        _ value: String,
        maxCharacters: Int
    ) -> String {
        let trimmed = value.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard trimmed.count > maxCharacters else {
            return trimmed
        }

        return String(trimmed.prefix(maxCharacters))
    }
}
