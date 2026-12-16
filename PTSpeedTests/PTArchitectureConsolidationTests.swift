//
//  PTArchitectureConsolidationTests.swift
//  PTSpeedTests
//
//  EN: Verifies the Build 61 consumer, projection, discovery, and persistence boundaries.
//  ES: Verifica los límites de consumidor, proyección, descubrimiento y persistencia de Build 61.
//  中文：验证 Build 61 的消费者、投影、Discovery 和持久化边界。
//

import XCTest
@testable import XP400Ride

@MainActor
final class PTArchitectureConsolidationTests: XCTestCase {
    func testProjectionRejectsStaleValuesByDefault() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let stale = PTVehicleTelemetryResolvedValue(
            signal: .speed,
            value: .double(42),
            source: .xp400BLE,
            capturedAt: date.addingTimeInterval(-10),
            freshness: .stale,
            confidence: 1,
            isSynthetic: false
        )
        let projection = PTVehicleTelemetryProjections.dashboard(
            from: PTUnifiedVehicleTelemetrySnapshot(values: [stale], updatedAt: date)
        )

        XCTAssertNil(projection.speedKmh)
        XCTAssertEqual(projection.double(for: .speed, allowingStale: true), 42)
    }

    func testCANScoreAndConfidenceKeepExistingBounds() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let frame = PTCANFrame(
            timestamp: 1000,
            sequence: 0,
            direction: .bus,
            rawLine: "100 8 0000000000000000",
            header: "100",
            dataHex: "0000000000000000",
            dlc: 8
        )
        let session = PTCANCaptureSession(
            id: UUID(),
            name: "empty-event",
            startedAt: date,
            endedAt: date.addingTimeInterval(1),
            filterHeader: nil,
            frames: [frame],
            events: [PTCANCaptureEvent(name: "marker", timestamp: 1000)]
        )
        let candidates = PTProtocolCANDiscoveryEngine.discover(in: session)

        XCTAssertTrue(candidates.allSatisfy { (0.1...0.95).contains($0.confidence) })
        XCTAssertEqual(PTProtocolEvidenceConfidence.forCANScore(10), 0.1, accuracy: 0.001)
        XCTAssertEqual(PTProtocolEvidenceConfidence.forCANScore(200), 0.95, accuracy: 0.001)
    }

    func testPersistenceCodecRoundTripsSchemaAndRecords() throws {
        let record = PTProtocolEvidenceRecord(
            domain: .obd,
            kind: .response,
            source: .live,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            confidence: 2,
            value: "62F190"
        )
        let state = PTProtocolEvidenceV2PersistedState(
            schemaVersion: PTProtocolEvidenceV2Document.currentSchemaVersion,
            records: [record],
            canCandidates: []
        )

        let data = try PTProtocolEvidenceV2StateCodec.encode(state)
        let decoded = try PTProtocolEvidenceV2StateCodec.decode(data)

        XCTAssertEqual(decoded.schemaVersion, 2)
        XCTAssertEqual(decoded.records, [record])
        XCTAssertEqual(decoded.records.first?.confidence, 1)
    }

    func testVehicleAndAdapterPassportResolversRemainSeparate() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let vehicleFields = PTVehicleIdentityResolver.resolve(
            PTVehicleIdentityResolutionInput(
                name: "XP400 GT",
                brand: "Peugeot",
                model: "XP400 GT",
                year: 2026,
                vin: "VF1234567890ABCDE",
                dashboardReference: "DASHBOARD-123456",
                dashboardSource: .live,
                vehicleTimestamp: date,
                ecuAddress: "700->708",
                ecuSource: .live,
                ecuTimestamp: date,
                ecuCalibration: "cal-1",
                ecuCalibrationSource: .live
            )
        )
        let adapterFields = PTDiagnosticAdapterIdentityResolver.resolve(
            PTDiagnosticAdapterIdentityResolutionInput(
                vendor: "YMOBD",
                model: "Jieli",
                firmware: "2.5.0",
                transport: "obdBluetooth",
                supportedCommandCount: 4,
                isOfficialYMOBD: true,
                identifier: "AA:BB:CC:DD",
                source: .live,
                timestamp: date,
                otaSupported: true
            )
        )

        XCTAssertNotNil(vehicleFields.first { $0.key == "vehicle.vin" })
        XCTAssertNil(vehicleFields.first { $0.key.hasPrefix("adapter.") })
        XCTAssertEqual(adapterFields.first { $0.key == "adapter.vendor" }?.value, "YMOBD")
        XCTAssertNil(adapterFields.first { $0.key == "vehicle.vin" })
    }
}


// Ordinary feedback privacy fixtures; no protocol fixture changes.
@MainActor
final class PTFeedbackPrivacyBoundaryTests: XCTestCase {
    func testRedactionCoversLowercaseVINAndNewUUIDVersions() {
        let source = "vin vf1234567890abcde, id 018f0100-1234-7000-8000-123456789abc, lat=1.2345 lon: 103.5678"
        let result = PTFeedbackRedactor.redact(source)
        XCTAssertFalse(result.contains("vf1234567890abcde"))
        XCTAssertFalse(result.contains("018f0100-1234-7000-8000-123456789abc"))
        XCTAssertFalse(result.contains("1.2345"))
        XCTAssertFalse(result.contains("103.5678"))
        XCTAssertTrue(result.contains("[REDACTED_VIN]"))
        XCTAssertTrue(result.contains("[REDACTED_UUID]"))
    }

    func testStructuredMetadataDoesNotCarryArbitraryIdentifiers() throws {
        XCTAssertEqual(PTFeedbackPrivacySanitizer.safeVehicleFamily("Peugeot XP400 GT"), "XP400 GT")
        XCTAssertEqual(PTFeedbackPrivacySanitizer.safeVehicleFamily("private garage nickname"), "unknown")
        XCTAssertEqual(PTFeedbackPrivacySanitizer.safeVehicleFamily("AB123456"), "unknown")
        XCTAssertEqual(PTFeedbackPrivacySanitizer.safeDiagnosticValue(key: "preferredLanguage", value: "zh_Hans_CN@calendar=private"), "zh_Hans_CN")
        XCTAssertEqual(PTFeedbackPrivacySanitizer.safeDiagnosticValue(key: "preferredLanguage", value: "en-US-x-private"), "en-US")
        XCTAssertNil(PTFeedbackPrivacySanitizer.safeDiagnosticValue(key: "preferredLanguage", value: "private-identifier"))
        let text = #"latitude": 1.23e1, "longitude": 1.04e2, 經度：103.5432, Authorization: Bearer test-secret, api_key=example-secret, "password": "private words", authorization: Basic sample-basic"#
        let redacted = PTFeedbackRedactor.redact(text)
        for value in ["1.23e1", "1.04e2", "103.5432", "test-secret", "example-secret", "private words", "sample-basic"] {
            XCTAssertFalse(redacted.contains(value))
        }
    }

    func testDiagnosticAllowlistAndConsentAreIndependent() throws {
        let id = UUID()
        let context = PTFeedbackContext(appVersion: "1.2.3", appBuild: "85",
            osVersion: "17.6", deviceClass: "iPhone", localeIdentifier: "zh_Hans_CN",
            vehicleFamily: "vf1234567890abcde")
        let diagnostic = PTFeedbackDiagnosticsSnapshot(values: [
            "lowPowerMode": "true", "thermalState": "2",
            "cloudAccountState": "available", "lastVehicleErrorCategory": "private@example.com",
            "gps": "1.234,103.567"
        ])
        let draft = PTFeedbackDraft(title: "Example", body: "Details",
            includeDiagnostics: true, linkCurrentTelemetrySession: false)
        let payload = try PTFeedbackPrivacySanitizer.sanitize(draft: draft, context: context,
            diagnostics: diagnostic, telemetrySessionID: id, telemetrySessionOffsetMilliseconds: 42)
        XCTAssertEqual(payload.app.version, "1.2.3")
        XCTAssertEqual(payload.environment.vehicleFamily, "unknown")
        XCTAssertEqual(payload.diagnostics.summary, ["lowPowerMode": "true", "thermalState": "2", "cloudAccountState": "available"])
        XCTAssertFalse(payload.telemetry.linked)
        XCTAssertNil(payload.telemetry.sessionID)
        XCTAssertNil(payload.telemetry.sessionOffsetMilliseconds)

        var optedOut = draft
        optedOut.includeDiagnostics = false
        let omitted = try PTFeedbackPrivacySanitizer.sanitize(draft: optedOut, context: context,
            diagnostics: diagnostic, telemetrySessionID: id)
        XCTAssertFalse(omitted.diagnostics.included)
        XCTAssertTrue(omitted.diagnostics.summary.isEmpty)
    }
}


@MainActor
final class PTFeedbackHistoryOwnershipTests: XCTestCase {
    func testOldRecoveryCannotDiscardReplacementJournal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PTFeedbackStatusStore(fileURL: directory.appendingPathComponent("status.json"))
        let id = UUID()
        let old = PTFeedbackLocalRecord(feedbackID: id, category: .bug, module: .app,
                                        title: "Old", bodyPreview: "Old")
        let replacement = PTFeedbackLocalRecord(feedbackID: id, category: .bug, module: .app,
                                                title: "New", bodyPreview: "New")
        try await store.stageHistory(old, payloadHash: "old-hash")
        let scope = try await store.recoveryScope()
        let oldJournal = try await store.recoveryIdentity(feedbackID: id, scope: scope)
        let identity = try XCTUnwrap(oldJournal)
        try await store.discardStagedHistory(feedbackID: id)
        try await store.stageHistory(replacement, payloadHash: "new-hash")
        do {
            try await store.recoverStagedHistory(feedbackID: id, payloadHash: nil,
                                                 expectedJournal: identity, scope: scope)
            XCTFail("Stale recovery must not discard replacement")
        } catch is CancellationError {}
        try await store.reconcileHistory(feedbackID: id, payloadHash: "new-hash")
        let records = try await store.records()
        XCTAssertEqual(records.first?.title, "New")
    }

    func testOldSubmissionScopeCannotRecreatePurgedJournal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PTFeedbackStatusStore(fileURL: directory.appendingPathComponent("status.json"))
        let record = PTFeedbackLocalRecord(feedbackID: UUID(), category: .bug, module: .app,
                                           title: "Example", bodyPreview: "Example")
        let scope = await store.mutationScope()
        try await store.removeAllPersisted()
        do {
            try await store.stageHistory(record, payloadHash: "old-hash", scope: scope)
            XCTFail("Stale producer must not recreate purged history")
        } catch is CancellationError {}
        let ids = try await store.stagedHistoryIDs()
        XCTAssertTrue(ids.isEmpty)
    }
}
