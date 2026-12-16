//
//  PTCoreTests.swift
//  CrazyDashboard
//
//  中文：覆盖共享状态、CAN 抓包、骑行复盘和只读 OBD 查找的纯数据契约。
//  Español: Cubre los contratos de datos puros del estado compartido, CAN, revisión de ruta y OBD de solo lectura.
//

import XCTest
import MultipeerConnectivity
import CoreLocation
import CoreVideo
import ARKit
import CoreGraphics
@testable import XP400Ride

@MainActor
final class PTCoreTests: XCTestCase {
    func testLiveActivityPendingStateCoalescesWithoutLosingReturnToPreviousValue() {
        var queue = PTLiveActivityPendingState<Int>()
        queue.reset(initial: 1)
        queue.enqueue(1)
        XCTAssertNil(queue.take())
        queue.enqueue(2)
        queue.enqueue(3)
        XCTAssertEqual(queue.take(), 3)
        // The 3 update is suspended, then the desired state returns to 1.
        queue.enqueue(1)
        queue.markDelivered(3)
        XCTAssertEqual(queue.take(), 1)
        queue.markDelivered(1)
        queue.enqueue(1)
        XCTAssertNil(queue.take())
        queue.enqueue(4)
        queue.reset(initial: 5)
        XCTAssertNil(queue.take())
        queue.enqueue(5)
        XCTAssertNil(queue.take())
    }

    func testAppUpdateManifestCodecPreservesLegacyFoundationDateContract() throws {
        let json = """
        {"schemaVersion":1,"generatedAt":"2026-12-15T04:10:04Z",
        "app":{"name":"CrazyDashboard","bundleId":"test.bundle"},
        "betaGroup":{"name":"Test","isInternal":false,"state":"active"},
        "latest":{"version":"1.0.0","build":"85","buildId":"85",
        "uploadedAt":"2026-12-15T04:10:04Z","expiresAt":"2027-01-01T00:00:00Z"},
        "testFlight":{"url":null},"releaseNotes":{"en":"Example"},
        "policy":{"enabled":true,"minimumSupported":null}}
        """
        let data = Data(json.utf8)
        let native = JSONDecoder()
        native.dateDecodingStrategy = .iso8601
        let expected = try native.decode(PTAppUpdateManifest.self, from: data)
        let actual = try PTAppUpdateManifestCodec.decode(data)
        XCTAssertEqual(actual.generatedAt, expected.generatedAt)
        XCTAssertEqual(actual.latest.uploadedAt, expected.latest.uploadedAt)
        XCTAssertEqual(actual.latest.expiresAt, expected.latest.expiresAt)
        XCTAssertEqual(actual.latest.build, expected.latest.build)
        XCTAssertEqual(actual.releaseNotes, expected.releaseNotes)
        XCTAssertNil(actual.testFlight.url)
        XCTAssertNil(actual.policy.minimumSupported)
        XCTAssertThrowsError(try PTAppUpdateManifestCodec.decode(Data(json.replacingOccurrences(of: "\"build\":\"85\"", with: "\"build\":85").utf8)))
        XCTAssertThrowsError(try PTAppUpdateManifestCodec.decode(Data(repeating: 32, count: PTAppUpdateManifestCodec.maximumBytes + 1)))
    }

    func testAppUpdatePolicyReevaluatesCachedManifestAndRejectsExpiredEnforcement() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let current = PTAppVersion(version: "2.0.0", build: "80")
        let manifest = PTAppUpdateManifest(
            schemaVersion: 1, generatedAt: now,
            app: .init(name: "CrazyDashboard", bundleId: "test.bundle"),
            betaGroup: .init(name: "Test", isInternal: false, state: "active"),
            latest: .init(version: "2.0.1", build: "85", buildId: "85",
                          uploadedAt: now, expiresAt: now.addingTimeInterval(2 * 86_400)),
            testFlight: .init(url: nil), releaseNotes: [:],
            policy: .init(enabled: true, minimumSupported: .init(version: "2.0.1", build: "82"))
        )
        func decision(_ time: Date, bundle: String = "test.bundle") -> PTAppUpdateResult {
            PTAppUpdateDecision.evaluate(manifest, current: current, bundleIdentifier: bundle, now: time)
        }
        if case .required = decision(now) {} else { XCTFail("Expected required update") }
        if case .required = decision(now.addingTimeInterval(30)) {} else { XCTFail("Cache must retain required result") }
        if case .optional = decision(now.addingTimeInterval(86_401)) {} else { XCTFail("Stale enforcement must become optional") }
        if case .optional = decision(now.addingTimeInterval(-1)) {} else { XCTFail("Future generation must not enforce") }
        if case .unavailable = decision(now.addingTimeInterval(2 * 86_400)) {} else { XCTFail("Expired build") }
        if case .unavailable = decision(now, bundle: "other.bundle") {} else { XCTFail("Wrong bundle") }
        if case .latest = PTAppUpdateDecision.evaluate(manifest, current: .init(version: "2.0.1", build: "85"),
                                                       bundleIdentifier: "test.bundle", now: now) {} else { XCTFail("Already current") }
        if case .unavailable = PTAppUpdateDecision.evaluate(nil, current: current,
                                                           bundleIdentifier: "test.bundle", now: now) {} else { XCTFail("Network failure") }
    }

    func testNotificationReservationRollbackDoesNotEraseNewerClaim() throws {
        let base = Date(timeIntervalSince1970: 100)
        var values: [String: Date] = ["key": base]
        let first = try XCTUnwrap(PTNotificationDeliveryLedger.reserve(
            key: "key", cooldown: 5, now: base.addingTimeInterval(5), deliveries: &values
        ))
        XCTAssertNil(PTNotificationDeliveryLedger.reserve(
            key: "key", cooldown: 5, now: base.addingTimeInterval(6), deliveries: &values
        ))
        let second = try XCTUnwrap(PTNotificationDeliveryLedger.reserve(
            key: "key", cooldown: 5, now: base.addingTimeInterval(10), deliveries: &values
        ))
        XCTAssertFalse(PTNotificationDeliveryLedger.rollback(first, deliveries: &values))
        XCTAssertEqual(values["key"], second.claimedAt)
        XCTAssertTrue(PTNotificationDeliveryLedger.rollback(second, deliveries: &values))
        XCTAssertEqual(values["key"], first.claimedAt)
    }

    // EN: GPX imports must support both recorded tracks and standard route points.
    // ES: Las importaciones GPX deben admitir tanto trazas grabadas como puntos de ruta estándar.
    // 中文：GPX 导入必须同时支持录制轨迹点和标准路线点。
    func testGPXParserSupportsTrackAndRoutePoints() throws {
        let data = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
          <trk><trkseg>
            <trkpt lat="31.230400" lon="121.473700"><ele>4</ele><time>2026-08-01T10:00:00Z</time></trkpt>
          </trkseg></trk>
          <rte>
            <rtept lat="31.231400" lon="121.474700"><name>Finish</name></rtept>
          </rte>
        </gpx>
        """.utf8)

        let points = try PTGPXParser.parseTrack(data: data)
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].altitude ?? -1, 4, accuracy: 0.001)
        XCTAssertNotNil(points[0].timestamp)

        let waypoints = PTGPXParser.makeRoadbookWaypoints(
            from: points,
            minimumSpacingMeters: 1,
            maximumWaypointCount: 10
        )
        XCTAssertEqual(waypoints.count, 2)
        XCTAssertEqual(waypoints.last?.latitude ?? 0, 31.2314, accuracy: 0.000001)
    }

    // EN: Replay must preserve GPX telemetry and interpolate it between recorded points.
    // ES: La reproducción debe conservar la telemetría GPX e interpolarla entre puntos grabados.
    // 中文：回放必须保留 GPX 遥测数据，并在录制点之间进行插值。
    func testReplayBuilderUsesGPXTelemetryAndEvents() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let data = Data("""
        <gpx version="1.1">
          <trk><trkseg>
            <trkpt lat="31.2304" lon="121.4737">
              <time>2023-11-14T22:13:20Z</time>
              <extensions>
                <speed>10</speed><rpm>1000</rpm><lean>2</lean>
                <gforce_x>0.1</gforce_x><gforce_y>-0.2</gforce_y><gforce_z>0.3</gforce_z>
                <slip_ratio>1</slip_ratio>
              </extensions>
            </trkpt>
            <trkpt lat="31.2305" lon="121.4738">
              <time>2023-11-14T22:13:22Z</time>
              <extensions>
                <speed>30</speed><rpm>3000</rpm><lean>8</lean>
                <gforce_x>0.3</gforce_x><gforce_y>-0.4</gforce_y><gforce_z>0.5</gforce_z>
                <slip_ratio>3</slip_ratio>
              </extensions>
            </trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)

        let points = try PTGPXParser.parseTrack(data: data)
        let session = try PTRideReplayBuilder.makeSession(
            report: makeTripReport(start: start),
            trackPoints: points
        )

        XCTAssertEqual(session.samples.count, 2)
        XCTAssertEqual(session.samples[0].speedKmh, 10, accuracy: 0.001)
        XCTAssertEqual(session.samples[1].rpm, 3_000)
        XCTAssertEqual(session.samples[1].gForceZ, 0.5, accuracy: 0.001)
        XCTAssertEqual(session.events.count, 1)

        let middle = try XCTUnwrap(session.sample(at: 1))
        XCTAssertEqual(middle.speedKmh, 20, accuracy: 0.001)
        XCTAssertEqual(middle.rpm, 2_000)
        XCTAssertEqual(middle.leanAngle, 5, accuracy: 0.001)

        let legacyPoints = [
            PTGPXTrackPoint(latitude: 31.2304, longitude: 121.4737),
            PTGPXTrackPoint(latitude: 31.2305, longitude: 121.4738)
        ]
        let legacySession = try PTRideReplayBuilder.makeSession(
            report: makeTripReport(start: start),
            trackPoints: legacyPoints
        )
        XCTAssertEqual(legacySession.samples[0].speedKmh, 20, accuracy: 0.001)
        XCTAssertEqual(legacySession.samples[1].rpm, 4_000)
    }

    // EN: Waypoint persistence must retain the raw coordinate and maneuver code.
    // ES: La persistencia debe conservar la coordenada original y el código de maniobra.
    // 中文：路点持久化必须保留原始坐标和转向代码。
    func testRoadbookWaypointCodableRoundTrip() throws {
        let source = PTCruiseWaypoint(
            latitude: 31.2304,
            longitude: 121.4737,
            instruction: "Checkpoint",
            maneuverCode: PTManeuverMap.quiteRight
        )
        let data = try JSONEncoder().encode(source)
        let restored = try JSONDecoder().decode(PTCruiseWaypoint.self, from: data)

        XCTAssertEqual(restored, source)
        XCTAssertEqual(restored.coordinate.latitude, source.coordinate.latitude, accuracy: 0.000001)
    }

    // EN: Off-route status is only entered after three consecutive invalid samples.
    // ES: El estado fuera de ruta solo aparece después de tres muestras inválidas consecutivas.
    // 中文：连续三次无效定位样本后才进入偏航状态。
    @MainActor
    func testRoadbookRequiresThreeOffRouteSamples() throws {
        let manager = PTCustomRouteManager.shared
        manager.stopCruise()
        let previousNavigationState = PTDashboardConfig.shared.naving
        PTDashboardConfig.shared.naving = false
        defer {
            manager.stopCruise()
            PTDashboardConfig.shared.naving = previousNavigationState
        }

        let route = PTRoadbook(
            name: "Test Roadbook",
            coordinateSystem: .amapGCJ02,
            waypoints: [
                PTCruiseWaypoint(latitude: 31.2304, longitude: 121.4737, instruction: "Start", maneuverCode: PTManeuverMap.straight),
                PTCruiseWaypoint(latitude: 31.2304, longitude: 121.4837, instruction: "Finish", maneuverCode: PTManeuverMap.arrive)
            ]
        )
        try manager.startRoadbook(route)

        for _ in 0..<2 {
            manager.processCurrentLocation(makeAccurateLocation(latitude: 31.2404, longitude: 121.4787))
        }
        XCTAssertEqual(manager.state, .active)

        manager.processCurrentLocation(makeAccurateLocation(latitude: 31.2404, longitude: 121.4787))
        XCTAssertEqual(manager.state, .offRoute)
        XCTAssertEqual(manager.navigationSnapshot.offRouteSampleCount, 3)

        manager.processCurrentLocation(makeAccurateLocation(latitude: 31.2304, longitude: 121.4740))
        XCTAssertEqual(manager.state, .active)
    }

    @MainActor
    private func makeAccurateLocation(latitude: Double, longitude: Double) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            course: 0,
            speed: 10,
            timestamp: Date()
        )
    }

    func testHistoryIndexIsVehicleAndDateBoundedAndKeepsOriginalOrder() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let vehicle = UUID()
        let other = UUID()
        let reports = [
            makeTripReport(start: base.addingTimeInterval(20), vehicleID: vehicle, id: "later"),
            makeTripReport(start: base, vehicleID: other, id: "other"),
            makeTripReport(start: base, vehicleID: vehicle, id: "first"),
            makeTripReport(start: base.addingTimeInterval(10), vehicleID: vehicle, id: "middle"),
            makeTripReport(start: base, vehicleID: nil, id: "unbound")
        ]
        let index = PTTripHistoryIndex(reports: reports)
        XCTAssertEqual(index.offset(id: "first"), 2)
        XCTAssertEqual(index.offsets(vehicleID: vehicle), [0, 2, 3])
        XCTAssertEqual(index.offsets(vehicleID: other), [1])
        XCTAssertEqual(index.offsets(vehicleID: nil), [4])
        let range = DateInterval(start: base, end: base.addingTimeInterval(10))
        XCTAssertEqual(index.offsets(vehicleID: vehicle, in: range), [2, 3])
        XCTAssertTrue(index.offsets(vehicleID: UUID()).isEmpty)
        XCTAssertTrue(index.offsets(vehicleID: vehicle, in: DateInterval(start: base.addingTimeInterval(100), duration: 10)).isEmpty)
    }

    func testHistoryMergeHandlesDuplicateIDsAndSingleSourceTombstones() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let first = makeTripReport(start: base, id: "same")
        let newer = makeTripReport(start: base.addingTimeInterval(3_600), id: "same")
        let deleted = makeTripReport(start: base, id: "deleted")
        let source = PTTripHistorySnapshot(
            trips: [first, newer, deleted], deletedTripIDs: [deleted.id: deleted.endTime],
            clearedAt: nil, modifiedAt: base.addingTimeInterval(10_000)
        )
        let merged = try XCTUnwrap(PTTripManager.mergeHistory(local: source, remote: nil))
        XCTAssertEqual(merged.trips.map(\.id), ["same"])
        XCTAssertEqual(merged.trips.first?.endTime, newer.endTime)
        let remote = PTTripHistorySnapshot(trips: [first], deletedTripIDs: [:],
                                           clearedAt: newer.endTime, modifiedAt: newer.endTime)
        let cleared = try XCTUnwrap(PTTripManager.mergeHistory(local: source, remote: remote))
        XCTAssertTrue(cleared.trips.isEmpty)
        XCTAssertEqual(cleared.clearedAt, newer.endTime)
    }

    func testHistoryLegacyArrayAndV3DocumentPreserveIdentity() throws {
        let report = makeTripReport(start: Date(timeIntervalSince1970: 1_700_000_000), id: "legacy")
        let encoder = JSONEncoder()
        let legacy = try encoder.encode([report])
        let legacySnapshot = try PTTripManager.decodeHistory(legacy)
        XCTAssertEqual(legacySnapshot.trips.first?.id, "legacy")
        let jsonTrips = try JSONSerialization.jsonObject(with: legacy)
        let doc: [String: Any] = [
            "schemaVersion": 3, "trips": jsonTrips,
            "deletedTripIDs": ["removed": 100.0],
            "clearedAt": 50.0, "modifiedAt": 200.0
        ]
        let data = try JSONSerialization.data(withJSONObject: doc)
        let v3 = try PTTripManager.decodeHistory(data)
        XCTAssertEqual(v3.trips.first?.id, report.id)
        XCTAssertEqual(v3.deletedTripIDs["removed"], Date(timeIntervalSinceReferenceDate: 100))
        XCTAssertEqual(v3.clearedAt, Date(timeIntervalSinceReferenceDate: 50))
    }

    func testHistoryCodecRoundTripPreservesNonFiniteValuesAndVehicleIdentity() throws {
        let base = Date(timeIntervalSinceReferenceDate: 750_000_000)
        let vehicle = UUID()
        let otherVehicle = UUID()
        let positive = makeTripReport(start: base, distanceKm: .infinity,
                                      avgConsumption: .nan, vehicleID: vehicle, id: "positive")
        let negative = makeTripReport(start: base.addingTimeInterval(10), distanceKm: -.infinity,
                                      avgConsumption: 4.5, vehicleID: otherVehicle, id: "negative")
        let unbound = makeTripReport(start: base.addingTimeInterval(20), id: "unbound")
        let deletedAt = base.addingTimeInterval(-10)
        let snapshot = PTTripHistorySnapshot(
            trips: [positive, negative, unbound],
            deletedTripIDs: ["removed": deletedAt],
            clearedAt: base.addingTimeInterval(-20), modifiedAt: base
        )
        let encoded = try PTTripManager.encodeHistory(snapshot)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 3)
        let restored = try PTTripManager.decodeHistory(encoded)
        XCTAssertEqual(restored.trips.map(\.id), ["positive", "negative", "unbound"])
        XCTAssertEqual(restored.trips.map(\.vehicleID), [vehicle, otherVehicle, nil])
        XCTAssertEqual(restored.trips[0].distanceKm, .infinity)
        XCTAssertTrue(restored.trips[0].avgConsumption.isNaN)
        XCTAssertEqual(restored.trips[1].distanceKm, -.infinity)
        XCTAssertEqual(restored.deletedTripIDs, snapshot.deletedTripIDs)
        XCTAssertEqual(restored.clearedAt, snapshot.clearedAt)
        XCTAssertEqual(restored.modifiedAt, snapshot.modifiedAt)
        XCTAssertEqual(restored.trips[0].gpxFileName, positive.gpxFileName)
        XCTAssertEqual(restored.trips[0].speedTrace, positive.speedTrace)
        XCTAssertEqual(restored.trips[0].rpmTrace, positive.rpmTrace)
    }

    // Synthetic scale fixture for 113/067. Keep all data in memory; no
    // personal history, iCloud, real vehicle or database migration is used.
    func testHistoryCodecAndIndexAtPlannedScales() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let vehicles = [UUID(), UUID(), UUID()]
        for count in [100, 1_000, 10_000] {
            let reports = (0..<count).map { i in
                makeTripReport(start: base.addingTimeInterval(Double(i) * 3_600),
                               vehicleID: vehicles[i % vehicles.count], id: "synthetic-\(i)")
            }
            let deleted = reports[count / 2]
            let snapshot = PTTripHistorySnapshot(
                trips: reports, deletedTripIDs: [deleted.id: deleted.endTime],
                clearedAt: nil, modifiedAt: reports[count - 1].endTime
            )
            let data = try PTTripManager.encodeHistory(snapshot)
            let decoded = try PTTripManager.decodeHistory(data)
            XCTAssertEqual(decoded.trips.count, count)
            XCTAssertEqual(decoded.trips.first?.id, reports.first?.id)
            XCTAssertEqual(decoded.trips.last?.id, reports.last?.id)
            XCTAssertEqual(decoded.deletedTripIDs, snapshot.deletedTripIDs)

            let index = PTTripHistoryIndex(reports: decoded.trips)
            XCTAssertEqual(index.offset(id: deleted.id), count / 2)
            XCTAssertEqual(index.offsets(vehicleID: vehicles[0]).count, (count + 2) / 3)
            let range = DateInterval(start: base, end: base.addingTimeInterval(10 * 3_600))
            XCTAssertEqual(index.offsets(vehicleID: vehicles[0], in: range), [0, 3, 6, 9])

            let merged = try XCTUnwrap(PTTripManager.mergeHistory(local: decoded, remote: nil))
            XCTAssertEqual(merged.trips.count, count - 1)
            XCTAssertFalse(merged.trips.contains { $0.id == deleted.id })
            XCTAssertEqual(merged.trips.first?.id, reports.last?.id)
        }
    }

    func testHistoryFutureSchemaIsRejectedBeforeDecodingItsUnknownReportFields() throws {
        let future = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 4,
            "trips": ["new representation"]
        ])
        XCTAssertThrowsError(try PTTripManager.decodeHistory(future)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Unsupported trip history schema: 4"))
        }
    }

    func testFeedbackQueueRecoveryDistinguishesMissingAndUnsafeCommitMarkers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = PTFeedbackUploadQueue(directoryURL: root)
        let id = UUID()
        let base = id.uuidString.lowercased()
        let marker = root.appendingPathComponent(base + ".json")
        let staged = root.appendingPathComponent(base + ".pending")
        let absent = try await queue.committedHash(feedbackID: id)
        XCTAssertNil(absent)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        do {
            _ = try await queue.committedHash(feedbackID: id)
            XCTFail("Invalid commit marker must not be treated as absence")
        } catch {}
        try FileManager.default.removeItem(at: marker)
        try Data("broken metadata".utf8).write(to: staged)
        do {
            _ = try await queue.committedHash(feedbackID: id)
            XCTFail("Malformed staged metadata must preserve recovery evidence")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))
    }

    func testFeedbackQueueDoesNotOverwritePublishedCiphertextWithoutMarker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let base = id.uuidString.lowercased()
        let input = root.appendingPathComponent("input.bin")
        let orphan = root.appendingPathComponent(base + ".bin")
        let bytes = Data([1, 2, 3, 4])
        try bytes.write(to: input)
        try Data([9]).write(to: orphan)
        let queue = PTFeedbackUploadQueue(directoryURL: root)
        do {
            _ = try await queue.enqueue(.init(schemaVersion: 1, feedbackID: id, appBuild: "test",
                cryptoVersion: 1, ephemeralPublicKey: Data(), nonce: Data(), tag: Data(),
                payloadHash: "9f64a747e1b97f131fabb6b447296c9b6f0201e79fb3c5356e6c77e89b6a806a",
                payloadByteCount: bytes.count, payloadFileURL: input))
            XCTFail("An unexplained published ciphertext must not be overwritten")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: orphan), Data([9]))
    }

    func testFeedbackQueueCompleteStagingRollsForwardWithOriginalHash() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let base = id.uuidString.lowercased()
        let input = root.appendingPathComponent("input.bin")
        let bytes = Data([1, 2, 3, 4])
        try bytes.write(to: input)
        let hash = "9f64a747e1b97f131fabb6b447296c9b6f0201e79fb3c5356e6c77e89b6a806a"
        let queue = PTFeedbackUploadQueue(directoryURL: root)
        _ = try await queue.enqueue(.init(schemaVersion: 1, feedbackID: id, appBuild: "test",
            cryptoVersion: 1, ephemeralPublicKey: Data(), nonce: Data(), tag: Data(),
            payloadHash: hash, payloadByteCount: bytes.count, payloadFileURL: input))
        let marker = root.appendingPathComponent(base + ".json")
        let stagedMarker = root.appendingPathComponent(base + ".pending")
        let payload = root.appendingPathComponent(base + ".bin")
        let stagedPayload = root.appendingPathComponent(base + ".staging")
        try FileManager.default.moveItem(at: marker, to: stagedMarker)
        try FileManager.default.moveItem(at: payload, to: stagedPayload)
        let restored = try await queue.committedHash(feedbackID: id)
        XCTAssertEqual(restored, hash)
        XCTAssertEqual(try Data(contentsOf: payload), bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testFeedbackQueuesSkipMissingOrTruncatedCiphertextBeforeBatchLimit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("synthetic.bin")
        let bytes = Data([1, 2, 3, 4])
        try bytes.write(to: input)
        let bodyDirectory = root.appendingPathComponent("body", isDirectory: true)
        let attachmentDirectory = root.appendingPathComponent("attachments", isDirectory: true)
        let body = PTFeedbackUploadQueue(directoryURL: bodyDirectory)
        let attachments = PTFeedbackAttachmentQueue(directory: attachmentDirectory)
        let brokenID = UUID()
        let validID = UUID()
        for id in [brokenID, validID] {
            _ = try await body.enqueue(.init(schemaVersion: 1, feedbackID: id, appBuild: "test",
                cryptoVersion: 1, ephemeralPublicKey: Data(), nonce: Data(), tag: Data(),
                payloadHash: "9f64a747e1b97f131fabb6b447296c9b6f0201e79fb3c5356e6c77e89b6a806a", payloadByteCount: bytes.count, payloadFileURL: input))
            try await attachments.enqueue(.init(attachmentID: id, feedbackID: id,
                kind: .screenshot, mimeType: "image/jpeg", cryptoVersion: 1,
                ephemeralPublicKey: Data(), nonce: Data(), tag: Data(),
                payloadHash: "9f64a747e1b97f131fabb6b447296c9b6f0201e79fb3c5356e6c77e89b6a806a", payloadByteCount: bytes.count, payloadFileURL: input))
        }
        let brokenFile = brokenID.uuidString.lowercased() + ".bin"
        try FileManager.default.removeItem(at: bodyDirectory.appendingPathComponent(brokenFile))
        try Data([1]).write(to: attachmentDirectory.appendingPathComponent(brokenFile))
        let pendingBody = await body.pending(limit: 1)
        let pendingAttachments = await attachments.pending(limit: 1)
        XCTAssertEqual(pendingBody.map(\.feedbackID), [validID])
        XCTAssertEqual(pendingAttachments.map(\.attachmentID), [validID])
        let bodyCount = await body.pendingCount()
        let attachmentCount = await attachments.pendingCount()
        XCTAssertEqual(bodyCount, 2) // preserve unresolved metadata
        XCTAssertEqual(attachmentCount, 2)
    }

    func testWidgetCloudRetryRequiresCurrentGenerationAndRevision() {
        XCTAssertTrue(PTWidgetDataManager.canRetryCloud(generation: 3, currentGeneration: 3, revision: 42, currentRevision: 42))
        XCTAssertFalse(PTWidgetDataManager.canRetryCloud(generation: 2, currentGeneration: 3, revision: 42, currentRevision: 42))
        XCTAssertFalse(PTWidgetDataManager.canRetryCloud(generation: 3, currentGeneration: 3, revision: 41, currentRevision: 42))
        XCTAssertFalse(PTWidgetDataManager.canRetryCloud(generation: 2, currentGeneration: 3, revision: 41, currentRevision: 42))
    }

    func testWidgetContentComparisonIgnoresOnlyTimestamp() {
        let first = PTWidgetSharedStatus(fuelLevel: 42, tripKm: 10, isConnected: true,
                                         parkedLat: 1, parkedLon: 2, address: "A",
                                         lastUpdateTime: Date(timeIntervalSince1970: 1), languageIdentifier: "en")
        let repeated = PTWidgetSharedStatus(fuelLevel: 42, tripKm: 10, isConnected: true,
                                            parkedLat: 1, parkedLon: 2, address: "A",
                                            lastUpdateTime: Date(timeIntervalSince1970: 2), languageIdentifier: "en")
        let disconnected = PTWidgetSharedStatus(fuelLevel: 42, tripKm: 10, isConnected: false,
                                                parkedLat: 1, parkedLon: 2, address: "A",
                                                lastUpdateTime: repeated.lastUpdateTime, languageIdentifier: "en")
        XCTAssertTrue(first.hasSameContent(as: repeated))
        XCTAssertFalse(first.hasSameContent(as: disconnected))
    }

    func testWidgetApplicationContextRoundTrip() {
        let source = PTWidgetSharedStatus(
            fuelLevel: 72,
            tripKm: 128.4,
            isConnected: true,
            parkedLat: 31.2304,
            parkedLon: 121.4737,
            address: "上海外滩",
            lastUpdateTime: Date(timeIntervalSince1970: 1_700_000_000),
            languageIdentifier: "fr"
        )

        let restored = PTWidgetSharedStatus(applicationContext: source.applicationContext)

        XCTAssertEqual(restored, source)
    }

    // EN: Traditional Chinese must resolve visible settings and garage copy without Simplified Chinese fallback.
    // ES: El chino tradicional debe resolver los textos visibles de ajustes y garaje sin recurrir al chino simplificado.
    // 中文：繁体中文必须解析设置和车库的可见文案，不能回退到简体中文。
    func testTraditionalChineseLanguageRuntimeResolvesVisibleCopy() {
        XCTAssertEqual(
            PTWidgetLocalized.string("language_set_title", languageIdentifier: "zh-Hant"),
            "語言設定"
        )
        XCTAssertEqual(
            PTWidgetLocalized.string("garage_title", languageIdentifier: "zh-Hant"),
            "車庫"
        )
        let maintenanceCopy = PTWidgetLocalized.string(
            "garage_maintenance_remaining",
            languageIdentifier: "zh-Hant"
        )
        XCTAssertNotEqual(maintenanceCopy, "仪表剩余")
        XCTAssertTrue(maintenanceCopy.contains("餘"))
        XCTAssertEqual(
            PTWidgetLocalized.string("can_lab_capture_failed", languageIdentifier: "zh-Hant"),
            "無法開始擷取"
        )
    }

    // EN: Receipt OCR remains an editable draft and parses European decimal separators safely.
    // ES: El OCR del recibo sigue siendo un borrador editable y analiza de forma segura los decimales europeos.
    // 中文：单据 OCR 始终是可编辑草稿，并且能安全解析欧洲小数分隔符。
    func testReceiptDraftParsesEuropeanNumbersWithoutSaving() throws {
        let draft = PTReceiptDraft.fromRecognizedText("""
        Peugeot Service
        Mileage: 9.998,5 km
        Oil: 1,2 L
        Total: 42,50 EUR
        Date: 05.09.2026
        """)

        XCTAssertEqual(draft.odometerKm ?? 0, 9_998.5, accuracy: 0.001)
        XCTAssertEqual(draft.liters ?? 0, 1.2, accuracy: 0.001)
        XCTAssertEqual(draft.amount ?? 0, 42.5, accuracy: 0.001)
        XCTAssertEqual(draft.currency, "EUR")
        XCTAssertNotNil(draft.date)
    }

    // EN: Spotlight routes accept only local record identifiers and reject malformed destinations.
    // ES: Las rutas de Spotlight solo aceptan identificadores locales y rechazan destinos malformados.
    // 中文：Spotlight 路由只接受本地记录标识，并拒绝格式错误的目标。
    func testSpotlightIdentifierRoundTripDoesNotContainPrivateTelemetry() throws {
        let vehicleID = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
        let identifier = PTMotoSpotlightIdentifier.vehicle(vehicleID)

        XCTAssertEqual(
            PTMotoSpotlightIdentifier.destination(for: identifier),
            .vehicle(vehicleID)
        )
        XCTAssertFalse(identifier.contains("VIN"))
        XCTAssertFalse(identifier.contains("31.2304"))
        XCTAssertNil(PTMotoSpotlightIdentifier.destination(for: "vehicle:not-a-uuid"))
        XCTAssertNil(PTMotoSpotlightIdentifier.destination(for: "unknown:value"))
    }

    // EN: Narrative fallback is deterministic and consumes every format argument.
    // ES: El respaldo narrativo es determinista y consume todos los argumentos de formato.
    // 中文：骑行叙事回退结果是确定性的，并且会消费全部格式化参数。
    @MainActor
    func testRideNarrativeFallbackHasNoUnresolvedPlaceholders() {
        let summary = PTRideStorySummary(
            startTime: Date(timeIntervalSince1970: 1_700_000_000),
            endTime: Date(timeIntervalSince1970: 1_700_001_800),
            durationMinutes: 30,
            distanceKm: 12.5,
            averageSpeedKmh: 30,
            maxSpeedKmh: 80,
            maximumLeanAngle: 25,
            elevationGainMeters: 10,
            elevationLossMeters: 5,
            idleTimeSeconds: 30,
            best0To100Time: nil,
            eventCount: 2,
            offRoadEventCount: 0,
            eventBreakdown: ["highLean": 2],
            hasGPX: true
        )

        let narrative = PTRideNarrativeService.fallback(for: summary)

        XCTAssertFalse(narrative.contains("%@"))
        XCTAssertFalse(narrative.contains("%d"))
        XCTAssertFalse(narrative.isEmpty)
    }

    // EN: Ride analysis must derive trustworthy facts from the persisted report and omit private route data when shared.
    // ES: El análisis debe derivar datos fiables del informe persistido y omitir la ruta privada al compartirlo.
    // 中文：骑行分析必须从已保存报告计算可信事实，分享时不能包含私有路线数据。
    func testRideAnalysisCalculatesFactsAndRedactsRouteData() throws {
        let report = makeTripReport(start: Date(timeIntervalSince1970: 1_700_000_000))
        let snapshot = PTRideAnalysisBuilder.make(report: report, comparisonPool: [report])

        XCTAssertEqual(snapshot.durationSeconds, 1_800, accuracy: 0.001)
        XCTAssertEqual(snapshot.movingTimeSeconds, 1_770, accuracy: 0.001)
        XCTAssertEqual(snapshot.idleRatio, 1.0 / 60.0, accuracy: 0.0001)
        XCTAssertEqual(snapshot.distanceKm, 12.5, accuracy: 0.001)
        XCTAssertEqual(snapshot.maxLeanLeftDegrees, 25, accuracy: 0.001)
        XCTAssertEqual(snapshot.maxLeanRightDegrees, 20, accuracy: 0.001)
        XCTAssertEqual(snapshot.maxLeanDifferenceDegrees, 5, accuracy: 0.001)
        XCTAssertEqual(snapshot.maxBrakingG, 0.5, accuracy: 0.001)
        XCTAssertEqual(snapshot.averageRpm ?? 0, 3_000, accuracy: 0.001)
        XCTAssertEqual(snapshot.altitudeGainMeters, 10, accuracy: 0.001)
        XCTAssertEqual(snapshot.altitudeLossMeters, 5, accuracy: 0.001)
        XCTAssertEqual(snapshot.eventCount, 1)
        XCTAssertEqual(snapshot.events.first?.titleKey, "ride_replay_event_high_lean")

        let encoded = try JSONEncoder().encode(snapshot)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(json.contains("31.2304"))
        XCTAssertFalse(json.contains("vehicleID"))
        XCTAssertFalse(json.contains("gpxFileName"))
    }

    // EN: Comparisons use only the same motorcycle's previous ten valid rides and stay hidden until three exist.
    // ES: Las comparaciones usan solo las diez rutas válidas anteriores de la misma moto y permanecen ocultas hasta tener tres.
    // 中文：对比只使用同一辆车最近十次有效骑行，不足三次时隐藏对比结果。
    func testRideAnalysisComparesSameVehicleHistoryOnly() {
        let vehicleID = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let history = (0..<3).map { index in
            makeTripReport(
                start: base.addingTimeInterval(TimeInterval(index * 3_600)),
                distanceKm: Double(10 + index),
                vehicleID: vehicleID,
                id: "history-\(index)"
            )
        }
        let unrelated = makeTripReport(
            start: base.addingTimeInterval(1_000),
            distanceKm: 99,
            vehicleID: UUID(),
            id: "unrelated"
        )
        let current = makeTripReport(
            start: base.addingTimeInterval(14_400),
            distanceKm: 20,
            vehicleID: vehicleID,
            id: "current"
        )

        let snapshot = PTRideAnalysisBuilder.make(
            report: current,
            comparisonPool: [current, unrelated] + history
        )

        XCTAssertEqual(snapshot.comparisons.count, 6)
        XCTAssertTrue(snapshot.comparisons.allSatisfy { $0.sampleCount == 3 })
        XCTAssertEqual(
            snapshot.comparisons.first(where: { $0.metricKey == PTRideAnalysisMetricKey.distance })?.historicalAverage ?? 0,
            11,
            accuracy: 0.001
        )

        let insufficient = PTRideAnalysisBuilder.make(
            report: current,
            comparisonPool: [current] + history.prefix(2)
        )
        XCTAssertTrue(insufficient.comparisons.isEmpty)
    }

    // EN: Chart downsampling must be bounded, aligned and preserve finite extrema from every trace.
    // ES: El muestreo de gráficos debe estar limitado, alineado y conservar los extremos finitos de cada traza.
    // 中文：图表降采样必须有上限、保持对齐，并保留每条轨迹的有限极值。
    func testRideAnalysisDownsamplerPreservesExtremaWithinLimit() {
        let first = (0..<2_000).map { Double($0) }
        let second = (0..<2_000).map { index in index == 1_234 ? -50.0 : 0.0 }
        let indices = PTRideAnalysisDownsampler.commonIndices(for: [first, second], maximumCount: 600)

        XCTAssertLessThanOrEqual(indices.count, 600)
        XCTAssertEqual(indices.first, 0)
        XCTAssertEqual(indices.last, 1_999)
        XCTAssertTrue(indices.contains(1_234))
        XCTAssertTrue(PTRideAnalysisDownsampler.values(first, at: indices, referenceCount: 2_000).count <= 600)
    }

    // EN: Alarm records must preserve their delivery state and calculate countdown fire dates deterministically.
    // ES: Los registros de alarma deben conservar su estado de entrega y calcular de forma determinista la fecha de disparo.
    // 中文：提醒记录必须保留投递状态，并且能稳定计算倒计时触发时间。
    func testMotoAlarmRecordCodableRoundTripAndTiming() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let fixed = PTMotoAlarmRecord(
            id: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            kind: .departure,
            timing: .fixed(start.addingTimeInterval(3_600)),
            title: "Leave for the ride",
            vehicleID: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"),
            delivery: .notificationFallback
        )
        let restored = try JSONDecoder().decode(
            PTMotoAlarmRecord.self,
            from: JSONEncoder().encode(fixed)
        )

        XCTAssertEqual(restored, fixed)
        XCTAssertEqual(restored.fireDate, start.addingTimeInterval(3_600))
        XCTAssertFalse(restored.isCountdown)

        let countdown = PTMotoAlarmRecord(
            kind: .rideBreak,
            timing: .countdown(startedAt: start, duration: 1_800),
            title: "Take a break",
            delivery: .alarmKit,
            state: .countdown
        )
        XCTAssertEqual(countdown.fireDate, start.addingTimeInterval(1_800))
        XCTAssertEqual(countdown.timing.duration, 1_800)
        XCTAssertTrue(countdown.isCountdown)
    }

    // EN: LiDAR sampling must separate the three regions and reject low-confidence depth values.
    // ES: El muestreo LiDAR debe separar las tres zonas y rechazar profundidades de baja confianza.
    // 中文：LiDAR 采样必须分离三个区域，并拒绝低置信度深度值。
    func testLiDARDepthAnalyzerSeparatesZonesAndFiltersConfidence() throws {
        let depth = try makeFloatPixelBuffer(width: 30, height: 10) { x, _ in
            switch x {
            case 0..<10: return 2.0
            case 10..<20: return 0.8
            default: return 3.0
            }
        }
        let regions: [PTLiDARZone: CGRect] = [
            .left: CGRect(x: 0, y: 0, width: 1.0 / 3.0, height: 1),
            .center: CGRect(x: 1.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 1),
            .right: CGRect(x: 2.0 / 3.0, y: 0, width: 1.0 / 3.0, height: 1)
        ]

        let readings = PTLiDARDepthAnalyzer.analyze(depthMap: depth, confidenceMap: nil, regions: regions)
        XCTAssertEqual(readings.count, 3)
        XCTAssertEqual(readings.first { $0.zone == .left }?.distanceMeters ?? 0, 2, accuracy: 0.001)
        XCTAssertEqual(readings.first { $0.zone == .center }?.distanceMeters ?? 0, 0.8, accuracy: 0.001)
        XCTAssertEqual(readings.first { $0.zone == .right }?.distanceMeters ?? 0, 3, accuracy: 0.001)

        let lowConfidence = try makeBytePixelBuffer(width: 30, height: 10) { _, _ in
            UInt8(ARConfidenceLevel.low.rawValue)
        }
        let filteredReadings = PTLiDARDepthAnalyzer.analyze(
            depthMap: depth,
            confidenceMap: lowConfidence,
            regions: regions
        )
        XCTAssertEqual(filteredReadings.count, 3)
        XCTAssertTrue(filteredReadings.allSatisfy { $0.distanceMeters == nil })
    }

    // EN: The mounted gate must use entry/exit hysteresis and reject stale vehicle speed.
    // ES: La puerta montada debe usar histéresis de entrada/salida y rechazar velocidad obsoleta.
    // 中文：安装模式门禁必须使用进入/退出滞回，并拒绝过期车速。
    func testLiDARRidingSpeedGateUsesHysteresisAndFreshness() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var gate = PTLiDARRidingSpeedGate()

        var result = gate.update(
            sample: PTLiDARSpeedSample(speedKmh: 9, source: .dashboard, timestamp: now),
            now: now,
            entrySpeedKmh: 8,
            maximumSpeedKmh: 10
        )
        XCTAssertFalse(result.isArmed)
        XCTAssertEqual(result.reason, .speedHysteresis)

        result = gate.update(
            sample: PTLiDARSpeedSample(speedKmh: 8, source: .dashboard, timestamp: now),
            now: now,
            entrySpeedKmh: 8,
            maximumSpeedKmh: 10
        )
        XCTAssertTrue(result.isArmed)
        XCTAssertEqual(result.state, .armed)

        result = gate.update(
            sample: PTLiDARSpeedSample(speedKmh: 9.5, source: .dashboard, timestamp: now),
            now: now,
            entrySpeedKmh: 8,
            maximumSpeedKmh: 10
        )
        XCTAssertTrue(result.isArmed)

        result = gate.update(
            sample: PTLiDARSpeedSample(speedKmh: 10.1, source: .dashboard, timestamp: now),
            now: now,
            entrySpeedKmh: 8,
            maximumSpeedKmh: 10
        )
        XCTAssertFalse(result.isArmed)
        XCTAssertEqual(result.reason, .speedTooHigh)

        result = gate.update(
            sample: PTLiDARSpeedSample(speedKmh: 8, source: .dashboard, timestamp: now.addingTimeInterval(-2.1)),
            now: now,
            entrySpeedKmh: 8,
            maximumSpeedKmh: 10
        )
        XCTAssertFalse(result.isArmed)
        XCTAssertEqual(result.reason, .speedStale)
    }

    // EN: LiDAR measurement storage is bounded and exports data without losing zone values.
    // ES: El almacenamiento de mediciones LiDAR está limitado y exporta los valores de las zonas.
    // 中文：LiDAR 测量存储有数量上限，导出时不能丢失区域数值。
    @MainActor
    func testLiDARMeasurementStoreIsBoundedAndExportable() throws {
        let suiteName = "PTLiDARMeasurementTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let store = PTLiDARMeasurementStore(userDefaults: userDefaults)
        let snapshot = PTLiDARProximitySnapshot(
            mode: .garageMeasure,
            state: .running,
            readings: [
                PTLiDARZoneReading(zone: .left, distanceMeters: 1.2, confidence: .medium, coverage: 0.8),
                PTLiDARZoneReading(zone: .center, distanceMeters: 0.7, confidence: .high, coverage: 0.9),
                PTLiDARZoneReading(zone: .right, distanceMeters: nil, confidence: .unavailable, coverage: 0.1)
            ]
        )
        for index in 0..<(PTLiDARMeasurementStore.maximumRecordCount + 1) {
            XCTAssertNotNil(store.save(snapshot: snapshot, note: "row,\(index)"))
        }

        XCTAssertEqual(store.measurements.count, PTLiDARMeasurementStore.maximumRecordCount)
        let csvURL = try store.exportURL(format: .csv)
        let csv = try String(contentsOf: csvURL, encoding: .utf8)
        XCTAssertTrue(csv.contains("distanceMeters"))
        XCTAssertTrue(csv.contains("row,100"))
        XCTAssertFalse(csv.contains("row,0"))
        try FileManager.default.removeItem(at: csvURL)
    }

    // EN: Garage records must stay attached to the selected motorcycle and survive a document reload.
    // ES: Los registros del garaje deben permanecer vinculados a la motocicleta seleccionada y sobrevivir a una recarga.
    // 中文：车库记录必须始终归属于当前摩托车，并且重新加载文档后仍然存在。
    @MainActor
    func testMotorcycleGaragePersistsVehicleOwnedRecords() throws {
        let suiteName = "PTMotorcycleGarageTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let store = PTMotorcycleGarageStore(userDefaults: userDefaults)
        let firstVehicleID = try XCTUnwrap(store.currentVehicle?.id)
        let secondVehicle = try XCTUnwrap(
            store.createVehicle(
                name: "Track Bike",
                brand: "Peugeot",
                model: "XP400 GT",
                odometerKm: 120
            )
        )

        XCTAssertEqual(store.currentVehicle?.id, secondVehicle.id)
        XCTAssertNotNil(store.addMaintenance(title: "Oil change", mileageKm: 120))
        XCTAssertNotNil(store.addPart(name: "Front tire", mileageKm: 120))
        XCTAssertTrue(
            store.addDiagnosticReport(
                PTGarageDiagnosticReport(
                    vin: "VF3TEST",
                    didResults: [
                        PTGarageDIDRecord(
                            did: "F190",
                            rawResponse: "62F190",
                            payloadHex: "56463354455354",
                            decodedText: "VF3TEST",
                            status: PTOBDReadStatus.success.rawValue
                        )
                    ]
                )
            )
        )
        XCTAssertTrue(store.deleteVehicle(id: firstVehicleID))

        let restoredStore = PTMotorcycleGarageStore(userDefaults: userDefaults)
        let restoredVehicle = try XCTUnwrap(restoredStore.currentVehicle)
        XCTAssertEqual(restoredVehicle.name, "Track Bike")
        XCTAssertEqual(restoredVehicle.maintenanceRecords.count, 1)
        XCTAssertEqual(restoredVehicle.parts.count, 1)
        XCTAssertEqual(restoredVehicle.diagnosticReports.first?.successfulDIDCount, 1)
    }

    // EN: Build 45 garage additions must round-trip while profiles saved before them still decode safely.
    // ES: Las ampliaciones del garaje de Build 45 deben conservarse y los perfiles anteriores deben seguir decodificando.
    // 中文：Build45 新增的车库字段必须可往返保存，旧版本档案也必须安全解码。
    func testGarageTireProfileAndMaintenancePartsRoundTrip() throws {
        let partID = UUID()
        let profile = PTGarageTireSuspensionProfile(
            frontTireBrand: "Michelin",
            frontTireModel: "Road 6",
            frontTireSize: "120/70 R15",
            rearTireBrand: "Michelin",
            rearTireModel: "Road 6",
            rearTireSize: "160/60 R15",
            coldFrontPressure: 2.2,
            coldRearPressure: 2.4,
            hotFrontPressure: 2.3,
            hotRearPressure: 2.5,
            pressureUnit: "psi",
            loadScenario: "Two-up",
            frontPreload: "3",
            frontRebound: "2 clicks",
            frontCompression: "1 click",
            rearPreload: "5",
            rearRebound: "4 clicks",
            rearCompression: "2 clicks",
            odometerKm: 12_345,
            notes: "Cold tires before a long ride"
        )
        let restoredProfile = try JSONDecoder().decode(
            PTGarageTireSuspensionProfile.self,
            from: JSONEncoder().encode(profile)
        )
        XCTAssertEqual(restoredProfile, profile)

        let maintenance = PTGarageMaintenanceRecord(
            title: "Tire inspection",
            mileageKm: 12_345,
            associatedPartIDs: [partID]
        )
        let restoredMaintenance = try JSONDecoder().decode(
            PTGarageMaintenanceRecord.self,
            from: JSONEncoder().encode(maintenance)
        )
        XCTAssertEqual(restoredMaintenance.associatedPartIDs, [partID])

        let legacyJSON = ""
            + "{\"frontTireSize\":\"120/70 R15\",\"rearTireSize\":\"160/60 R15\","
            + "\"coldFrontPressure\":2.2,\"coldRearPressure\":2.4,\"pressureUnit\":\"bar\"}"
        let legacyData = Data(legacyJSON.utf8)
        let legacyProfile = try JSONDecoder().decode(PTGarageTireSuspensionProfile.self, from: legacyData)
        XCTAssertNil(legacyProfile.odometerKm)
        XCTAssertTrue(legacyProfile.notes.isEmpty)
        XCTAssertEqual(legacyProfile.frontTireSize, "120/70 R15")
    }

    // EN: Maintenance warning distances must belong to each vehicle and keep the legacy active-vehicle value in sync.
    // ES: Las distancias de aviso deben pertenecer a cada vehículo y mantener sincronizado el valor antiguo del vehículo activo.
    // 中文：保养预警里程必须归属于每辆车，并同步旧的当前车辆设置。
    @MainActor
    func testMaintenanceWarningDistanceIsVehicleOwned() throws {
        let originalLegacyValue = PTMotoUserDefaultStruct.PTMotoSafteyMileValue
        defer { PTMotoUserDefaultStruct.PTMotoSafteyMileValue = originalLegacyValue }

        PTMotoUserDefaultStruct.PTMotoSafteyMileValue = 1_250
        let suiteName = "PTMaintenanceWarningTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let legacyVehicle = PTMotorcycleProfile(name: "Legacy Bike")
        let legacyDocument = PTMotorcycleGarageDocument(
            schemaVersion: 1,
            selectedVehicleID: legacyVehicle.id,
            vehicles: [legacyVehicle]
        )
        userDefaults.set(try JSONEncoder().encode(legacyDocument), forKey: PTMotorcycleGarageStore.storageKey)

        let store = PTMotorcycleGarageStore(userDefaults: userDefaults)
        let firstVehicleID = legacyVehicle.id
        XCTAssertEqual(store.currentMaintenanceWarningDistanceKm, 1_250)

        let secondVehicle = try XCTUnwrap(
            store.createVehicle(name: "Touring Bike", brand: "Peugeot", model: "XP400 GT")
        )
        XCTAssertEqual(store.currentMaintenanceWarningDistanceKm, PTMotorcycleGarageStore.defaultMaintenanceWarningDistanceKm)

        XCTAssertTrue(store.updateMaintenanceWarningDistance(600, vehicleID: firstVehicleID))
        XCTAssertEqual(store.currentMaintenanceWarningDistanceKm, PTMotorcycleGarageStore.defaultMaintenanceWarningDistanceKm)

        XCTAssertTrue(store.selectVehicle(id: firstVehicleID))
        XCTAssertEqual(store.currentMaintenanceWarningDistanceKm, 600)
        XCTAssertEqual(PTMotoUserDefaultStruct.PTMotoSafteyMileValue, 600)
        XCTAssertFalse(store.updateMaintenanceWarningDistance(0))

        let restoredStore = PTMotorcycleGarageStore(userDefaults: userDefaults)
        XCTAssertEqual(restoredStore.currentVehicle?.id, firstVehicleID)
        XCTAssertEqual(restoredStore.currentMaintenanceWarningDistanceKm, 600)
        XCTAssertEqual(restoredStore.vehicles.first(where: { $0.id == secondVehicle.id })?.maintenanceWarningDistanceKm,
                       PTMotorcycleGarageStore.defaultMaintenanceWarningDistanceKm)
    }

    // EN: Dashboard identity matching must prefer the reported serial and reject cross-vehicle conflicts.
    // ES: La coincidencia de identidad debe preferir el número de serie e impedir conflictos entre motocicletas.
    // 中文：仪表身份匹配必须优先使用序列号，并拒绝跨车辆身份冲突。
    @MainActor
    func testDashboardIdentityResolutionUsesSerialPrecedence() throws {
        let suiteName = "PTDashboardIdentityTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let store = PTMotorcycleGarageStore(userDefaults: userDefaults)
        let firstVehicle = try XCTUnwrap(store.currentVehicle)
        let secondVehicle = try XCTUnwrap(
            store.createVehicle(name: "Second Bike", brand: "Peugeot", model: "XP400 GT")
        )
        let firstCentralID = UUID()
        let secondCentralID = UUID()
        let firstIdentity = PTDashboardConnectionIdentity(
            centralIdentifier: firstCentralID,
            reportedSerialNumber: " serial-a "
        )
        let secondIdentity = PTDashboardConnectionIdentity(
            centralIdentifier: secondCentralID,
            reportedSerialNumber: "SERIAL-B"
        )

        XCTAssertTrue(store.bindDashboardIdentity(firstIdentity, to: firstVehicle.id))
        XCTAssertTrue(store.bindDashboardIdentity(secondIdentity, to: secondVehicle.id))
        XCTAssertEqual(
            store.resolveDashboardIdentity(
                PTDashboardConnectionIdentity(
                    centralIdentifier: secondCentralID,
                    reportedSerialNumber: "SERIAL-A"
                )
            ),
            .conflict
        )
        XCTAssertEqual(
            store.resolveDashboardIdentity(
                PTDashboardConnectionIdentity(reportedSerialNumber: "serial-a")
            ),
            .matched(firstVehicle.id)
        )
        XCTAssertEqual(
            store.resolveDashboardIdentity(
                PTDashboardConnectionIdentity(centralIdentifier: firstCentralID)
            ),
            .matched(firstVehicle.id)
        )
    }

    // EN: A UUID-only first connection may wait for a serial and then claim only the unbound selected profile.
    // ES: Una primera conexión solo con UUID puede esperar el número de serie y reclamar únicamente el perfil seleccionado sin vínculo.
    // 中文：首次仅有 UUID 的连接可以等待序列号，但只能候选当前未绑定的车辆档案。
    @MainActor
    func testDashboardIdentityCandidateAndExplicitReassignment() throws {
        let suiteName = "PTDashboardCandidateTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let store = PTMotorcycleGarageStore(userDefaults: userDefaults)
        let firstVehicle = try XCTUnwrap(store.currentVehicle)
        let secondVehicle = try XCTUnwrap(
            store.createVehicle(name: "Second Bike", brand: "Peugeot", model: "XP400 GT")
        )
        let identity = PTDashboardConnectionIdentity(centralIdentifier: UUID())

        XCTAssertEqual(
            store.resolveDashboardIdentity(identity, preferredVehicleID: secondVehicle.id),
            .candidate(secondVehicle.id)
        )
        XCTAssertTrue(store.bindDashboardIdentity(identity, to: secondVehicle.id))
        XCTAssertTrue(
            store.reassignDashboardIdentity(
                PTDashboardConnectionIdentity(
                    centralIdentifier: identity.centralIdentifier,
                    reportedSerialNumber: "SERIAL-SECOND"
                ),
                to: firstVehicle.id
            )
        )
        XCTAssertNil(store.vehicle(id: secondVehicle.id)?.dashboardBLEIdentifier)
        XCTAssertEqual(store.vehicle(id: firstVehicle.id)?.dashboardSerialNumber, "SERIAL-SECOND")
    }

    // EN: Dashboard persistence must retain the highest odometer while accepting newer maintenance values.
    // ES: La persistencia debe conservar el odómetro más alto y aceptar valores de mantenimiento nuevos.
    // 中文：仪表持久化必须保留较高里程，同时接受更新的保养数据。
    @MainActor
    func testDashboardSnapshotIsMonotonicAndVehicleOwned() throws {
        let suiteName = "PTDashboardSnapshotTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let store = PTMotorcycleGarageStore(userDefaults: userDefaults)
        let vehicleID = try XCTUnwrap(store.currentVehicle?.id)
        let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
        let firstSnapshot = PTGarageDashboardSnapshot(
            odometerKm: 12_000,
            maintenanceDistanceKm: 2_000,
            maintenanceFlag: 0,
            capturedAt: firstDate
        )

        XCTAssertEqual(store.applyDashboardSnapshot(firstSnapshot, to: vehicleID), .updated)
        let secondSnapshot = PTGarageDashboardSnapshot(
            odometerKm: 11_999,
            maintenanceDistanceKm: 1_000,
            maintenanceFlag: 1,
            capturedAt: firstDate.addingTimeInterval(60)
        )
        XCTAssertEqual(store.applyDashboardSnapshot(secondSnapshot, to: vehicleID), .updated)
        XCTAssertEqual(store.vehicle(id: vehicleID)?.odometerKm, 12_000)
        XCTAssertEqual(store.vehicle(id: vehicleID)?.dashboardMaintenanceDistanceKm, 1_000)
        XCTAssertEqual(store.vehicle(id: vehicleID)?.dashboardMaintenanceFlag, 1)

        let unchangedSnapshot = PTGarageDashboardSnapshot(
            odometerKm: 11_999,
            maintenanceDistanceKm: 1_000,
            maintenanceFlag: 1,
            capturedAt: firstDate.addingTimeInterval(120)
        )
        XCTAssertEqual(store.applyDashboardSnapshot(unchangedSnapshot, to: vehicleID), .unchanged)
        XCTAssertEqual(store.vehicle(id: vehicleID)?.lastDashboardSyncAt, secondSnapshot.capturedAt)
    }

    // EN: Mock odometer data must not replace a real value, while real data can correct a previous mock value.
    // ES: El odómetro simulado no debe reemplazar un valor real, pero el valor real puede corregir uno simulado anterior.
    // 中文：模拟里程不能覆盖真实里程，但真实数据可以纠正之前保存的模拟里程。
    @MainActor
    func testMockOdometerCannotOverrideRealValue() throws {
        let realSuiteName = "PTMockOdometerProtectionTests.real.\(UUID().uuidString)"
        let realDefaults = try XCTUnwrap(UserDefaults(suiteName: realSuiteName))
        defer { realDefaults.removePersistentDomain(forName: realSuiteName) }

        let realStore = PTMotorcycleGarageStore(userDefaults: realDefaults)
        let realVehicleID = try XCTUnwrap(realStore.currentVehicle?.id)
        XCTAssertTrue(realStore.updateOdometer(9_998, vehicleID: realVehicleID))

        let mockSnapshot = PTGarageDashboardSnapshot(
            odometerKm: 15_800,
            source: .mock
        )
        XCTAssertEqual(realStore.applyDashboardSnapshot(mockSnapshot, to: realVehicleID), .unchanged)
        XCTAssertEqual(realStore.vehicle(id: realVehicleID)?.odometerKm, 9_998)

        let lowerMockSnapshot = PTGarageDashboardSnapshot(
            odometerKm: 1,
            source: .mock
        )

        let legacySuiteName = "PTMockOdometerProtectionTests.legacy.\(UUID().uuidString)"
        let legacyDefaults = try XCTUnwrap(UserDefaults(suiteName: legacySuiteName))
        defer { legacyDefaults.removePersistentDomain(forName: legacySuiteName) }
        let legacyVehicle = PTMotorcycleProfile(
            name: "Legacy Mock Bike",
            odometerKm: 15_800,
            odometerSource: nil,
            lastDashboardSyncAt: Date()
        )
        let legacyDocument = PTMotorcycleGarageDocument(
            schemaVersion: PTMotorcycleGarageStore.currentSchemaVersion,
            selectedVehicleID: legacyVehicle.id,
            vehicles: [legacyVehicle]
        )
        legacyDefaults.set(
            try JSONEncoder().encode(legacyDocument),
            forKey: PTMotorcycleGarageStore.storageKey
        )
        let legacyStore = PTMotorcycleGarageStore(userDefaults: legacyDefaults)
        XCTAssertEqual(legacyStore.applyDashboardSnapshot(lowerMockSnapshot, to: legacyVehicle.id), .updated)
        XCTAssertEqual(legacyStore.vehicle(id: legacyVehicle.id)?.odometerKm, 1)

        let mockSuiteName = "PTMockOdometerProtectionTests.mock.\(UUID().uuidString)"
        let mockDefaults = try XCTUnwrap(UserDefaults(suiteName: mockSuiteName))
        defer { mockDefaults.removePersistentDomain(forName: mockSuiteName) }

        let mockStore = PTMotorcycleGarageStore(userDefaults: mockDefaults)
        let mockVehicleID = try XCTUnwrap(mockStore.currentVehicle?.id)
        XCTAssertEqual(mockStore.applyDashboardSnapshot(mockSnapshot, to: mockVehicleID), .updated)
        XCTAssertEqual(mockStore.vehicle(id: mockVehicleID)?.odometerKm, 15_800)

        XCTAssertEqual(mockStore.applyDashboardSnapshot(lowerMockSnapshot, to: mockVehicleID), .updated)
        XCTAssertEqual(mockStore.vehicle(id: mockVehicleID)?.odometerKm, 1)

        let realSnapshot = PTGarageDashboardSnapshot(
            odometerKm: 9_998,
            source: .dashboard
        )
        XCTAssertEqual(mockStore.applyDashboardSnapshot(realSnapshot, to: mockVehicleID), .updated)
        XCTAssertEqual(mockStore.vehicle(id: mockVehicleID)?.odometerKm, 9_998)
    }

    // EN: Watch navigation context must round-trip without losing the maneuver identity used for haptics.
    // ES: El contexto de navegación del Watch debe conservar la identidad de maniobra usada por los hápticos.
    // 中文：Watch 导航上下文往返编码后，必须保留用于触觉去重的转向标识。
    func testWatchRideAssistantContextRoundTrip() throws {
        let source = PTWatchRideAssistantState(
            source: .roadbook,
            status: .active,
            routeName: "ADV Roadbook",
            instruction: "Turn right",
            maneuver: .right,
            maneuverIdentifier: "roadbook:demo:2",
            distanceToManeuverMeters: 80,
            distanceToDestinationMeters: 1_280,
            currentStep: 3,
            totalSteps: 12,
            updatedAt: Date()
        )

        let restored = try XCTUnwrap(PTWatchRideAssistantState(applicationContext: source.applicationContext))
        XCTAssertEqual(restored, source)
        XCTAssertEqual(PTWatchNavigationManeuver(dashboardCode: 12), .sharpLeft)
        XCTAssertEqual(PTWatchNavigationManeuver(dashboardCode: 44), .arrive)
        XCTAssertNotNil(restored.hapticIdentifier)
    }

    // EN: Parameterized dashboard localization must use the integer argument, not the variadic argument array itself.
    // ES: La localización parametrizada debe usar el entero, no el propio array de argumentos variádicos.
    // 中文：带参数的仪表盘本地化必须使用实际整数，不能把可变参数数组本身当成参数。
    func testParameterizedDashboardLocalizationUsesActualArgument() {
        let text = PTDashboardConfig.language(key: "ptt_ready_connect_count", 0)

        XCTAssertTrue(text.contains("0"), "Unexpected localized count text: \(text)")
    }

    // EN: A dashboard configuration is confirmed only when Data3 echoes all three requested values.
    // ES: Una configuración se confirma solo cuando Data3 devuelve los tres valores solicitados.
    // 中文：只有 Data3 回读三个目标值后，仪表配置才算确认成功。
    func testDashboardConfigurationExpectationMatchesData3Echo() {
        let expectation = PTDashboardConfigurationExpectation(
            color: .red,
            unit: .imperial,
            language: .spanish
        )
        let echoedData = PTDashboardData3(
            autonomyKm: 120,
            distToMaintenance: 500,
            colorMeasur: 0x88,
            language: 0x08
        )
        let mismatchedData = PTDashboardData3(
            autonomyKm: 120,
            distToMaintenance: 500,
            colorMeasur: 0x88,
            language: 0x02
        )

        XCTAssertTrue(expectation.matches(echoedData))
        XCTAssertFalse(expectation.matches(mismatchedData))
    }

    // EN: External routes must preserve legacy URLs while rejecting ambiguous parameters.
    // ES: Las rutas externas deben conservar las URL antiguas y rechazar parámetros ambiguos.
    // 中文：外部路由必须兼容旧 URL，同时拒绝含义不明确的参数。
    func testExternalRouteParsing() {
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://checkFuel")!),
            .checkFuel
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://action/openHUD")!),
            .openHUD
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://antiTheft?enable=true")!),
            .toggleAntiTheft(enable: true)
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://antiTheft?enable=false")!),
            .toggleAntiTheft(enable: false)
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://navigate?destination=%E7%8F%A0%E6%B1%9F%E6%96%B0%E5%9F%8E")!),
            .navigateTo(destination: "珠江新城")
        )
        let alarmID = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://openAlarms")!),
            .openAlarmCenter(id: nil)
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://openAlarms?id=AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!),
            .openAlarmCenter(id: alarmID)
        )

        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://antiTheft")!),
            .unknown
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://antiTheft?enable=maybe")!),
            .unknown
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://navigate?destination=%0A")!),
            .unknown
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://navigate?destination=%20%20")!),
            .unknown
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://openAlarms?id=not-a-uuid")!),
            .unknown
        )
        XCTAssertNil(PTRoutingManager.parse(url: URL(string: "other://checkFuel")!))
    }

    // EN: Every documented URL example must remain accepted by the production parser.
    // ES: Cada ejemplo de URL documentado debe seguir siendo aceptado por el analizador de producción.
    // 中文：说明页中的每个 URL 示例都必须继续被正式解析器接受。
    func testAutomationGuideCatalogMatchesExternalRoutes() throws {
        XCTAssertEqual(PTAutomationGuideCatalog.intentItems.count, 8)
        XCTAssertEqual(PTAutomationGuideCatalog.schemeItems.count, 7)

        for item in PTAutomationGuideCatalog.schemeItems {
            for example in item.examples {
                let url = try XCTUnwrap(URL(string: example), "Invalid documented URL: \(example)")
                let action = try XCTUnwrap(
                    PTRoutingManager.parse(url: url),
                    "Documented URL was not recognized: \(example)"
                )
                XCTAssertNotEqual(action, .unknown, "Documented URL was rejected: \(example)")
            }
        }

        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://antiTheft?enable=true")!),
            .toggleAntiTheft(enable: true)
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://antiTheft?enable=false")!),
            .toggleAntiTheft(enable: false)
        )
        XCTAssertEqual(
            PTRoutingManager.parse(url: URL(string: "xp400://navigate?destination=%E7%8F%A0%E6%B1%9F%E6%96%B0%E5%9F%8E")!),
            .navigateTo(destination: "珠江新城")
        )
    }

    // EN: The ride cockpit must prefer the dashboard range and never invent a tank profile.
    // ES: El cockpit debe preferir la autonomía del tablero y nunca inventar un perfil del depósito.
    // 中文：骑行座舱必须优先使用仪表续航，不能擅自猜测油箱参数。
    func testRideRangeAndMaintenanceCalculations() {
        let dashboardRange = PTRideRangeEstimator.estimate(
            dashboardAutonomyKm: 123.4,
            fuelLevelPercent: 20,
            averageConsumptionLitersPer100Km: 4
        )
        XCTAssertEqual(dashboardRange?.source, .dashboard)
        XCTAssertEqual(dashboardRange?.remainingKm ?? -1, 123.4, accuracy: 0.001)

        let estimatedRange = PTRideRangeEstimator.estimate(
            dashboardAutonomyKm: nil,
            fuelLevelPercent: 50,
            averageConsumptionLitersPer100Km: 5,
            tankCapacityLiters: 10,
            reservePercent: 10
        )
        XCTAssertEqual(estimatedRange?.source, .estimated)
        XCTAssertEqual(estimatedRange?.remainingKm ?? -1, 80, accuracy: 0.001)

        let dueSoon = PTRideMaintenanceAdvisor.advise(
            distanceToMaintenanceKm: 300,
            rawMaintenanceFlag: 0
        )
        XCTAssertEqual(dueSoon.state, .dueSoon)

        let required = PTRideMaintenanceAdvisor.advise(
            distanceToMaintenanceKm: 2_000,
            rawMaintenanceFlag: 0x20
        )
        XCTAssertEqual(required.state, .required)

        let exactThreshold = PTRideMaintenanceAdvisor.advise(
            distanceToMaintenanceKm: 2_500,
            rawMaintenanceFlag: 0,
            warningThresholdKm: 2_500
        )
        XCTAssertEqual(exactThreshold.state, .dueSoon)

        let outsideThreshold = PTRideMaintenanceAdvisor.advise(
            distanceToMaintenanceKm: 2_501,
            rawMaintenanceFlag: 0,
            warningThresholdKm: 2_500
        )
        XCTAssertEqual(outsideThreshold.state, .normal)

        let unrelatedFlag = PTRideMaintenanceAdvisor.advise(
            distanceToMaintenanceKm: 2_000,
            rawMaintenanceFlag: 0x01,
            warningThresholdKm: 2_500
        )
        XCTAssertEqual(unrelatedFlag.state, .dueSoon)

        let unavailableDistance = PTRideMaintenanceAdvisor.advise(
            distanceToMaintenanceKm: 0,
            rawMaintenanceFlag: 0,
            warningThresholdKm: 2_500
        )
        XCTAssertEqual(unavailableDistance.state, .unknown)
    }

    // EN: Range history must weight consumption by distance and reject an empty sample window.
    // ES: El historial de autonomía debe ponderar el consumo por distancia y rechazar una ventana vacía.
    // 中文：续航历史必须按距离加权油耗，并拒绝空的样本窗口。
    func testRangeHistoryWeightsDistanceAndBoundsSamples() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let shortTrip = makeTripReport(start: start, distanceKm: 5, avgConsumption: 3)
        let longTrip = makeTripReport(start: start.addingTimeInterval(3_600), distanceKm: 15, avgConsumption: 5)

        let estimate = PTRideRangeEstimator.weightedConsumption(
            from: [shortTrip, longTrip]
        )
        XCTAssertEqual(estimate?.litersPer100Km ?? -1, 4.5, accuracy: 0.001)
        XCTAssertEqual(estimate?.sampleCount, 2)
        XCTAssertEqual(estimate?.confidence ?? -1, 0.2, accuracy: 0.001)

        let limited = PTRideRangeEstimator.weightedConsumption(
            from: [shortTrip, longTrip],
            maximumTripCount: 1
        )
        XCTAssertEqual(limited?.litersPer100Km ?? -1, 3, accuracy: 0.001)
        XCTAssertNil(
            PTRideRangeEstimator.weightedConsumption(
                from: [shortTrip],
                maximumTripCount: 0
            )
        )
    }

    // EN: Black-box windows must stay bounded and preserve the available ride context.
    // ES: Las ventanas de la caja negra deben estar acotadas y conservar el contexto disponible.
    // 中文：黑匣子窗口必须有边界，并保留事件周围实际存在的行程上下文。
    func testRideBlackBoxBuildsBoundedEventWindow() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let event = PTRideBlackBoxEvent(
            rideStartTime: start,
            timestamp: start.addingTimeInterval(60),
            source: .manual,
            title: "manual",
            latitude: 31.2304,
            longitude: 121.4737
        )
        let points = [-60.0, 0.0, 30.0].map { offset in
            makeRoutePoint(timestamp: event.timestamp.addingTimeInterval(offset), brakingG: 0)
        }

        let clip = PTRideBlackBoxBuilder.makeClip(
            event: event,
            points: points,
            beforeSeconds: 60,
            afterSeconds: 30,
            createdAt: start
        )

        XCTAssertEqual(clip.points.count, 3)
        XCTAssertEqual(clip.availableBeforeSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(clip.availableAfterSeconds, 30, accuracy: 0.001)
        XCTAssertTrue(clip.hasCompleteRequestedWindow)
    }

    // EN: The local black-box repository must cap retained clips and keep cloud sync disabled.
    // ES: El repositorio local debe limitar los clips retenidos y mantener desactivada la nube.
    // 中文：本地黑匣子仓库必须限制保留数量，并保持关闭云端同步。
    func testRideBlackBoxStoreCapsLocalClips() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PTRideBlackBox-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let persistence = PTDataPersistenceActor(localDirectoryURL: directory)
        let store = PTRideBlackBoxStore(
            fileName: "blackbox.json",
            maximumClipCount: 1,
            persistence: persistence
        )
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let firstEvent = PTRideBlackBoxEvent(
            id: UUID(),
            rideStartTime: start,
            timestamp: start,
            source: .manual,
            title: "first",
            latitude: 31.2304,
            longitude: 121.4737
        )
        let secondEvent = PTRideBlackBoxEvent(
            id: UUID(),
            rideStartTime: start,
            timestamp: start.addingTimeInterval(1),
            source: .manual,
            title: "second",
            latitude: 31.2304,
            longitude: 121.4737
        )

        _ = try await store.append([
            PTRideBlackBoxBuilder.makeClip(event: firstEvent, points: []),
            PTRideBlackBoxBuilder.makeClip(event: secondEvent, points: [])
        ])
        let restored = try await store.load()

        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.event.title, "second")
        let localData = try await persistence.readData(
            fileName: "blackbox.json",
            restoreFromICloud: false
        )
        XCTAssertFalse(localData.isEmpty)
        let deletedCount = try await store.deleteClips(forRideStartTime: start)
        let clipsAfterDelete = try await store.load()
        XCTAssertEqual(deletedCount, 1)
        XCTAssertTrue(clipsAfterDelete.isEmpty)
    }

    // EN: A ride story must expose existing cornering, elevation and event data without guessing new vehicle metrics.
    // ES: La historia debe exponer los datos existentes de curvas, elevación y eventos sin inventar métricas.
    // 中文：行程故事必须展示已有的弯道、爬升和事件数据，不能猜测新车型指标。
    func testRideStorySummarizesExistingTelemetry() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let report = makeTripReport(start: start)
        let story = PTRideStoryBuilder.make(from: report)

        XCTAssertEqual(story.distanceKm, 12.5, accuracy: 0.001)
        XCTAssertEqual(story.averageSpeedKmh, 30, accuracy: 0.001)
        XCTAssertEqual(story.maximumLeanAngle, 25, accuracy: 0.001)
        XCTAssertEqual(story.elevationGainMeters, 10, accuracy: 0.001)
        XCTAssertEqual(story.elevationLossMeters, 5, accuracy: 0.001)
        XCTAssertEqual(story.eventCount, 1)
        XCTAssertEqual(story.eventBreakdown[PTRideReviewEventType.highLean.rawValue], 1)
    }

    // EN: Group safety must distinguish a stale position, a distant rider and a connected rider.
    // ES: La seguridad de grupo debe distinguir una posición obsoleta, un piloto lejano y uno conectado.
    // 中文：组队安全分析必须区分位置过期、成员过远和正常连接三种状态。
    func testRideGroupSafetyClassifiesPeerStates() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let local = PTRideCoordinate(latitude: 31.2304, longitude: 121.4737)
        let connected = PTRidePeerLocationSample(
            peerID: "connected",
            displayName: "Connected",
            coordinate: PTRideCoordinate(latitude: 31.2305, longitude: 121.4738),
            speedKmh: 30,
            course: 0,
            updatedAt: now
        )
        let stale = PTRidePeerLocationSample(
            peerID: "stale",
            displayName: "Stale",
            coordinate: local,
            speedKmh: 0,
            course: 0,
            updatedAt: now.addingTimeInterval(-20)
        )
        let snapshot = PTRideGroupSafetyAnalyzer.analyze(
            activePeerIDs: ["connected", "stale", "missing"],
            samples: ["connected": connected, "stale": stale],
            localCoordinate: local,
            now: now,
            policy: PTRideGroupSafetyPolicy(staleAfterSeconds: 15, tooFarDistanceMeters: 20)
        )

        XCTAssertEqual(snapshot.peers.first(where: { $0.peerID == "connected" })?.state, .tooFar)
        XCTAssertEqual(snapshot.peers.first(where: { $0.peerID == "stale" })?.state, .stale)
        XCTAssertEqual(snapshot.peers.first(where: { $0.peerID == "missing" })?.state, .noLocation)
        XCTAssertEqual(snapshot.stalePeerCount, 1)
        XCTAssertEqual(snapshot.noLocationPeerCount, 1)
    }

    func testDiagnosticAddressNormalizesHeaders() {
        let address = PTOBDDiagnosticAddress(tx: " 7a0 ", rx: "7a8")

        XCTAssertEqual(address?.tx, "7A0")
        XCTAssertEqual(address?.rx, "7A8")
        XCTAssertNil(PTOBDDiagnosticAddress(tx: "70", rx: "7A8"))
        XCTAssertNil(PTOBDiagnosticAddress(tx: "800", rx: "808"))
        XCTAssertNil(PTOBDiagnosticAddress(tx: "18DAF110", rx: "FFFFFFFF"))
        XCTAssertNil(PTOBDiagnosticAddress(tx: "7A0", rx: "000007A8"))
        XCTAssertNotNil(PTOBDiagnosticAddress(tx: "18DAF110", rx: "18DAF118"))
    }

    // EN: Japanese and Russian must resolve staged copy instead of falling back to source Chinese.
    // ES: Japonés y ruso deben resolver el texto gradual en lugar de volver al chino de origen.
    // 中文：日语和俄语必须解析分阶段文案，不能回退到源中文。
    func testJapaneseAndRussianLocalizationFallback() {
        XCTAssertEqual(
            PTWidgetLocalized.string("garage_documents", languageIdentifier: "ja"),
            "車両書類"
        )
        XCTAssertEqual(
            PTWidgetLocalized.string("garage_documents", languageIdentifier: "ru"),
            "Документы мотоцикла"
        )
        XCTAssertEqual(
            PTWidgetLocalized.string("can_lab_capture_failed", languageIdentifier: "ja"),
            "キャプチャを開始できませんでした"
        )
        XCTAssertEqual(
            PTWidgetLocalized.string("can_lab_capture_failed", languageIdentifier: "ru"),
            "Не удалось начать захват"
        )
    }

    func testUDSPositiveAndNegativeResponses() throws {
        let address = try XCTUnwrap(PTOBDiagnosticAddress(tx: "7A0", rx: "7A8"))

        let positive = try PTUDSReadService.parseDIDResponse(
            address: address,
            did: "F190",
            response: "7A8 06 62 F1 90 31 32 33"
        )
        XCTAssertEqual(positive.status, .success)
        XCTAssertEqual(positive.payloadHex, "313233")

        let negative = try PTUDSReadService.parseDIDResponse(
            address: address,
            did: "F190",
            response: "7A8 03 7F 22 31"
        )
        XCTAssertEqual(negative.status, .negativeResponse)
        XCTAssertEqual(negative.negativeResponseCode, "31")
    }

    func testELM327RawMonitorPreservesDataByteThatLooksLikeDLC() {
        let recorder = PTCANRecorder.shared
        recorder.cancel()
        recorder.maxInMemoryFrames = 16
        recorder.start(name: "OBD-CAN-Parser-Test")
        recorder.append(
            rawLine: "7E8 06 41 0C 1A F8 00 00 00",
            timestamp: 1_700_000_000
        )

        let session = recorder.stop()

        XCTAssertEqual(session?.frames.count, 1)
        XCTAssertEqual(session?.frames.first?.header, "7E8")
        XCTAssertNil(session?.frames.first?.dlc)
        XCTAssertEqual(session?.frames.first?.dataHex, "06410C1AF8000000")
    }

    // EN: Explicit ELM327 DLC must be separated only when it is a one-digit token.
    // ES: El DLC explícito de ELM327 solo debe separarse cuando sea un token de un dígito.
    // 中文：只有一个十六进制字符的独立 token 才能被识别为显式 DLC。
    func testELM327ExplicitDLCAndSeparatedExtendedHeader() {
        let recorder = PTCANRecorder.shared
        recorder.cancel()
        recorder.maxInMemoryFrames = 16
        recorder.start(
            name: "OBD-CAN-Explicit-DLC-Test",
            monitorProfile: .rawDLC
        )
        recorder.append(
            rawLine: "7E8 8 06 41 00 BE 3E B8 13 00",
            timestamp: 1_700_000_001
        )
        recorder.append(
            rawLine: "18 DA F1 10 8 06 41 00 BE 3E B8 13 00",
            timestamp: 1_700_000_002
        )

        let session = recorder.stop()

        XCTAssertEqual(session?.frames.count, 2)
        XCTAssertEqual(session?.frames[0].header, "7E8")
        XCTAssertEqual(session?.frames[0].dlc, 8)
        XCTAssertEqual(session?.frames[0].dataHex, "064100BE3EB81300")
        XCTAssertEqual(session?.frames[1].header, "18DAF110")
        XCTAssertEqual(session?.frames[1].dlc, 8)
        XCTAssertEqual(session?.frames[1].dataHex, "064100BE3EB81300")
    }

    // EN: CAN header bounds and ISO-TP parsing must reject invalid frames without touching transport.
    // ES: Los límites del encabezado CAN y el análisis ISO-TP deben rechazar tramas inválidas sin tocar el transporte.
    // 中文：CAN Header 边界和 ISO-TP 解析必须拒绝非法报文，且不能触碰传输层。
    func testCANHeaderBoundsAndISOTransportPayload() throws {
        let recorder = PTCANRecorder.shared
        recorder.cancel()
        recorder.maxInMemoryFrames = 16
        recorder.start(name: "CAN-Bounds-Test")
        recorder.append(rawLine: "18DAF110 02 10 01", timestamp: 1_700_000_000)
        recorder.append(rawLine: "20000000 02 10 01", timestamp: 1_700_000_001)
        let session = recorder.stop()

        XCTAssertEqual(session?.frames.count, 1)
        XCTAssertEqual(session?.frames.first?.header, "18DAF110")

        let address = try XCTUnwrap(PTOBDDiagnosticAddress(tx: "7A0", rx: "7A8"))
        let response = "7E8100A62F19031323334\n7E82135363738"
        let result = try PTUDSReadService.parseDIDResponse(
            address: address,
            did: "F190",
            response: response
        )

        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.payloadHex, "3132333435363738")
        XCTAssertEqual(result.decodedText, "12345678")
    }

    func testCaptureDiffAndBitDiff() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let leftFrame = PTCANFrame(
            timestamp: date.timeIntervalSince1970,
            sequence: 1,
            direction: .rx,
            rawLine: "7E8 02 10 01",
            header: "7E8",
            dataHex: "1001",
            dlc: 2
        )
        let rightFrame = PTCANFrame(
            timestamp: date.timeIntervalSince1970 + 1,
            sequence: 1,
            direction: .rx,
            rawLine: "7E8 02 10 03",
            header: "7E8",
            dataHex: "1003",
            dlc: 2
        )

        let left = PTCANCaptureSession(
            id: UUID(),
            name: "左侧",
            startedAt: date,
            endedAt: date.addingTimeInterval(1),
            filterHeader: nil,
            frames: [leftFrame]
        )
        let right = PTCANCaptureSession(
            id: UUID(),
            name: "右侧",
            startedAt: date,
            endedAt: date.addingTimeInterval(1),
            filterHeader: nil,
            frames: [rightFrame]
        )

        let captureDiff = PTCANCaptureAnalyzer.diff(left: left, right: right)
        let payloadDiff = PTCANCaptureAnalyzer.byteDiff(left: left, right: right)

        XCTAssertEqual(captureDiff.deltas.first?.kind, .changed)
        XCTAssertEqual(payloadDiff.first?.changedByteCount, 1)
        XCTAssertEqual(payloadDiff.first?.changedBitCount, 1)
    }

    // EN: Offline CAN recommendations must expose changing periodic IDs, and event analysis must find their windowed changes.
    // ES: Las recomendaciones CAN sin conexión deben mostrar IDs periódicos cambiantes y el análisis de eventos debe hallar sus cambios.
    // 中文：离线 CAN 推荐必须找出周期性变化的 ID，事件分析必须找出窗口内的变化。
    func testCANCandidateSignalsAndEventWindow() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let payloads = ["0100", "0101", "0100", "0101"].enumerated().map { index, payload in
            PTCANFrame(
                timestamp: date.timeIntervalSince1970 + Double(index),
                sequence: index + 1,
                direction: .rx,
                rawLine: "123 02 " + payload,
                header: "123",
                dataHex: payload,
                dlc: 2
            )
        }
        let session = PTCANCaptureSession(
            id: UUID(),
            name: "candidate",
            startedAt: date,
            endedAt: date.addingTimeInterval(3),
            filterHeader: nil,
            frames: payloads,
            events: [PTCANCaptureEvent(name: "switch", timestamp: date.timeIntervalSince1970 + 2)]
        )

        let candidates = PTCANCaptureAnalyzer.candidateSignals(session)
        XCTAssertEqual(candidates.first?.header, "123")
        XCTAssertEqual(candidates.first?.payloadVariants, 2)

        let eventAnalysis = PTCANEventAnalyzer.analyze(
            session: session,
            eventTimestamp: date.timeIntervalSince1970 + 2,
            before: 2,
            after: 1
        )
        XCTAssertEqual(eventAnalysis.interestingIDs.first?.header, "123")
        XCTAssertTrue(eventAnalysis.interestingIDs.first?.changedByteIndexes.contains(0) == true)
    }

    // EN: Legacy capture JSON must decode with safe defaults for new metadata fields.
    // ES: El JSON de captura antiguo debe decodificarse con valores seguros para los metadatos nuevos.
    // 中文：旧版 Capture JSON 必须能解码，新元数据字段使用安全默认值。
    func testLegacyCaptureJSONKeepsBackwardCompatibility() throws {
        let json = """
        {
          "id": "00000000-0000-0000-0000-000000000001",
          "name": "legacy",
          "startedAt": "2023-11-14T22:13:20Z",
          "endedAt": "2023-11-14T22:13:21Z",
          "filterHeader": null,
          "frames": [
            {
              "timestamp": 1700000000,
              "sequence": 1,
              "direction": "bus",
              "rawLine": "7E8 02 10 01",
              "header": "7E8",
              "dataHex": "1001",
              "dlc": 2
            }
          ]
        }
        """.data(using: .utf8)!

        let session = try PTCANCaptureStorage.decode(json)

        XCTAssertEqual(session.schemaVersion, 1)
        XCTAssertTrue(session.events.isEmpty)
        XCTAssertEqual(session.totalFrameCount, 1)
        XCTAssertEqual(session.retainedFrameCount, 1)
        XCTAssertEqual(session.droppedFrameCount, 0)
    }

    // EN: CSV output must escape commas, quotes and line breaks in raw frames.
    // ES: La salida CSV debe escapar comas, comillas y saltos de línea de las tramas sin procesar.
    // 中文：CSV 导出必须正确转义原始报文中的逗号、引号和换行。
    func testCaptureCSVEscapesRawLine() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let frame = PTCANFrame(
            timestamp: date.timeIntervalSince1970,
            sequence: 1,
            direction: .bus,
            rawLine: "7E8, \"02 10 01\"\nnext",
            header: "7E8",
            dataHex: "1001",
            dlc: 2
        )
        let session = PTCANCaptureSession(
            id: UUID(),
            name: "csv",
            startedAt: date,
            endedAt: date,
            filterHeader: nil,
            frames: [frame]
        )

        let csv = PTCANCaptureStorage.csv(session)

        XCTAssertTrue(csv.contains("\"7E8, \"\"02 10 01\"\"\nnext\""))
    }

    // EN: An event marker must be included in the in-memory session snapshot.
    // ES: Una marca de evento debe incluirse en la instantánea de sesión en memoria.
    // 中文：事件标记必须实际出现在内存中的 Capture Session 快照里。
    func testCaptureEventIsIncludedInSnapshot() {
        let recorder = PTCANRecorder.shared
        recorder.cancel()
        XCTAssertTrue(recorder.start(name: "Event-Test"))
        let event = recorder.markEvent("engine-start")
        let snapshot = recorder.snapshot()
        recorder.cancel()

        XCTAssertEqual(snapshot?.events.first?.id, event?.id)
        XCTAssertEqual(snapshot?.events.first?.name, "engine-start")
    }

    // EN: Offline replay must deliver frames in capture order without touching vehicle transport.
    // ES: La reproducción offline debe entregar las tramas en orden sin tocar el transporte del vehículo.
    // 中文：离线回放必须按抓包顺序交付帧，且不接触车辆传输层。
    func testCaptureReplayDeliversFramesInOrder() async throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let frames = (0..<2).map { index in
            PTCANFrame(
                timestamp: date.timeIntervalSince1970 + Double(index),
                sequence: index + 1,
                direction: .bus,
                rawLine: "7E8 02 10 0\(index + 1)",
                header: "7E8",
                dataHex: "100\(index + 1)",
                dlc: 2
            )
        }
        let session = PTCANCaptureSession(
            id: UUID(),
            name: "offline",
            startedAt: date,
            endedAt: date.addingTimeInterval(1),
            filterHeader: nil,
            frames: frames
        )

        let replayed = try await PTCANCaptureReplay.replay(session: session) { frame in
            XCTAssertEqual(frame.header, "7E8")
        }

        XCTAssertEqual(replayed, 2)
    }

    func testRideReviewUsesCooldownAndReportsHardBraking() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            makeRoutePoint(timestamp: start, brakingG: -0.8),
            makeRoutePoint(timestamp: start.addingTimeInterval(2), brakingG: -0.9),
            makeRoutePoint(timestamp: start.addingTimeInterval(6), brakingG: -0.7)
        ]

        let events = PTRideReviewAnalyzer.analyze(points: points)

        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.allSatisfy { $0.type == .hardBraking })
    }

    func testStableOBDCommandLookupIsReadOnly() {
        let command = OBDCommand.from(command: "010C")

        XCTAssertNotNil(command)
        XCTAssertEqual(PTDTCManager.determineSeverity(for: "P0300"), .high)
    }

    // EN: Ordinary XP400 entries must remain confirmed, read-only and structurally verifiable.
    // ES: Las entradas ordinarias del XP400 deben seguir confirmadas, ser de solo lectura y verificables.
    // 中文：普通 XP400 指令必须保持已确认、只读且结构可验证。
    func testXP400InstructionCatalogKeepsOrdinaryUIReadOnly() {
        XCTAssertTrue(PTXP400InstructionCatalog.validateOrdinaryUIEntries())
        XCTAssertEqual(PTXP400InstructionCatalog.confirmedDIDs, ["F190"])
        XCTAssertTrue(
            PTXP400InstructionCatalog.ordinaryUIEntries().allSatisfy {
                $0.kind == .read && $0.level == .confirmed && $0.isReversible
            }
        )
    }

    // EN: Firmware experiments stay blocked until every physical recovery prerequisite is verified.
    // ES: Los experimentos de firmware siguen bloqueados hasta verificar cada requisito físico de recuperación.
    // 中文：固件实验必须等所有实体恢复前置条件验证后才允许进入下一阶段。
    func testDeveloperFirmwarePreflightRequiresRecoveryEvidence() {
        let result = PTDeveloperTestPreflight.evaluate(
            level: .firmware,
            checklist: .empty
        )

        XCTAssertFalse(result.isReady)
        XCTAssertTrue(result.blockers.contains("protocolEvidenceMissing"))
        XCTAssertTrue(result.blockers.contains("recoveryPathMissing"))
        XCTAssertTrue(result.blockers.contains("firmwareCompatibilityNotVerified"))
    }

    @MainActor
    func testVehicleSnapshotKeepsDashboardAndOBDStatesIndependent() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let dashboard = PTVehicleLinkSnapshot(
            state: .connected,
            transport: .dashboardBluetooth,
            updatedAt: date
        )
        let obd = PTVehicleLinkSnapshot(
            state: .failed,
            transport: .obdBluetooth,
            errorMessage: "timeout",
            updatedAt: date
        )

        let snapshot = PTVehicleSnapshot.initial.replacing(
            dashboard: dashboard,
            updatedAt: date
        )
        let independentSnapshot = snapshot.replacing(obd: obd, updatedAt: date)

        // EN: Updating OBD must not rewrite the dashboard link.
        // ES: Actualizar OBD no debe modificar el enlace del tablero.
        // 中文：更新 OBD 状态时不能改写仪表盘连接状态。
        XCTAssertEqual(independentSnapshot.dashboard, dashboard)
        XCTAssertEqual(independentSnapshot.obd, obd)
        XCTAssertTrue(independentSnapshot.isDashboardConnected)
        XCTAssertFalse(independentSnapshot.isOBDConnected)
    }

    // EN: Local data must survive a cloud outage, and an older snapshot must not overwrite it.
    // ES: Los datos locales deben sobrevivir a una caída de la nube y una instantánea antigua no debe sobrescribirlos.
    // 中文：iCloud 不可用时本地数据仍要保留，旧快照不能覆盖新快照。
    @MainActor
    func testPersistenceActorKeepsNewestLocalSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PTPersistence-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = PTDataPersistenceActor(localDirectoryURL: directory)
        let newest = Data("newest".utf8)
        let stale = Data("stale".utf8)

        let newestResult = try await store.writeData(
            newest,
            fileName: "status.json",
            revision: 2,
            syncToICloud: true
        )
        let staleResult = try await store.writeData(
            stale,
            fileName: "status.json",
            revision: 1,
            syncToICloud: false
        )
        let restored = try await store.readData(fileName: "status.json", restoreFromICloud: false)

        XCTAssertTrue(newestResult.didWriteLocal)
        XCTAssertNotNil(newestResult.cloudErrorDescription)
        XCTAssertTrue(staleResult.didSkipStaleWrite)
        XCTAssertEqual(restored, newest)
    }

    func testColdStartLocalMergePreservesPriorBytesAndRejectsStaleRevision() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PTColdMerge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PTDataPersistenceActor(localDirectoryURL: directory)
        let prior = Data("old".utf8)
        _ = try await store.writeData(prior, fileName: "history.json", revision: 1, syncToICloud: false)
        let result = try await store.mergeAndWriteLocalData(fileName: "history.json", revision: 2) { data in
            (data ?? Data()) + Data("+new".utf8)
        }
        XCTAssertTrue(result.didWriteLocal)
        XCTAssertFalse(result.didWriteCloud)
        let rejected = try await store.mergeAndWriteLocalData(fileName: "history.json", revision: 1) { _ in
            throw PTDataPersistenceError.invalidFileName
        }
        XCTAssertTrue(rejected.didSkipStaleWrite)
        do {
            _ = try await store.mergeAndWriteLocalData(fileName: "history.json", revision: 3) { _ in
                throw PTDataPersistenceError.invalidFileName
            }
            XCTFail("Merge failure must propagate")
        } catch let error as PTDataPersistenceError {
            XCTAssertEqual(error, .invalidFileName)
        }
        let restored = try await store.readData(fileName: "history.json", restoreFromICloud: false)
        XCTAssertEqual(restored, Data("old+new".utf8))
    }

    func testCloudRetryUsesOnlyCurrentCommittedRevision() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PTCloudRetry-\(UUID().uuidString)", isDirectory: true)
        let local = root.appendingPathComponent("local", isDirectory: true)
        let cloud = root.appendingPathComponent("cloud", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("not a directory".utf8).write(to: cloud)
        let store = PTDataPersistenceActor(localDirectoryURL: local, cloudDirectoryURL: cloud)
        let data = Data("current".utf8)
        let initial = try await store.writeData(data, fileName: "status.json", revision: 10)
        XCTAssertTrue(initial.didWriteLocal)
        XCTAssertNotNil(initial.cloudErrorDescription)
        try FileManager.default.removeItem(at: cloud)
        let stale = try await store.retryCloudWrite(fileName: "status.json", revision: 9)
        XCTAssertTrue(stale.didSkipStaleWrite)
        let retry = try await store.retryCloudWrite(fileName: "status.json", revision: 10)
        XCTAssertTrue(retry.didWriteCloud)
        XCTAssertEqual(try Data(contentsOf: cloud.appendingPathComponent("status.json")), data)
        _ = try await store.writeData(Data("unversioned".utf8), fileName: "status.json", syncToICloud: false)
        let superseded = try await store.retryCloudWrite(fileName: "status.json", revision: 10)
        XCTAssertTrue(superseded.didSkipStaleWrite)
        _ = try await store.delete(fileName: "status.json")
        let deleted = try await store.retryCloudWrite(fileName: "status.json", revision: 10)
        XCTAssertTrue(deleted.didSkipStaleWrite)
    }

    func testOrdinaryPerformanceSummaryReportsMedianAndNearestRankP95() throws {
        let summary = try XCTUnwrap(PTOrdinaryPerformanceMetrics.summarize(
            operation: "synthetic", milliseconds: [40, 10, 30, 20, .nan, .infinity, -1]
        ))
        XCTAssertEqual(summary.sampleCount, 4)
        XCTAssertEqual(summary.meanMilliseconds, 25, accuracy: 0.001)
        XCTAssertEqual(summary.medianMilliseconds, 25)
        XCTAssertEqual(summary.p95Milliseconds, 40)
        XCTAssertEqual(summary.maximumMilliseconds, 40)
        let many = try XCTUnwrap(PTOrdinaryPerformanceMetrics.summarize(
            operation: "synthetic", milliseconds: (1...100).map { Double($0) }
        ))
        XCTAssertEqual(many.medianMilliseconds, 50.5)
        XCTAssertEqual(many.p95Milliseconds, 95)
        XCTAssertNil(PTOrdinaryPerformanceMetrics.summarize(operation: "synthetic", milliseconds: [.nan, -1]))
    }

    func testTemporaryRecoveryOnlyRemovesOwnedRegularFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let owned = root.appendingPathComponent(".history.json.\(UUID().uuidString).tmp")
        let unrelated = root.appendingPathComponent(".another-module.tmp")
        let directory = root.appendingPathComponent(".history.json.\(UUID().uuidString).tmp", isDirectory: true)
        let symlink = root.appendingPathComponent(".history.json.\(UUID().uuidString).tmp")
        let bytes = Data("preserve".utf8)
        try bytes.write(to: owned)
        try bytes.write(to: unrelated)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: unrelated)
        let store = PTDataPersistenceActor(localDirectoryURL: root)
        let removed = try await store.recoverOrphanedTemporaryFiles()
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: owned.path))
        XCTAssertEqual(try Data(contentsOf: unrelated), bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: symlink.path))
    }

    func testHistoryMergeDoesNotTreatUnreadableInputAsEmpty() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let history = root.appendingPathComponent("history.json", isDirectory: true)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PTDataPersistenceActor(localDirectoryURL: root)
        do {
            _ = try await store.mergeAndWriteLocalData(fileName: "history.json", revision: 1, preserveCorruptInput: true) { _ in
                Data("replacement".utf8)
            }
            XCTFail("An unreadable history is not an empty history")
        } catch let error as PTDataPersistenceError {
            guard case .localReadFailed = error else { return XCTFail("Expected local read failure") }
        }
        XCTAssertTrue(try history.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
    }

    func testPersistenceActorRejectsUnsafeFileNames() async {
        let store = PTDataPersistenceActor(
            localDirectoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("PTPersistence-\(UUID().uuidString)", isDirectory: true)
        )

        do {
            _ = try await store.writeData(Data(), fileName: "../status.json", syncToICloud: false)
            XCTFail("Unsafe file name should be rejected")
        } catch let error as PTDataPersistenceError {
            XCTAssertEqual(error, .invalidFileName)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPTTLiveActivityEligibilityRequiresConnectedMembersAndWorkingAudio() {
        XCTAssertFalse(PTLiveActivityEligibility.shouldDisplayPTT(
            isRunning: true,
            connectedPeerCount: 0,
            audioOperational: true,
            microphoneAvailable: true
        ))
        XCTAssertFalse(PTLiveActivityEligibility.shouldDisplayPTT(
            isRunning: true,
            connectedPeerCount: 1,
            audioOperational: false,
            microphoneAvailable: true
        ))
        XCTAssertTrue(PTLiveActivityEligibility.shouldDisplayPTT(
            isRunning: true,
            connectedPeerCount: 1,
            audioOperational: true,
            microphoneAvailable: true
        ))
    }

    // EN: Membership normalization must remove repeated peer identities without using display names.
    // ES: La normalización debe eliminar identidades repetidas sin usar los nombres visibles.
    // 中文：成员规范化必须移除重复身份，不能使用显示昵称去重。
    @MainActor
    func testPTTPeerSnapshotNormalizesRepeatedIdentities() {
        let firstPeer = MCPeerID(displayName: "Rider A")
        let secondPeer = MCPeerID(displayName: "Rider B")

        let snapshot = PTLocalIntercomManager.normalizedPeerSnapshot([
            firstPeer,
            firstPeer,
            secondPeer,
            secondPeer
        ])

        XCTAssertEqual(snapshot.map(\.displayName), ["Rider A", "Rider B"])
    }

    // EN: Developer-only operations must be denied by default and without protocol evidence.
    // ES: Las operaciones exclusivas del desarrollador deben rechazarse por defecto y sin evidencia del protocolo.
    // 中文：开发者专属操作默认必须拒绝，缺少协议证据时也必须拒绝。
    @MainActor
    func testDeveloperSafetyGateDefaultsToReadOnly() {
        let gate = PTDeveloperSafetyGate.shared
        gate.setEnabled(false)
        XCTAssertFalse(gate.authorize(.didFuzz))

        gate.setEnabled(true)
        XCTAssertFalse(gate.authorize(.dashboardWrite, protocolEvidenceAvailable: false))
        gate.disable()
    }

    // EN: Collapsing the developer console must keep the current foreground authorization alive.
    // ES: Minimizar la consola de desarrollador debe mantener activa la autorización de primer plano actual.
    // 中文：收起开发者控制台后，当前前台授权必须继续有效。
    @MainActor
    func testDeveloperOverlayCollapseKeepsSafetySession() {
        let gate = PTDeveloperSafetyGate.shared
        gate.disable(reason: .lifecycleReset)
        let overlay = PTECUSnifferOverlay(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        defer { overlay.endDeveloperSession() }

        gate.setEnabled(true)
        overlay.showSniffer()
        overlay.collapseSniffer()

        XCTAssertEqual(overlay.presentationState, .compact)
        XCTAssertTrue(gate.isEnabled)
        XCTAssertTrue(PTMotoUserDefaultStruct.BleTestDataGet)

        overlay.showSniffer()
        XCTAssertEqual(overlay.presentationState, .expanded)

        overlay.endDeveloperSession()
        XCTAssertEqual(overlay.presentationState, .hidden)
        XCTAssertFalse(gate.isEnabled)
        XCTAssertFalse(PTMotoUserDefaultStruct.BleTestDataGet)
    }

    // EN: Lifecycle revocation must collapse the console and stop exposing an active developer surface.
    // ES: La revocación del ciclo de vida debe minimizar la consola y dejar de exponer una superficie activa de desarrollador.
    // 中文：生命周期撤销授权后，控制台必须收起，不能继续暴露活动中的开发者界面。
    @MainActor
    func testDeveloperOverlayCollapsesWhenSafetyGateResets() async {
        let gate = PTDeveloperSafetyGate.shared
        gate.disable(reason: .lifecycleReset)
        let overlay = PTECUSnifferOverlay(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        defer { overlay.endDeveloperSession() }

        gate.setEnabled(true)
        overlay.showSniffer()
        let notification = expectation(forNotification: PTDeveloperSafetyGate.stateDidChange, object: gate)
        gate.disable(reason: .lifecycleReset)
        await fulfillment(of: [notification], timeout: 1)
        await Task.yield()

        XCTAssertEqual(overlay.presentationState, .compact)
        XCTAssertFalse(gate.isEnabled)
    }

    // EN: Route weather scoring must classify rain, crosswind and poor visibility deterministically.
    // ES: La puntuación meteorológica debe clasificar lluvia, viento lateral y poca visibilidad de forma determinista.
    // 中文：路线天气评分必须稳定识别降雨、横风和低能见度风险。
    func testRouteWeatherRiskAnalyzerClassifiesMotorcycleHazards() {
        let sample = PTRouteWeatherSample(
            coordinate: PTRideCoordinate(latitude: 31.2304, longitude: 121.4737),
            forecastDate: Date(timeIntervalSince1970: 1_700_000_000),
            condition: "thunderstorm",
            temperatureCelsius: 18,
            precipitationProbability: 0.85,
            windKmh: 65,
            visibilityKm: 1.5
        )

        let result = PTRouteWeatherRiskAnalyzer.analyze(sample: sample)

        XCTAssertEqual(result.level, .hazardous)
        XCTAssertTrue(result.factors.contains(.precipitation))
        XCTAssertTrue(result.factors.contains(.wind))
        XCTAssertTrue(result.factors.contains(.lowVisibility))
        XCTAssertTrue(result.factors.contains(.storm))
    }

    // EN: A successful WeatherKit run must not touch the QWeather fallback.
    // ES: Una ejecución exitosa de WeatherKit no debe tocar la reserva de QWeather.
    // 中文：WeatherKit 全部成功时，不能调用 QWeather 备用服务。
    @MainActor
    func testRouteWeatherUsesWeatherKitWhenEverySampleSucceeds() async throws {
        let weatherKitCalls = PTRouteWeatherCallCounter()
        let qWeatherCalls = PTRouteWeatherCallCounter()
        let service = PTRouteWeatherRiskService(
            weatherKitLoader: { coordinate, date in
                _ = await weatherKitCalls.increment()
                return makeRouteWeatherTestSample(coordinate: coordinate, date: date)
            },
            qWeatherLoader: { coordinate, date in
                _ = await qWeatherCalls.increment()
                return makeRouteWeatherTestSample(coordinate: coordinate, date: date)
            }
        )

        let report = try await service.analyze(
            coordinates: [
                CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737),
                CLLocationCoordinate2D(latitude: 31.2404, longitude: 121.4837)
            ],
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            estimatedDuration: 600
        )

        XCTAssertEqual(report.provider, .weatherKit)
        XCTAssertEqual(report.points.count, 2)
        let weatherKitCallCount = await weatherKitCalls.value
        let qWeatherCallCount = await qWeatherCalls.value
        XCTAssertEqual(weatherKitCallCount, 2)
        XCTAssertEqual(qWeatherCallCount, 0)
    }

    // EN: A partial WeatherKit failure must be discarded before QWeather retries the full route.
    // ES: Un fallo parcial de WeatherKit debe descartarse antes de que QWeather reintente toda la ruta.
    // 中文：WeatherKit 部分失败后，必须丢弃半成品，再由 QWeather 重试整条路线。
    @MainActor
    func testRouteWeatherFallbackRestartsFromTheFirstSample() async throws {
        let weatherKitCalls = PTRouteWeatherCallCounter()
        let qWeatherCalls = PTRouteWeatherCallCounter()
        let service = PTRouteWeatherRiskService(
            weatherKitLoader: { coordinate, date in
                let call = await weatherKitCalls.increment()
                if call == 2 {
                    throw PTRouteWeatherTestError.providerUnavailable
                }
                return makeRouteWeatherTestSample(coordinate: coordinate, date: date, condition: "rain")
            },
            qWeatherLoader: { coordinate, date in
                _ = await qWeatherCalls.increment()
                return makeRouteWeatherTestSample(coordinate: coordinate, date: date, condition: "clear")
            }
        )

        let report = try await service.analyze(
            coordinates: [
                CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737),
                CLLocationCoordinate2D(latitude: 31.2404, longitude: 121.4837),
                CLLocationCoordinate2D(latitude: 31.2504, longitude: 121.4937)
            ],
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            estimatedDuration: 900
        )

        XCTAssertEqual(report.provider, .qWeather)
        XCTAssertEqual(report.points.count, 3)
        XCTAssertTrue(report.points.allSatisfy { $0.sample.condition == "clear" })
        let weatherKitCallCount = await weatherKitCalls.value
        let qWeatherCallCount = await qWeatherCalls.value
        XCTAssertEqual(weatherKitCallCount, 2)
        XCTAssertEqual(qWeatherCallCount, 3)
    }

    // EN: A missing QWeather configuration must produce a structured fallback error.
    // ES: Una configuración ausente de QWeather debe producir un error de reserva estructurado.
    // 中文：未配置 QWeather 时，必须返回结构化的备用服务错误。
    @MainActor
    func testRouteWeatherReportsUnavailableFallback() async throws {
        let service = PTRouteWeatherRiskService(
            weatherKitLoader: { _, _ in
                throw PTRouteWeatherTestError.providerUnavailable
            }
        )

        do {
            _ = try await service.analyze(
                coordinates: [CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)],
                startDate: Date(timeIntervalSince1970: 1_700_000_000),
                estimatedDuration: 60
            )
            XCTFail("Expected unavailable fallback")
        } catch let error as PTRouteWeatherRiskError {
            XCTAssertEqual(error, .fallbackUnavailable)
        }
    }

    // EN: If both providers fail, the UI receives one stable provider-neutral error.
    // ES: Si ambos proveedores fallan, la interfaz recibe un único error estable e independiente.
    // 中文：两个提供方都失败时，界面必须收到稳定且与提供方无关的统一错误。
    @MainActor
    func testRouteWeatherReportsAllProvidersFailed() async throws {
        let service = PTRouteWeatherRiskService(
            weatherKitLoader: { _, _ in
                throw PTRouteWeatherTestError.providerUnavailable
            },
            qWeatherLoader: { _, _ in
                throw PTRouteWeatherTestError.providerUnavailable
            }
        )

        do {
            _ = try await service.analyze(
                coordinates: [CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)],
                startDate: Date(timeIntervalSince1970: 1_700_000_000),
                estimatedDuration: 60
            )
            XCTFail("Expected all providers to fail")
        } catch let error as PTRouteWeatherRiskError {
            XCTAssertEqual(error, .allProvidersFailed)
        }
    }

    // EN: QWeather must not be called for a route beyond its 168-hour hourly horizon.
    // ES: QWeather no debe llamarse para una ruta fuera de su horizonte horario de 168 horas.
    // 中文：路线超出 168 小时预报范围时，不得调用 QWeather。
    @MainActor
    func testRouteWeatherRejectsDatesOutsideQWeatherHorizon() async throws {
        let qWeatherCalls = PTRouteWeatherCallCounter()
        let service = PTRouteWeatherRiskService(
            weatherKitLoader: { _, _ in
                throw PTRouteWeatherTestError.providerUnavailable
            },
            qWeatherLoader: { coordinate, date in
                _ = await qWeatherCalls.increment()
                return makeRouteWeatherTestSample(coordinate: coordinate, date: date)
            }
        )

        do {
            _ = try await service.analyze(
                coordinates: [CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)],
                startDate: Date().addingTimeInterval(169 * 60 * 60),
                estimatedDuration: 60
            )
            XCTFail("Expected forecast horizon error")
        } catch let error as PTRouteWeatherRiskError {
            XCTAssertEqual(error, .forecastOutsideSupportedRange)
        }

        let qWeatherCallCount = await qWeatherCalls.value
        XCTAssertEqual(qWeatherCallCount, 0)
    }

    // EN: Cancellation must stop analysis without silently switching providers.
    // ES: La cancelación debe detener el análisis sin cambiar de proveedor silenciosamente.
    // 中文：取消任务必须终止分析，不能悄悄切换到另一个提供方。
    @MainActor
    func testRouteWeatherCancellationDoesNotFallback() async throws {
        let qWeatherCalls = PTRouteWeatherCallCounter()
        let service = PTRouteWeatherRiskService(
            weatherKitLoader: { _, _ in throw CancellationError() },
            qWeatherLoader: { coordinate, date in
                _ = await qWeatherCalls.increment()
                return makeRouteWeatherTestSample(coordinate: coordinate, date: date)
            }
        )

        do {
            _ = try await service.analyze(
                coordinates: [CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)],
                startDate: Date(timeIntervalSince1970: 1_700_000_000),
                estimatedDuration: 60
            )
            XCTFail("Expected cancellation")
        } catch let error as PTRouteWeatherRiskError {
            XCTAssertEqual(error, .cancelled)
        }

        let qWeatherCallCount = await qWeatherCalls.value
        XCTAssertEqual(qWeatherCallCount, 0)
    }

    // EN: Reports written before provider tracking must remain readable.
    // ES: Los informes creados antes del seguimiento del proveedor deben seguir siendo legibles.
    // 中文：在记录天气提供方之前保存的报告必须继续可读取。
    func testRouteWeatherReportDecodingDefaultsLegacyProvider() throws {
        let data = Data("""
        {"createdAt":0,"startDate":0,"points":[]}
        """.utf8)

        let report = try JSONDecoder().decode(PTRouteWeatherRiskReport.self, from: data)

        XCTAssertEqual(report.provider, .weatherKit)
        XCTAssertTrue(report.points.isEmpty)
    }

    // EN: QWeather condition fallbacks must classify rain, snow and fog icon ranges conservatively.
    // ES: Las reservas de condiciones de QWeather deben clasificar lluvia, nieve y niebla de forma conservadora.
    // 中文：QWeather 条件备用映射必须保守识别雨、雪和雾图标范围。
    func testQWeatherConditionFallbackUsesIconRanges() {
        XCTAssertEqual(qWeatherCondition(text: "", iconCode: "301"), "rain")
        XCTAssertEqual(qWeatherCondition(text: "", iconCode: "302"), "thunderstorm")
        XCTAssertEqual(qWeatherCondition(text: "", iconCode: "401"), "snow")
        XCTAssertEqual(qWeatherCondition(text: "", iconCode: "403"), "snowstorm")
        XCTAssertEqual(qWeatherCondition(text: "", iconCode: "501"), "fog")
        XCTAssertEqual(qWeatherCondition(text: "", iconCode: "507"), "duststorm")
        XCTAssertEqual(qWeatherCondition(text: "晴", iconCode: "300"), "晴")
    }

    // EN: Forecast tolerance and the 168-hour horizon must include their exact boundaries only.
    // ES: La tolerancia y el horizonte de 168 horas deben incluir solo sus límites exactos.
    // 中文：预报时间容差和 168 小时范围必须包含恰好边界，但拒绝超出边界。
    func testRouteWeatherForecastBoundaries() {
        let requestedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        XCTAssertTrue(
            isRouteWeatherForecastWithinTolerance(
                actualDate: requestedDate.addingTimeInterval(90 * 60),
                requestedDate: requestedDate,
                maximumDifference: 90 * 60
            )
        )
        XCTAssertFalse(
            isRouteWeatherForecastWithinTolerance(
                actualDate: requestedDate.addingTimeInterval(90 * 60 + 0.1),
                requestedDate: requestedDate,
                maximumDifference: 90 * 60
            )
        )
        XCTAssertTrue(
            isRouteWeatherDateWithinQWeatherHorizon(
                now.addingTimeInterval(168 * 60 * 60),
                now: now
            )
        )
        XCTAssertFalse(
            isRouteWeatherDateWithinQWeatherHorizon(
                now.addingTimeInterval(168 * 60 * 60 + 0.1),
                now: now
            )
        )
    }

    // EN: The security timeline must deduplicate repeated callbacks and remove expired evidence.
    // ES: La línea temporal debe deduplicar callbacks repetidos y eliminar evidencias caducadas.
    // 中文：防盗时间轴必须去重重复回调，并清理过期证据。
    @MainActor
    func testSecurityTimelineDeduplicatesAndExpiresEvents() throws {
        let suiteName = "PTSecurityTimelineTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = PTSecurityEventTimelineStore(userDefaults: userDefaults, referenceDate: now)
        _ = store.record(
            kind: .connectionLost,
            severity: .warning,
            message: "connection lost",
            timestamp: now
        )
        _ = store.record(
            kind: .connectionLost,
            severity: .warning,
            message: "connection lost",
            timestamp: now.addingTimeInterval(2)
        )

        XCTAssertEqual(store.events.count, 1)

        _ = store.record(
            kind: .alarmTriggered,
            severity: .critical,
            message: "old alarm",
            timestamp: now.addingTimeInterval(-PTSecurityEventTimelineStore.retention - 1)
        )
        store.purgeExpired(referenceDate: now)
        XCTAssertEqual(store.events.count, 1)
    }

    // EN: Fleet points must clamp relay hops and reject points after their expiration time.
    // ES: Los puntos de grupo deben limitar los saltos de retransmisión y rechazar puntos caducados.
    // 中文：车队点位必须限制中继跳数，并拒绝超过有效期的点位。
    func testSafetyExportSnapshotKeepsJSONAndCSVPayloadContract() async throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try XCTUnwrap(UUID(uuidString: "10000000-0000-0000-0000-000000000001"))
        let coordinate = PTRideCoordinate(latitude: 31.25, longitude: 121.5)
        let event = PTRideSecurityEvent(id: id, kind: .connectionLost, severity: .warning,
            message: "quoted \"message\", second line\nnext", coordinate: coordinate,
            timestamp: date, isAcknowledged: true)
        let point = PTRideSharedPoint(id: id, senderID: "synthetic", senderName: "Rider",
            kind: .slippery, title: "wet, corner", note: "review",
            coordinate: coordinate, address: "example", createdAt: date,
            expiresAt: date.addingTimeInterval(300), ttl: 3)
        let worker = Task.detached {
            let eventJSON = try PTSecurityEventTimelineStore.exportJSONData(events: [event])
            let eventCSV = PTSecurityEventTimelineStore.exportCSVData(events: [event])
            let pointJSON = try PTRideSharedPointStore.exportJSONData(points: [point])
            let pointCSV = PTRideSharedPointStore.exportCSVData(points: [point])
            return [eventJSON, eventCSV, pointJSON, pointCSV]
        }
        let results = try await worker.value
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode([PTRideSecurityEvent].self, from: results[0]), [event])
        XCTAssertEqual(try decoder.decode([PTRideSharedPoint].self, from: results[2]), [point])
        let eventCSV = try XCTUnwrap(String(data: results[1], encoding: .utf8))
        let pointCSV = try XCTUnwrap(String(data: results[3], encoding: .utf8))
        XCTAssertTrue(eventCSV.hasPrefix("id,kind,severity,message,latitude,longitude,timestamp,acknowledged\n"))
        XCTAssertTrue(eventCSV.contains(#""quoted ""message"", second line"#))
        XCTAssertTrue(eventCSV.hasSuffix(#","true""#))
        XCTAssertTrue(pointCSV.hasPrefix("id,senderID,senderName,kind,title,note,latitude,longitude,address,createdAt,expiresAt,ttl\n"))
        XCTAssertTrue(pointCSV.contains(#""wet, corner""#))
        XCTAssertTrue(pointCSV.hasSuffix(#","3""#))
    }

    func testSharedPointLimitsTTLAndExpiration() throws {
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        let point = PTRideSharedPoint(
            senderID: "rider-1",
            senderName: "Rider",
            kind: .slippery,
            title: "Wet corner",
            coordinate: PTRideCoordinate(latitude: 31.2304, longitude: 121.4737),
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(300),
            ttl: 99
        )

        XCTAssertEqual(point.ttl, 6)
        XCTAssertFalse(point.isExpired(at: createdAt.addingTimeInterval(299)))
        XCTAssertTrue(point.isExpired(at: createdAt.addingTimeInterval(300)))
        XCTAssertEqual(point.decrementedTTL?.ttl, 5)
    }

    // EN: Evidence exports must redact VIN content while retaining the read-only response contract.
    // ES: Las exportaciones deben ocultar el VIN y conservar el contrato de respuesta de solo lectura.
    // 中文：证据导出必须脱敏 VIN，同时保留只读响应契约。
    @MainActor
    func testXP400EvidenceExportRedactsVIN() throws {
        let suiteName = "PTXP400EvidenceTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let address = try XCTUnwrap(PTOBDiagnosticAddress(tx: "7E0", rx: "7E8"))
        let result = PTOBDIDReadResult(
            address: address,
            did: "F190",
            rawResponse: "62F1905646335445535431323334",
            payloadHex: "5646335445535431323334",
            decodedText: "VF3TEST1234",
            status: .success
        )
        let store = PTXP400InstructionEvidenceStore(userDefaults: userDefaults)

        XCTAssertTrue(store.record(result: result, source: "unit-test"))
        let data = try store.exportJSONData()
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("VF3***234"))
        XCTAssertFalse(json.contains("VF3TEST1234"))
    }

    // EN: Firmware preparation may report blockers, but it must never send an unverified payload.
    // ES: La preparación puede informar bloqueos, pero nunca debe enviar una carga no verificada.
    // 中文：固件准备可以返回阻断原因，但绝不能发送未经验证的载荷。
    @MainActor
    func testFirmwareStateMachineBlocksUnverifiedProtocol() throws {
        let gate = PTDeveloperSafetyGate.shared
        gate.setEnabled(false)
        defer { gate.disable() }

        let address = try XCTUnwrap(PTOBDiagnosticAddress(tx: "7E0", rx: "7E8"))
        let request = PTFirmwareUpgradeRequest(
            targetAddress: address,
            firmwareIdentifier: "test-firmware",
            firmwareData: Data("firmware".utf8)
        )
        let machine = PTFirmwareUpgradeStateMachine.shared

        XCTAssertEqual(machine.prepare(request: request, checklist: .empty), .blocked)
        XCTAssertEqual(machine.attemptExecution(explicitlyConfirmed: true), .blocked)
        XCTAssertTrue(machine.blockers.contains("protocolEvidenceMissing"))
        machine.reset()
    }

    // EN: The documented configuration envelope must preserve its big-endian length and TIO chunk boundary.
    // ES: La envoltura de configuración documentada debe conservar su longitud big-endian y el límite del fragmento TIO.
    // 中文：文档确认的配置帧必须保持大端长度字段和 TIO 分片边界。
    func testXP400BLEContractMatchesDocumentedConfigurationFrame() {
        let frame = PTFrameBuilder.buildConfigurationFrame(color: 2, unit: 1, language: 1)

        XCTAssertEqual(
            frame,
            Data([0x16, 0x07, 0x00, 0x06, 0x01, 0x02, 0x01, 0x01, 0x01, 0x01, 0x00])
        )
        XCTAssertTrue(PTXP400BLEProtocol.isValidOutboundFrame(frame))
        XCTAssertEqual(PTXP400BLEProtocol.tioChunks(frame).map(\.count), [11])
        XCTAssertEqual(
            PTXP400BLEProtocol.tioChunks(Data(repeating: 0xAA, count: 41)).map(\.count),
            [20, 20, 1]
        )

        var malformedFrame = frame
        malformedFrame[3] = 0x07
        XCTAssertFalse(PTXP400BLEProtocol.isValidOutboundFrame(malformedFrame))
    }

    // EN: Fixed vehicle status frames and the separate 15-byte authentication frame must not be conflated.
    // ES: Las tramas fijas de estado y la trama de autenticación separada de 15 bytes no deben confundirse.
    // 中文：固定长度的车辆状态帧和独立的 15 字节认证帧不能混淆。
    func testXP400BLEContractSeparatesStatusAndAuthenticationFrames() {
        let data1 = Data([0x16, 0x02, 0xFE, 0x00, 0x2D, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00])
        let extendedData2 = Data([0x16, 0x03, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let connection = Data([0x16, 0x01]) + Data("A1B2C3D4E5F6".utf8) + Data([0x00])
        let invalidConnection = Data([0x16, 0x01]) + Data("A1B2C3D4E5G6".utf8) + Data([0x00])

        XCTAssertTrue(PTXP400BLEProtocol.isVehicleStatusFrame(data1))
        XCTAssertFalse(PTXP400BLEProtocol.isVehicleStatusFrame(extendedData2))
        XCTAssertEqual(PTXP400BLEProtocol.connectionSerial(in: connection), "A1B2C3D4E5F6")
        XCTAssertNil(PTXP400BLEProtocol.connectionSerial(in: invalidConnection))
    }

    // EN: Data2 and ABS mock payloads must produce the confirmed 11-byte vehicle status frame.
    // ES: Las cargas simuladas Data2 y ABS deben producir la trama de estado vehicular confirmada de 11 bytes.
    // 中文：Data2 和 ABS Mock Payload 必须组成协议确认的 11 字节车辆状态帧。
    func testXP400MockStatusSamplesUseElevenByteFrames() {
        func makeFrame(id: UInt8, payload: [UInt8]) -> Data {
            Data([PTXP400BLEProtocol.preamble, id] + payload + [PTXP400BLEProtocol.terminator])
        }

        let data2Frame = makeFrame(
            id: PTXP400BLEProtocol.data2FrameID,
            payload: [0x00, 0x02, 0x00, 0x00, 0x55, 0x8E, 0x00, 0x00]
        )
        let absFrame = makeFrame(
            id: PTXP400BLEProtocol.absFrameID,
            payload: [0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00]
        )

        XCTAssertEqual(data2Frame.count, PTXP400BLEProtocol.vehicleStatusFrameLength)
        XCTAssertEqual(absFrame.count, PTXP400BLEProtocol.vehicleStatusFrameLength)
        XCTAssertTrue(PTXP400BLEProtocol.isVehicleStatusFrame(data2Frame))
        XCTAssertTrue(PTXP400BLEProtocol.isVehicleStatusFrame(absFrame))
        XCTAssertFalse(PTXP400BLEProtocol.isVehicleStatusFrame(makeFrame(
            id: PTXP400BLEProtocol.data2FrameID,
            payload: [0x00, 0x02, 0x00, 0x00, 0x55, 0x8E, 0x00, 0x00, 0x00]
        )))
        XCTAssertFalse(PTXP400BLEProtocol.isVehicleStatusFrame(makeFrame(
            id: PTXP400BLEProtocol.absFrameID,
            payload: [0x00, 0x00, 0x01]
        )))
    }

    // EN: Credit writes and authentication envelopes must reject malformed lengths and overflow attempts.
    // ES: Las escrituras de créditos y las envolturas de autenticación deben rechazar longitudes malformadas y desbordamientos.
    // 中文：Credits 写入和认证包络必须拒绝错误长度及可能溢出的输入。
    func testXP400BLEStrictCreditsAndAuthenticationBoundaries() {
        XCTAssertNil(PTXP400BLEProtocol.validatedRemoteCreditValue(in: Data()))
        XCTAssertNil(PTXP400BLEProtocol.validatedRemoteCreditValue(in: Data([0x00])))
        XCTAssertNil(PTXP400BLEProtocol.validatedRemoteCreditValue(in: Data([0x1A])))
        XCTAssertNil(PTXP400BLEProtocol.validatedRemoteCreditValue(in: Data([0x01, 0x02])))
        XCTAssertEqual(PTXP400BLEProtocol.validatedRemoteCreditValue(in: Data([0x19])), 25)
        XCTAssertTrue(PTXP400BLEProtocol.canAcceptRemoteCredits(current: 0, adding: 25))
        XCTAssertFalse(PTXP400BLEProtocol.canAcceptRemoteCredits(current: 24, adding: 2))

        let validKey = Data([0x00, 0x00, 0x22, 0x36] + Array(repeating: 0xAA, count: 11))
        XCTAssertTrue(PTXP400BLEProtocol.isValidAuthenticationKeyConfiguration(validKey))
        XCTAssertFalse(PTXP400BLEProtocol.isValidAuthenticationKeyConfiguration(Data(validKey.dropLast())))
        XCTAssertFalse(
            PTXP400BLEProtocol.isValidAuthenticationKeyConfiguration(
                Data([0x00, 0x00, 0x22, 0x35] + Array(repeating: 0xAA, count: 11))
            )
        )
        XCTAssertTrue(PTXP400BLEProtocol.isValidAuthenticationChallenge(Data(repeating: 0x42, count: 20)))
        XCTAssertFalse(PTXP400BLEProtocol.isValidAuthenticationChallenge(Data(repeating: 0x42, count: 19)))
        XCTAssertFalse(PTXP400BLEProtocol.isValidAuthenticationChallenge(Data(repeating: 0x42, count: 21)))
    }

    // EN: Unavailable dashboard models preserve the raw payload and never claim a sentinel is usable.
    // ES: Los modelos no disponibles conservan la carga útil original y nunca declaran utilizable un centinela.
    // 中文：不可用仪表模型必须保留原始 Payload，并明确标记哨兵值不可用。
    func testXP400DashboardUnavailableValueContract() {
        let data1 = PTDashboardData1(
            tripKm: 0,
            odoKm: 0,
            fuelLevelPct: 0,
            avgConsumptionLt: 0,
            rawPayload: Data(repeating: 0xFF, count: 8),
            fuelLevelAvailability: .unavailable,
            averageConsumptionAvailability: .unavailable,
            tripAvailability: .unavailable,
            odometerAvailability: .unavailable
        )
        XCTAssertEqual(data1.rawPayload.count, 8)
        XCTAssertFalse(data1.fuelLevelAvailability.isAvailable)
        XCTAssertFalse(data1.odometerAvailability.isAvailable)

        let data3 = PTDashboardData3(
            autonomyKm: 0,
            distToMaintenance: 0,
            colorMeasur: 0xFF,
            language: 0xFF,
            rawPayload: Data(repeating: 0xFF, count: 8),
            autonomyAvailability: .unavailable,
            maintenanceDistanceAvailability: .unavailable,
            configurationAvailability: .unavailable,
            languageAvailability: .unavailable
        )
        XCTAssertEqual(data3.rawPayload.count, 8)
        XCTAssertEqual(data3.unitString, "-")
        XCTAssertEqual(data3.unitType.rawValue, PTConfigUnit.metric.rawValue)
        XCTAssertEqual(data3.languageType.rawValue, PTConfigLanguage.english.rawValue)
        XCTAssertEqual(data3.dashboardColor.rawValue, PTConfigColor.blue.rawValue)
        XCTAssertFalse(data3.autonomyAvailability.isAvailable)
        XCTAssertFalse(data3.maintenanceDistanceAvailability.isAvailable)
    }

    // EN: Handshake writes split across CoreBluetooth callbacks must be reassembled before the state machine sees them.
    // ES: Las escrituras del handshake divididas entre callbacks de CoreBluetooth deben reensamblarse antes de llegar a la máquina de estados.
    // 中文：跨 CoreBluetooth 回调拆分的认证写入必须在进入状态机前完成重组。
    func testXP400BLEInboundReassemblerReassemblesSplitAndMergedHandshakeFrames() {
        let key = Data([0x00, 0x00, 0x22, 0x36] + Array(repeating: 0xAA, count: 11))
        let response = Data((0..<20).map(UInt8.init))
        var merged = key
        merged.append(response)

        var reassembler = PTXP400BLEInboundReassembler()
        reassembler.append(Data(merged.prefix(4)))
        XCTAssertEqual(reassembler.nextFrame(for: .keyConfiguration), .waiting)

        reassembler.append(Data(merged.dropFirst(4)))
        XCTAssertEqual(reassembler.nextFrame(for: .keyConfiguration), .frame(key))
        XCTAssertEqual(reassembler.nextFrame(for: .authenticationResponse), .frame(response))
        XCTAssertEqual(reassembler.nextFrame(for: .randomChallenge), .waiting)
    }

    // EN: Fixed status frames must survive both a split write and two frames merged into one write.
    // ES: Las tramas de estado fijas deben sobrevivir tanto a una escritura dividida como a dos tramas combinadas en una sola escritura.
    // 中文：固定状态帧必须同时正确处理拆分写入和两个帧合并写入。
    func testXP400BLEInboundReassemblerHandlesSplitAndMergedStatusFrames() {
        let firstStatus = Data([0x16, 0x02, 0xFE, 0x00, 0x2D, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00])
        let secondStatus = Data([0x16, 0x04, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x00])
        var merged = Data(firstStatus.prefix(5))
        merged.append(firstStatus.dropFirst(5))
        merged.append(secondStatus)

        var reassembler = PTXP400BLEInboundReassembler()
        reassembler.append(Data(merged.prefix(5)))
        XCTAssertEqual(reassembler.nextFrame(for: .vehicleStatus), .waiting)

        reassembler.append(Data(merged.dropFirst(5)))
        XCTAssertEqual(reassembler.nextFrame(for: .vehicleStatus), .frame(firstStatus))
        XCTAssertEqual(reassembler.nextFrame(for: .vehicleStatus), .frame(secondStatus))
        XCTAssertEqual(reassembler.nextFrame(for: .vehicleStatus), .waiting)
    }

    // EN: A malformed key marker must be dropped while a valid key marker remains recoverable.
    // ES: Un marcador de clave malformado debe descartarse, mientras que un marcador válido debe seguir siendo recuperable.
    // 中文：非法 Key 标记必须被丢弃，但后续合法 Key 标记仍要能够恢复解析。
    func testXP400BLEInboundReassemblerRecoversAfterInvalidKey() {
        let invalidKey = Data([0x00, 0x00, 0x22, 0x35] + Array(repeating: 0xAA, count: 11))
        let validKey = Data([0x00, 0x00, 0x22, 0x36] + Array(repeating: 0xBB, count: 11))
        var reassembler = PTXP400BLEInboundReassembler()

        reassembler.append(invalidKey)
        XCTAssertEqual(reassembler.nextFrame(for: .keyConfiguration), .dropped)
        XCTAssertEqual(reassembler.bufferedByteCount, 0)

        reassembler.append(validKey)
        XCTAssertEqual(reassembler.nextFrame(for: .keyConfiguration), .frame(validKey))
    }

    // EN: Connection frames require their exact 15-byte shape and hexadecimal identity before delivery.
    // ES: Las tramas de conexión requieren exactamente 15 bytes y una identidad hexadecimal válida antes de entregarse.
    // 中文：连接帧只有满足严格 15 字节结构和十六进制身份格式后才能交付。
    func testXP400BLEInboundReassemblerValidatesConnectionFrameAndResynchronizes() {
        let invalidConnection = Data([0x16, 0x01]) + Data("A1B2C3D4E5G6".utf8) + Data([0x00])
        let validConnection = Data([0x16, 0x01]) + Data("A1B2C3D4E5F6".utf8) + Data([0x00])
        var merged = invalidConnection
        merged.append(validConnection)

        var reassembler = PTXP400BLEInboundReassembler()
        reassembler.append(merged)
        XCTAssertEqual(reassembler.nextFrame(for: .connectionFrame), .dropped)
        XCTAssertEqual(reassembler.nextFrame(for: .connectionFrame), .frame(validConnection))
    }

    // EN: Raw 20-byte challenge phases wait for the final byte and reject a duplicate from the preceding phase.
    // ES: Las fases de desafío sin delimitador esperan el vigésimo byte y rechazan un duplicado de la fase anterior.
    // 中文：无分隔符的 20 字节挑战阶段会等待最后一个字节，并拒绝前一阶段的重复帧。
    func testXP400BLEInboundReassemblerHandlesRawChallengeBoundaryAndDuplicate() {
        let authenticationResponse = Data(repeating: 0x42, count: 20)
        let randomChallenge = Data((0..<20).map { UInt8($0 + 1) })
        var reassembler = PTXP400BLEInboundReassembler()

        reassembler.append(authenticationResponse)
        XCTAssertEqual(reassembler.nextFrame(for: .authenticationResponse), .frame(authenticationResponse))

        reassembler.append(authenticationResponse)
        XCTAssertEqual(reassembler.nextFrame(for: .randomChallenge), .dropped)

        reassembler.append(Data(randomChallenge.prefix(19)))
        XCTAssertEqual(reassembler.nextFrame(for: .randomChallenge), .waiting)
        reassembler.append(Data(randomChallenge.suffix(1)))
        XCTAssertEqual(reassembler.nextFrame(for: .randomChallenge), .frame(randomChallenge))
    }

    // EN: Navigation adapters must fall back from undocumented values to the safe straight maneuver.
    // ES: Los adaptadores de navegación deben volver a la maniobra recta segura desde valores no documentados.
    // 中文：导航适配层遇到未确认动作码时必须安全回退为直行。
    func testXP400BLEContractRejectsUndocumentedManeuverCodes() {
        XCTAssertEqual(PTXP400BLEProtocol.normalizedManeuverCode(0x2E), 0x2E)
        XCTAssertEqual(PTXP400BLEProtocol.normalizedManeuverCode(0x2F), 0x2F)
        XCTAssertEqual(PTXP400BLEProtocol.normalizedManeuverCode(0x2D), 0x01)
        XCTAssertEqual(PTXP400BLEProtocol.normalizedManeuverCode(0x30), 0x01)
        XCTAssertEqual(PTXP400BLEProtocol.normalizedManeuverCode(0x31), 0x01)
    }

    // EN: Large JSONL captures must produce bounded summaries without loading every frame into memory.
    // ES: Las capturas JSONL grandes deben producir resúmenes limitados sin cargar todos los frames en memoria.
    // 中文：大型 JSONL 抓包必须只生成有界摘要，不能把所有帧一次性加载进内存。
    func testCANStreamingAnalyzerBuildsBoundedSummaries() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PTCANStreaming-(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }

        let frames = [
            PTCANFrame(
                timestamp: 1_700_000_000,
                sequence: 1,
                direction: .rx,
                rawLine: "7E8 03 41 0C 1A",
                header: "7E8",
                dataHex: "410C1A",
                dlc: 3
            ),
            PTCANFrame(
                timestamp: 1_700_000_001,
                sequence: 2,
                direction: .rx,
                rawLine: "7E8 03 41 0C 1B",
                header: "7E8",
                dataHex: "410C1B",
                dlc: 3
            )
        ]
        let encoder = JSONEncoder()
        let jsonl = try frames
            .map { String(decoding: try encoder.encode($0), as: UTF8.self) }
            .joined(separator: "\n")
        try Data(jsonl.utf8).write(to: url, options: .atomic)

        let result = try PTCANCaptureStreamAnalyzer.analyzeJSONL(
            at: url,
            maximumResults: 1,
            chunkSize: 32
        )

        XCTAssertEqual(result.decodedFrameCount, 2)
        XCTAssertEqual(result.invalidLineCount, 0)
        XCTAssertEqual(result.summaries.count, 1)
        XCTAssertEqual(result.summaries.first?.header, "7E8")
        XCTAssertEqual(result.summaries.first?.payloadVariants, 2)
    }

    // EN: Fuel calibration must follow entry chronology and break after a rollback or non-full refill.
    // ES: La calibración debe seguir la cronología y romperse tras un retroceso o un repostaje no lleno.
    // 中文：油耗校准必须按录入时间计算，并在里程回拨或非满箱加油后中断链路。
    func testFuelCalibrationRejectsChronologyRollbacks() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let records = [
            PTGarageRefuelRecord(date: start, odometerKm: 100, liters: 5, isFullTank: true),
            PTGarageRefuelRecord(date: start.addingTimeInterval(60), odometerKm: 200, liters: 5, isFullTank: true),
            PTGarageRefuelRecord(date: start.addingTimeInterval(120), odometerKm: 50, liters: 5, isFullTank: true),
            PTGarageRefuelRecord(date: start.addingTimeInterval(180), odometerKm: 150, liters: 5, isFullTank: true)
        ]

        let samples = PTFuelRangeCalculator.samples(from: records)

        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples.first?.litersPer100Km ?? -1, 5, accuracy: 0.001)
    }

    // EN: Readiness must remain deterministic and deduplicate repeated attention reasons.
    // ES: La preparación debe ser determinista y eliminar motivos de atención repetidos.
    // 中文：出发检查必须保持确定性，并去除重复的注意原因。
    func testRideReadinessUsesSafeAttentionState() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let connectedDashboard = PTVehicleLinkSnapshot(
            state: .connected,
            transport: .dashboardBluetooth,
            updatedAt: now
        )
        let vehicle = PTVehicleSnapshot(
            dashboard: connectedDashboard,
            obd: .idle,
            updatedAt: now
        )
        let report = PTRideReadinessEvaluator.evaluate(
            vehicleName: "XP400 GT",
            vehicle: vehicle,
            fuelLevelPercent: 10,
            rangeEstimate: nil,
            batteryVoltage: 11.5,
            maintenanceAdvice: PTRideMaintenanceAdvice(state: .dueSoon, distanceToMaintenanceKm: 200),
            pttPeerCount: 1,
            pttLocationSharingEnabled: false,
            dataUpdatedAt: now,
            now: now
        )

        XCTAssertEqual(report.state, .attention)
        XCTAssertEqual(report.issues.count, Set(report.issues).count)
        XCTAssertTrue(report.issues.contains(.lowFuel))
        XCTAssertTrue(report.issues.contains(.rangeUnavailable))
        XCTAssertTrue(report.issues.contains(.batteryLow))
        XCTAssertTrue(report.issues.contains(.maintenanceRequired))
        XCTAssertTrue(report.issues.contains(.pttLocationSharingDisabled))
    }

    // EN: A garage tombstone must prevent an older vehicle record from being resurrected by cloud merge.
    // ES: Una lápida del garaje debe impedir que la fusión en la nube resucite un vehículo antiguo.
    // 中文：车库删除墓碑必须阻止云端合并复活较旧的车辆记录。
    func testGarageCloudMergeHonorsVehicleDeletion() {
        let vehicleID = UUID()
        let profile = PTMotorcycleProfile(id: vehicleID, name: "XP400 GT")
        let local = PTGarageCloudDocument(
            local: PTMotorcycleGarageDocument(selectedVehicleID: vehicleID, vehicles: [profile])
        )
        let deletionDate = Date(timeIntervalSince1970: 1_700_000_100)
        let remote = PTGarageCloudDocument(
            selectedVehicleID: nil,
            vehicles: [],
            deletedVehicleIDs: [vehicleID.uuidString: deletionDate],
            modifiedAt: deletionDate
        )

        let merged = PTGarageCloudDocument.merge(local, remote)

        XCTAssertTrue(merged.vehicles.isEmpty)
        XCTAssertEqual(merged.deletedVehicleIDs[vehicleID.uuidString], deletionDate)
    }

    // EN: Child-record tombstones must survive a merge without resurrecting a deleted maintenance item.
    // ES: Las lápidas de registros secundarios deben sobrevivir a la fusión sin resucitar un mantenimiento eliminado.
    // 中文：子记录删除墓碑必须在合并后保留，不能复活已删除的保养项目。
    func testGarageCloudMergeHonorsMaintenanceTombstone() {
        let vehicleID = UUID()
        let maintenanceID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let deletionDate = createdAt.addingTimeInterval(120)
        let record = PTGarageMaintenanceRecord(
            id: maintenanceID,
            title: "Oil",
            completedAt: createdAt,
            mileageKm: 1_000,
            updatedAt: createdAt
        )
        let localProfile = PTMotorcycleProfile(
            id: vehicleID,
            name: "XP400 GT",
            maintenanceRecords: [record],
            updatedAt: createdAt
        )
        let remoteProfile = PTMotorcycleProfile(
            id: vehicleID,
            name: "XP400 GT",
            deletedMaintenanceIDs: [maintenanceID.uuidString: deletionDate],
            updatedAt: deletionDate
        )
        let local = PTGarageCloudDocument(
            local: PTMotorcycleGarageDocument(selectedVehicleID: vehicleID, vehicles: [localProfile])
        )
        let remote = PTGarageCloudDocument(
            local: PTMotorcycleGarageDocument(selectedVehicleID: vehicleID, vehicles: [remoteProfile])
        )

        let merged = PTGarageCloudDocument.merge(local, remote)

        XCTAssertTrue(merged.vehicles.first?.maintenanceRecords.isEmpty == true)
        XCTAssertEqual(
            merged.vehicles.first?.deletedMaintenanceIDs?[maintenanceID.uuidString],
            deletionDate
        )
    }

    // EN: Peer location packets must preserve their expiry contract through serialization.
    // ES: Los paquetes de ubicación deben conservar su contrato de caducidad al serializarse.
    // 中文：车友位置数据包序列化后必须保留过期时间契约。
    func testPeerLocationRoundTripKeepsExpiry() throws {
        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let source = PTPeerLocation(
            lat: 31.2304,
            lon: 121.4737,
            course: 90,
            speed: 30,
            originalSender: "rider-1",
            ttl: 10,
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(15)
        )
        let data = try JSONEncoder().encode(source)
        let restored = try JSONDecoder().decode(PTPeerLocation.self, from: data)

        XCTAssertEqual(restored.schemaVersion, PTPeerLocation.currentSchemaVersion)
        XCTAssertEqual(restored.messageID, source.messageID)
        XCTAssertEqual(restored.expiresAt, source.expiresAt)
        XCTAssertTrue(restored.isValid)
    }

    private func makeRoutePoint(timestamp: Date, brakingG: Double) -> PTRoutePoint {
        PTRoutePoint(
            lat: 31.2304,
            lon: 121.4737,
            altitude: 4,
            timestamp: timestamp,
            speed: 60,
            rpm: 4_000,
            leanAngle: 10,
            gForceY: brakingG,
            gForceX: 0,
            gForceZ: 0,
            slipRatio: 0
        )
    }

    // EN: Create deterministic depth buffers for LiDAR tests without requiring a real camera.
    // ES: Crea buffers de profundidad deterministas para probar LiDAR sin una cámara real.
    // 中文：为 LiDAR 测试创建确定性的深度缓冲区，不依赖真实摄像头。
    private func makeFloatPixelBuffer(
        width: Int,
        height: Int,
        value: (Int, Int) -> Float32
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let result = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_DepthFloat32,
            nil,
            &buffer
        )
        guard result == kCVReturnSuccess, let buffer else {
            throw NSError(domain: "PTCoreTests", code: Int(result), userInfo: [
                NSLocalizedDescriptionKey: "Unable to create float depth buffer"
            ])
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else {
            throw NSError(domain: "PTCoreTests", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Depth buffer has no base address"
            ])
        }

        let rowStride = CVPixelBufferGetBytesPerRow(buffer) / MemoryLayout<Float32>.stride
        let pixels = baseAddress.assumingMemoryBound(to: Float32.self)
        for y in 0..<height {
            for x in 0..<width {
                pixels[y * rowStride + x] = value(x, y)
            }
        }
        return buffer
    }

    // EN: Create deterministic confidence buffers for LiDAR tests.
    // ES: Crea buffers de confianza deterministas para probar LiDAR.
    // 中文：为 LiDAR 测试创建确定性的置信度缓冲区。
    private func makeBytePixelBuffer(
        width: Int,
        height: Int,
        value: (Int, Int) -> UInt8
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let result = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_OneComponent8,
            nil,
            &buffer
        )
        guard result == kCVReturnSuccess, let buffer else {
            throw NSError(domain: "PTCoreTests", code: Int(result), userInfo: [
                NSLocalizedDescriptionKey: "Unable to create confidence buffer"
            ])
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else {
            throw NSError(domain: "PTCoreTests", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Confidence buffer has no base address"
            ])
        }

        let rowStride = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = baseAddress.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                pixels[y * rowStride + x] = value(x, y)
            }
        }
        return buffer
    }

    private func makeTripReport(
        start: Date,
        distanceKm: Double = 12.5,
        avgConsumption: Double = 4.5,
        vehicleID: UUID? = nil,
        id: String = UUID().uuidString
    ) -> PTTripReport {
        let event = PTRideReviewEvent(
            type: .highLean,
            timestamp: start.addingTimeInterval(30),
            latitude: 31.2304,
            longitude: 121.4737,
            peakValue: 45,
            speedKmh: 50,
            severity: 1.2
        )
        return PTTripReport(
            id: id,
            vehicleID: vehicleID,
            startTime: start,
            endTime: start.addingTimeInterval(1_800),
            durationMinutes: 30,
            maxSpeedKmh: 80,
            maxRpm: 6_000,
            startOdoKm: 100,
            endOdoKm: 100 + distanceKm,
            distanceKm: distanceKm,
            avgConsumption: avgConsumption,
            maxLeanAngleLeft: -25,
            maxLeanAngleRight: 20,
            leanAngleTrace: [-5, 25, 10],
            maxAccelerationG: 0.4,
            maxBrakingG: -0.5,
            maxCorneringG: 0.3,
            maxBumpG: 0.4,
            maxPitchUp: 8,
            maxPitchDown: -6,
            gForceYTrace: [0, 0, 0],
            gForceXTrace: [0, 0, 0],
            gForceZTrace: [0, 0, 0],
            pitchTrace: [0, 2, 0],
            relativeAltitudeTrace: [100, 110, 105],
            pressureTrace: [1_000, 1_001, 1_000],
            idleTimeSeconds: 30,
            speedTrace: [20, 40, 30],
            rpmTrace: [2_000, 4_000, 3_000],
            best0To100Time: nil,
            gpsAvgSpeedKmh: 30,
            gpsMaxSpeedKmh: 80,
            gpsMinSpeedKmh: 5,
            gpxFileName: "MotoRide_test.gpx",
            maxSlipRatio: 0,
            heavySlipCount: 0,
            slipRatioTrace: [0, 0, 0],
            offRoadEvents: [],
            distanceSource: .odometer,
            reviewEvents: [event]
        )
    }

    // EN: Focus preferences must round-trip without starting transport work or losing the previous value.
    // ES: Las preferencias de Focus deben conservarse sin iniciar transporte ni perder el valor anterior.
    // 中文：专注模式偏好必须能往返保存，且不能启动传输或丢失原值。
    @available(iOS 17.0, *)
    func testRidingFocusPreferenceRoundTrip() {
        let previousValue = PTMotoFocusDisplayPreferences.isCompactDisplay
        defer { PTMotoFocusDisplayPreferences.setCompactDisplay(previousValue) }

        PTMotoFocusDisplayPreferences.setCompactDisplay(true)
        XCTAssertTrue(PTMotoFocusDisplayPreferences.isCompactDisplay)

        PTMotoFocusDisplayPreferences.setCompactDisplay(false)
        XCTAssertFalse(PTMotoFocusDisplayPreferences.isCompactDisplay)
    }

    // EN: System-control routing is a one-shot hand-off, so a destination cannot be replayed accidentally.
    // ES: El enrutamiento de controles del sistema es de un solo uso para evitar reproducciones accidentales.
    // 中文：系统控件路由是一次性交接，避免目标页面被意外重复打开。
    @available(iOS 18.0, *)
    func testSystemRouteRequestIsOneShot() {
        PTMotoSystemRouteRequest.enqueue(.parking)
        XCTAssertEqual(PTMotoSystemRouteRequest.consume(), .parking)
        XCTAssertNil(PTMotoSystemRouteRequest.consume())
    }

    // EN: Firmware inspection is bounded, deterministic and stores only safe metadata.
    // ES: La inspección del firmware está limitada, es determinista y solo guarda metadatos seguros.
    // 中文：固件检查有大小边界、结果确定，并且只保存安全元数据。
    func testFirmwareInspectionProducesBoundedMetadata() throws {
        let payload = Data([0x7F, 0x45, 0x4C, 0x46]) + Data("XP400\0BOOT\0".utf8)
        let report = try PTFirmwareArtifactInspector.inspect(
            data: payload,
            fileName: "cluster.bin"
        )

        XCTAssertEqual(report.format, .elf)
        XCTAssertEqual(report.byteCount, payload.count)
        XCTAssertEqual(report.headerHex, "7F 45 4C 46 58 50 34 30 30 00 42 4F 4F 54 00")
        XCTAssertEqual(report.sha256Hex.count, 64)
        XCTAssertTrue(report.printableStrings.contains("XP400"))
    }

    // EN: The Build 49 language selector includes Japanese and Russian without dropping existing locales.
    // ES: El selector de idiomas de Build 49 incluye japonés y ruso sin eliminar los locales existentes.
    // 中文：Build49 语言选择器加入日语和俄语，同时保留已有语言。
    @MainActor
    func testBuild49LanguageSelectorIncludesJapaneseAndRussian() {
        let keys = Set(PTDashboardConfig.shared.lauguageModels.map(\.keyName))
        XCTAssertTrue(keys.isSuperset(of: ["zh", "tw", "en", "tr", "fr", "de", "es", "it", "ja", "ru"]))
    }

    // EN: Japanese and Russian must resolve visible app copy instead of returning the Chinese source text.
    // ES: Japonés y ruso deben resolver textos visibles de la app y no devolver el texto fuente chino.
    // 中文：日语和俄语必须解析出可见的 App 文案，不能继续返回中文源文案。
    func testJapaneseAndRussianLanguageRuntimeResolvesVisibleCopy() {
        let japanese = PTWidgetLocalized.string("language_set_title", languageIdentifier: "ja")
        let russian = PTWidgetLocalized.string("language_set_title", languageIdentifier: "ru")

        XCTAssertEqual(japanese, "言語設定")
        XCTAssertEqual(russian, "Настройки языка")
        XCTAssertNotEqual(japanese, "语言设置")
        XCTAssertNotEqual(russian, "语言设置")
    }

    // EN: Garage attachments survive metadata reload and delete their private file together with the record.
    // ES: Los adjuntos del garaje sobreviven a la recarga de metadatos y eliminan el archivo privado junto con el registro.
    // 中文：车库资料重新加载元数据后仍存在，删除记录时也会删除对应私有文件。
    @MainActor
    func testGarageAttachmentStoreRoundTrip() throws {
        let suiteName = "PTCoreTests.garage.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PTGarageTests-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let vehicleID = UUID()
        let store = PTGarageAttachmentStore(
            userDefaults: defaults,
            storageDirectory: directory
        )
        let attachment = try store.importData(
            Data("manual".utf8),
            fileName: "../manual.pdf",
            vehicleID: vehicleID,
            typeIdentifier: "com.adobe.pdf"
        )
        XCTAssertEqual(store.attachments(for: vehicleID).count, 1)
        let fileURL = try XCTUnwrap(store.fileURL(for: attachment))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let restoredStore = PTGarageAttachmentStore(
            userDefaults: defaults,
            storageDirectory: directory
        )
        XCTAssertEqual(restoredStore.attachments(for: vehicleID), [attachment])
        try restoredStore.delete(attachment)
        XCTAssertNil(restoredStore.fileURL(for: attachment))
    }

    // EN: Ride photo records use the same bounded private-storage contract as the gallery UI.
    // ES: Los registros de fotos usan el mismo contrato limitado de almacenamiento privado que la galería.
    // 中文：骑行照片记录与图库 UI 使用相同的有界私有存储契约。
    @MainActor
    func testRidePhotoAttachmentStoreRoundTrip() throws {
        let suiteName = "PTCoreTests.photos.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PTRidePhotoTests-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = PTRidePhotoAttachmentStore(
            userDefaults: defaults,
            storageDirectory: directory
        )
        let attachment = try store.add(
            data: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            fileName: "ride.jpg",
            tripID: "trip-48"
        )
        XCTAssertEqual(store.attachments(for: "trip-48"), [attachment])

        let restoredStore = PTRidePhotoAttachmentStore(
            userDefaults: defaults,
            storageDirectory: directory
        )
        XCTAssertEqual(restoredStore.attachments(for: "trip-48"), [attachment])
        try restoredStore.delete(attachment)
        XCTAssertNil(restoredStore.fileURL(for: attachment))
    }

    // EN: SharePlay snapshots cap the waypoint payload before it reaches GroupActivities.
    // ES: Las instantáneas de SharePlay limitan los puntos antes de enviarlos a GroupActivities.
    // 中文：SharePlay 快照在进入 GroupActivities 前限制路点数量。
    @available(iOS 17.0, *)
    func testRoadbookShareSnapshotIsBounded() {
        let waypoints = (0..<70).map {
            PTCruiseWaypoint(
                latitude: 31.0 + Double($0) * 0.001,
                longitude: 121.0 + Double($0) * 0.001,
                instruction: "WP\($0)",
                maneuverCode: PTManeuverMap.straight
            )
        }
        let roadbook = PTRoadbook(name: "Build 48", waypoints: waypoints)
        let snapshot = PTRoadbookShareSnapshot(roadbook: roadbook)
        XCTAssertEqual(snapshot.waypoints.count, 64)
    }

    // EN: Navigation progress remains bounded and handles a zero-length route without NaN or division by zero.
    // ES: El progreso de navegación permanece acotado y maneja una ruta de longitud cero sin NaN ni división por cero.
    // 中文：导航进度始终在边界内，零长度路线也不会出现 NaN 或除零。
    @MainActor
    func testNavigationProgressIsSafeForLiveActivity() {
        XCTAssertEqual(
            PTNavigationSessionCoordinator.normalizedProgress(
                remainingDistanceMeters: 500,
                totalDistanceMeters: 1_000
            ),
            0.5,
            accuracy: 0.001
        )
        XCTAssertEqual(
            PTNavigationSessionCoordinator.normalizedProgress(
                remainingDistanceMeters: 3_000,
                totalDistanceMeters: 1_000
            ),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            PTNavigationSessionCoordinator.normalizedProgress(
                remainingDistanceMeters: 0,
                totalDistanceMeters: 0
            ),
            1,
            accuracy: 0.001
        )
        XCTAssertEqual(
            PTNavigationSessionCoordinator.normalizedProgress(
                remainingDistanceMeters: .nan,
                totalDistanceMeters: 1_000
            ),
            0,
            accuracy: 0.001
        )
    }

    // EN: Disconnect state clears dashboard-only telemetry while preserving an active OBD source.
    // ES: El estado de desconexión limpia la telemetría exclusiva del tablero y conserva una fuente OBD activa.
    // 中文：断开状态会清理仅来自仪表盘的数据，同时保留仍在线的 OBD 数据源。
    @MainActor
    func testMotoInfoStateResetPreservesOBDValues() {
        var state = PTMotoInfoViewState(
            dashboardConnected: true,
            obdConnected: true,
            speedKmh: 42,
            engineRpm: 2_800,
            lastUpdateAt: Date(),
            dataSource: "dashboard"
        )

        state.resetDashboard()

        XCTAssertFalse(state.dashboardConnected)
        XCTAssertTrue(state.obdConnected)
        XCTAssertEqual(state.speedKmh ?? 0, 42, accuracy: 0.001)
        XCTAssertEqual(state.engineRpm ?? 0, 2_800, accuracy: 0.001)
        XCTAssertNil(state.lastUpdateAt)
        XCTAssertTrue(state.dataSource.isEmpty)
    }

    // EN: LRC parsing must preserve multiple timestamps, apply offsets, and ignore metadata tags.
    // ES: El análisis LRC debe conservar varias marcas de tiempo, aplicar desplazamientos e ignorar metadatos.
    // 中文：LRC 解析必须保留多个时间戳、应用偏移量，并忽略元数据标签。
    func testLyricsParserSupportsLRCOffsetAndMultipleTimestamps() {
        let lyrics = """
        [offset:-100]
        [00:01.50][00:02.50]Hello
        [ar:Artist]
        [00:03.00]World
        """

        let lines = PTLyricsParser.parseSynced(lyrics)

        XCTAssertEqual(lines?.count, 3)
        XCTAssertEqual(lines?[0].text, "Hello")
        XCTAssertEqual(lines?[0].startTime ?? -1, 1.4, accuracy: 0.001)
        XCTAssertEqual(lines?[1].startTime ?? -1, 2.4, accuracy: 0.001)
        XCTAssertEqual(lines?[2].text, "World")
        XCTAssertEqual(lines?[2].startTime ?? -1, 2.9, accuracy: 0.001)
    }

    // EN: Plain lyrics must remain readable when a source has no valid LRC timestamps.
    // ES: Las letras simples deben seguir siendo legibles cuando la fuente no tiene marcas LRC válidas.
    // 中文：来源没有有效 LRC 时间戳时，纯文本歌词仍必须可读。
    func testLyricsParserFallsBackToPlainText() {
        let text = "line one\n\nline two"

        XCTAssertNil(PTLyricsParser.parseSynced(text))
        XCTAssertEqual(
            PTLyricsParser.parsePlain(text),
            [
                PTLyricLine(startTime: nil, text: "line one"),
                PTLyricLine(startTime: nil, text: "line two")
            ]
        )
    }

    // EN: Telemetry fusion must update one field without erasing independent values.
    // ES: La fusión de telemetría debe actualizar un campo sin borrar valores independientes.
    // 中文：遥测融合更新单个字段时，不能擦除其他独立数值。
    func testVehicleTelemetryFusionRetainsIndependentFields() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var engine = PTVehicleTelemetryFusionEngine()
        engine.updateFuel(80, source: .dashboardBluetooth, at: date)
        engine.updateDashboardSpeed(42, source: .dashboardBluetooth, at: date)
        engine.updateOBDSpeed(41, source: .obdBluetooth, at: date)
        engine.updateRPM(4_000, source: .dashboardBluetooth, at: date)
        engine.updateRPM(4_100, source: .obdBluetooth, at: date.addingTimeInterval(0.1))
        engine.updateMaintenanceFlag(0, source: .dashboardBluetooth, at: date)

        XCTAssertEqual(engine.snapshot.fuelPercent?.value, 80)
        XCTAssertEqual(engine.snapshot.dashboardSpeedKmh?.value ?? 0, 42, accuracy: 0.001)
        XCTAssertEqual(engine.snapshot.obdSpeedKmh?.value ?? 0, 41, accuracy: 0.001)

        engine.clearDashboard()
        XCTAssertEqual(engine.snapshot.engineRPM?.value, 4_100)
        XCTAssertEqual(engine.snapshot.maintenanceFlag?.value, nil)

        engine.clearOBD()
        XCTAssertNil(engine.snapshot.engineRPM)
    }

    // EN: Wheel mismatch requires persistence and rejects Mock data from safety conclusions.
    // ES: La diferencia de ruedas necesita persistencia y rechaza datos simulados para conclusiones de seguridad.
    // 中文：轮速差异必须持续出现才成立，并且不能用 Mock 数据得出安全结论。
    func testWheelSpeedConsistencyRequiresThreeRealSamples() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = PTWheelSpeedConsistencyTracker()

        for offset in 0..<2 {
            let timestamp = start.addingTimeInterval(Double(offset) * 0.2)
            let rear = PTTelemetrySample(value: 40.0, source: PTVehicleTelemetrySource.dashboardBluetooth, capturedAt: timestamp)
            let front = PTTelemetrySample(value: 20.0, source: PTVehicleTelemetrySource.dashboardBluetooth, capturedAt: timestamp)
            XCTAssertNotEqual(tracker.update(rear: rear, front: front, at: timestamp).state, .mismatch)
        }

        let finalTimestamp = start.addingTimeInterval(0.4)
        let finalRear = PTTelemetrySample(value: 40.0, source: PTVehicleTelemetrySource.dashboardBluetooth, capturedAt: finalTimestamp)
        let finalFront = PTTelemetrySample(value: 20.0, source: PTVehicleTelemetrySource.dashboardBluetooth, capturedAt: finalTimestamp)
        XCTAssertEqual(tracker.update(rear: finalRear, front: finalFront, at: finalTimestamp).state, .mismatch)

        var mockTracker = PTWheelSpeedConsistencyTracker()
        let mockRear = PTTelemetrySample(value: 40.0, source: PTVehicleTelemetrySource.dashboardMock, capturedAt: start)
        let mockFront = PTTelemetrySample(value: 20.0, source: PTVehicleTelemetrySource.dashboardMock, capturedAt: start)
        XCTAssertEqual(mockTracker.update(rear: mockRear, front: mockFront, at: start).state, .unavailable)

        var unresolvedTracker = PTWheelSpeedConsistencyTracker()
        let unresolvedRear = PTTelemetrySample(value: 40.0, source: .unknown, capturedAt: start)
        let unresolvedFront = PTTelemetrySample(value: 20.0, source: .unknown, capturedAt: start)
        XCTAssertEqual(
            unresolvedTracker.update(rear: unresolvedRear, front: unresolvedFront, at: start).state,
            .unavailable
        )
    }

    // EN: Battery health summaries include real observations only and expose phase coverage.
    // ES: Los resúmenes de batería solo incluyen observaciones reales y muestran la cobertura de fases.
    // 中文：电瓶摘要只统计真实观测，并暴露各发动机阶段的覆盖情况。
    func testBatteryHealthSummaryIgnoresMockObservations() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let observations = [
            PTBatteryObservation(voltage: 12.6, engineStatus: 0, source: .dashboardBluetooth, capturedAt: date),
            PTBatteryObservation(voltage: 10.8, engineStatus: 1, source: .dashboardBluetooth, capturedAt: date),
            PTBatteryObservation(voltage: 14.1, engineStatus: 2, source: .dashboardBluetooth, capturedAt: date),
            PTBatteryObservation(voltage: 1.0, engineStatus: 2, source: .dashboardMock, capturedAt: date)
        ]

        let summary = PTBatteryHealthAnalyzer.summarize(observations: observations, capturedAt: date)

        XCTAssertEqual(summary.observationCount, 3)
        XCTAssertEqual(summary.restingMedianVoltage ?? 0, 12.6, accuracy: 0.001)
        XCTAssertEqual(summary.crankingMinimumVoltage ?? 0, 10.8, accuracy: 0.001)
        XCTAssertEqual(summary.runningMedianVoltage ?? 0, 14.1, accuracy: 0.001)
        XCTAssertEqual(summary.confidence, 0.25, accuracy: 0.001)
    }

    // EN: Turn-signal reminders require all real riding thresholds, notify once, and reset when the signal is off.
    // ES: Los avisos de intermitente requieren todos los umbrales reales, avisan una vez y se reinician al apagarlo.
    // 中文：转向灯提醒必须满足真实行驶门槛，只提醒一次，并在关闭转向灯后重置。
    func testTurnSignalReminderRequiresRealRidingThresholdsAndResets() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = PTTurnSignalReminderTracker()

        XCTAssertFalse(
            tracker.update(
                isActive: true,
                isHazard: false,
                speedKmh: 36,
                source: .dashboardMock,
                at: start
            )
        )

        XCTAssertFalse(
            tracker.update(
                isActive: true,
                isHazard: false,
                speedKmh: 36,
                source: .dashboardBluetooth,
                at: start
            )
        )
        XCTAssertFalse(
            tracker.update(
                isActive: true,
                isHazard: false,
                speedKmh: 36,
                source: .dashboardBluetooth,
                at: start.addingTimeInterval(29)
            )
        )
        XCTAssertTrue(
            tracker.update(
                isActive: true,
                isHazard: false,
                speedKmh: 36,
                source: .dashboardBluetooth,
                at: start.addingTimeInterval(30)
            )
        )
        XCTAssertFalse(
            tracker.update(
                isActive: true,
                isHazard: false,
                speedKmh: 36,
                source: .dashboardBluetooth,
                at: start.addingTimeInterval(32)
            )
        )

        XCTAssertFalse(
            tracker.update(
                isActive: false,
                isHazard: false,
                speedKmh: 0,
                source: .dashboardBluetooth,
                at: start.addingTimeInterval(33)
            )
        )
        XCTAssertFalse(tracker.didNotify)
        XCTAssertEqual(tracker.distanceMeters, 0, accuracy: 0.001)
    }

    // EN: ABS warnings require real motion and three seconds of persistence, then become one-shot until recovery.
    // ES: Los avisos ABS requieren movimiento real durante tres segundos y luego son únicos hasta recuperarse.
    // 中文：ABS 提醒必须真实行驶并持续三秒，触发后直到恢复前只提醒一次。
    func testABSWarningRequiresPersistenceAndResetsAfterRecovery() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = PTABSWarningTracker()

        XCTAssertFalse(
            tracker.update(
                isAbnormal: true,
                speedKmh: 20,
                source: .dashboardMock,
                at: start
            )
        )
        XCTAssertFalse(
            tracker.update(
                isAbnormal: true,
                speedKmh: 20,
                source: .dashboardBluetooth,
                at: start
            )
        )
        XCTAssertFalse(
            tracker.update(
                isAbnormal: true,
                speedKmh: 20,
                source: .dashboardBluetooth,
                at: start.addingTimeInterval(2.9)
            )
        )
        XCTAssertTrue(
            tracker.update(
                isAbnormal: true,
                speedKmh: 20,
                source: .dashboardBluetooth,
                at: start.addingTimeInterval(3)
            )
        )
        XCTAssertFalse(
            tracker.update(
                isAbnormal: true,
                speedKmh: 20,
                source: .dashboardBluetooth,
                at: start.addingTimeInterval(4)
            )
        )

        XCTAssertFalse(
            tracker.update(
                isAbnormal: false,
                speedKmh: 20,
                source: .dashboardBluetooth,
                at: start.addingTimeInterval(5)
            )
        )
        XCTAssertFalse(tracker.didNotify)
    }

    // EN: A/B/A evidence reaches candidate status only after repeatable changes and Data3 confirmation.
    // ES: La evidencia A/B/A solo es candidata tras cambios repetibles y confirmación de Data3.
    // 中文：A/B/A 证据只有在变化可重复且获得 Data3 确认后才进入候选状态。
    func testProtocolExperimentScoringNeverAutoPromotes() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let strong = PTProtocolExperimentReport(
            setting: .color,
            startedAt: start,
            endedAt: start.addingTimeInterval(20),
            markers: [
                PTProtocolExperimentMarker(phase: .baseline, capturedAt: start, value: 1, data3Confirmed: false),
                PTProtocolExperimentMarker(phase: .firstA, capturedAt: start.addingTimeInterval(5), value: 1, data3Confirmed: true),
                PTProtocolExperimentMarker(phase: .b, capturedAt: start.addingTimeInterval(10), value: 2, data3Confirmed: true),
                PTProtocolExperimentMarker(phase: .secondA, capturedAt: start.addingTimeInterval(15), value: 1, data3Confirmed: false)
            ]
        )
        XCTAssertEqual(strong.candidateScore, 100)
        XCTAssertEqual(strong.candidateStatus, .candidate)

        let weak = PTProtocolExperimentReport(
            setting: .language,
            startedAt: start,
            endedAt: start.addingTimeInterval(20),
            markers: [
                PTProtocolExperimentMarker(phase: .baseline, capturedAt: start, value: nil, data3Confirmed: false),
                PTProtocolExperimentMarker(phase: .firstA, capturedAt: start.addingTimeInterval(5), value: 1, data3Confirmed: false),
                PTProtocolExperimentMarker(phase: .b, capturedAt: start.addingTimeInterval(10), value: 2, data3Confirmed: false),
                PTProtocolExperimentMarker(phase: .secondA, capturedAt: start.addingTimeInterval(15), value: 3, data3Confirmed: false)
            ],
            targetLanguageRawValue: Int(PTConfigLanguage.french.rawValue)
        )
        XCTAssertEqual(weak.candidateScore, 40)
        XCTAssertEqual(weak.candidateStatus, PTProtocolExperimentCandidateStatus.insufficient)
        XCTAssertEqual(weak.targetLanguageRawValue, Int(PTConfigLanguage.french.rawValue))
    }

    // EN: Battery history is bounded to one summary per UTC day and stays isolated per vehicle.
    // ES: El historial de batería se limita a un resumen por día UTC y permanece aislado por vehículo.
    // 中文：电瓶历史按 UTC 每天一条摘要并按车辆隔离，且始终保持有界。
    @MainActor
    func testBatteryHealthHistoryIsDailyBoundedAndVehicleOwned() throws {
        let suiteName = "PTBatteryHealthHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PTBatteryHealthHistoryStore(defaults: defaults)
        let firstVehicleID = UUID()
        let secondVehicleID = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let summary = PTBatteryHealthSummary(
            capturedAt: start,
            restingMedianVoltage: 12.6,
            observationCount: 1
        )

        XCTAssertTrue(store.record(summary: summary, for: firstVehicleID, at: start))
        XCTAssertFalse(store.record(summary: summary, for: firstVehicleID, at: start.addingTimeInterval(60)))
        for day in 1...366 {
            XCTAssertTrue(
                store.record(
                    summary: summary,
                    for: firstVehicleID,
                    at: start.addingTimeInterval(Double(day) * 86_400)
                )
            )
        }

        XCTAssertEqual(store.summaries(for: firstVehicleID).count, PTBatteryHealthHistoryStore.maximumDailySummaryCount)
        XCTAssertTrue(store.summaries(for: secondVehicleID).isEmpty)
    }
}

// EN: Build67 tests protect the corrected XP400 dashboard field boundaries and raw evidence.
// ES: Las pruebas de Build67 protegen los límites corregidos de campos y evidencia sin procesar del tablero XP400.
// 中文：Build67 测试保护 XP400 仪表修正后的字段边界和原始证据。
@MainActor
final class PTBuild67DashboardProtocolTests: XCTestCase {
    private func frame(id: UInt8, payload: [UInt8]) -> Data {
        Data([0x16, id] + payload + [0x00])
    }

    func testData2DecodesConfirmedRTCAndLeavesUnresolvedBitsRaw() throws {
        let samples: [([UInt8], String)] = [
            ([0xE5, 0xDE, 0x90], "18:55:57"),
            ([0x01, 0xE2, 0x90], "18:56:00"),
            ([0x25, 0x06, 0x98], "19:01:09")
        ]

        for (rtcBytes, expectedTime) in samples {
            PTBluetoothServerManager.shared.parseDashboardFrame(
                frame(
                    id: PTXP400BLEProtocol.data2FrameID,
                    payload: rtcBytes + [0x00, 0x50, 0x91, 0x00, 0x00]
                )
            )

            let data2 = try XCTUnwrap(PTBluetoothServerManager.shared.latestData2)
            XCTAssertEqual(data2.clock?.displayString, expectedTime)
            XCTAssertNil(data2.backlightMode)
            XCTAssertNil(data2.batteryDisplayState)
            XCTAssertNil(data2.isKickstandDown)
        }

        let finalData2 = try XCTUnwrap(PTBluetoothServerManager.shared.latestData2)
        XCTAssertEqual(finalData2.rawByte0LowBits, 0x01)
        XCTAssertEqual(finalData2.rawByte2LowBits, 0x00)
    }

    func testData2EngineUsesLowBitsWhileMinuteUsesHighBits() throws {
        PTBluetoothServerManager.shared.parseDashboardFrame(
            frame(
                id: PTXP400BLEProtocol.data2FrameID,
                payload: [0x25, 0x5C, 0x98, 0x00, 0x50, 0x91, 0x00, 0x00]
            )
        )

        let data2 = try XCTUnwrap(PTBluetoothServerManager.shared.latestData2)
        XCTAssertEqual(data2.clock?.minute, UInt8(0x5C >> 2))
        XCTAssertEqual(data2.engineStatus, 0)
        XCTAssertEqual(data2.engineAvailability, .available)
    }

    func testInvalidData2RTCIsNotPublishedAsAClock() throws {
        PTBluetoothServerManager.shared.parseDashboardFrame(
            frame(
                id: PTXP400BLEProtocol.data2FrameID,
                payload: [0xFF, 0xFF, 0xFF, 0x00, 0x50, 0x91, 0x00, 0x00]
            )
        )

        let data2 = try XCTUnwrap(PTBluetoothServerManager.shared.latestData2)
        XCTAssertNil(data2.clock)
        XCTAssertEqual(data2.engineAvailability, .unavailable)
    }

    func testControlSeparatesTCSModeAndReadyFlag() throws {
        PTDashboardProtocolDiagnostics.shared.resetSession()
        PTBluetoothServerManager.shared.parseDashboardFrame(
            frame(
                id: PTXP400BLEProtocol.controlFrameID,
                payload: [0xF0, 0x00, 0x40, 0x82, 0x13, 0x88, 0x27, 0x10]
            )
        )

        let ready = try XCTUnwrap(PTBluetoothServerManager.shared.latestControl)
        XCTAssertEqual(ready.tcsMode, .mode1)
        XCTAssertEqual(ready.tcsModeRaw, 0x02)
        XCTAssertEqual(ready.controlFlagsRaw, 0x82)
        XCTAssertEqual(ready.rollingCounterRaw, 0xF0)
        XCTAssertTrue(ready.isTcsSystemReady)

        PTBluetoothServerManager.shared.parseDashboardFrame(
            frame(
                id: PTXP400BLEProtocol.controlFrameID,
                payload: [0xF5, 0x00, 0x40, 0x02, 0x13, 0x88, 0x27, 0x10]
            )
        )
        let notReady = try XCTUnwrap(PTBluetoothServerManager.shared.latestControl)
        XCTAssertEqual(notReady.tcsMode, .mode1)
        XCTAssertFalse(notReady.isTcsSystemReady)
        XCTAssertEqual(notReady.rollingCounterRaw, 0xF5)
    }

    func testRollingCounterUsesModuloDistance() {
        XCTAssertEqual(PTDashboardRollingCounter.delta(from: 0xF0, to: 0xF5), 5)
        XCTAssertEqual(PTDashboardRollingCounter.delta(from: 0xFA, to: 0x00), 6)
        XCTAssertEqual(PTDashboardRollingCounter.delta(from: 0x00, to: 0x00), 0)
    }

    func testABSKeepsWheelSpeedAndMarksWarningAsUnknown() throws {
        PTBluetoothServerManager.shared.parseDashboardFrame(
            frame(
                id: PTXP400BLEProtocol.absFrameID,
                payload: [0x03, 0x10, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00]
            )
        )

        let abs = try XCTUnwrap(PTBluetoothServerManager.shared.latestAbsStatus)
        XCTAssertEqual(abs.frontWheelSpeedKmh, 7.84, accuracy: 0.001)
        XCTAssertEqual(abs.absWarningState, .unknown)
        XCTAssertEqual(abs.rawByte0, 0x03)
        XCTAssertEqual(abs.rawByte1, 0x10)
        XCTAssertEqual(abs.rawByte2, 0x01)
    }

    func testPacketSnapshotIsSerializableAndDiagnosticsRemainBounded() throws {
        let diagnostics = PTDashboardProtocolDiagnostics.shared
        diagnostics.clearSnapshots()
        diagnostics.logLevel = .normal
        defer {
            diagnostics.logLevel = .normal
            diagnostics.resetSession()
        }

        let snapshot = diagnostics.record(
            frameID: PTXP400BLEProtocol.data2FrameID,
            rawData: frame(id: PTXP400BLEProtocol.data2FrameID, payload: [0x01, 0x02]),
            payload: Data([0x01, 0x02]),
            decodedSummary: "DATA2 RTC: 00:00:00"
        )
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(PTDashboardPacketSnapshot.self, from: encoded)

        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(snapshot.rawHexString, "16 03 01 02 00")
        XCTAssertLessThanOrEqual(diagnostics.recentSnapshots.count, PTDashboardProtocolDiagnostics.maximumSnapshotCount)
    }
}

// EN: The actor keeps fallback call-count assertions race-free under Swift concurrency.
// ES: El actor mantiene seguras las aserciones de llamadas de reserva bajo concurrencia de Swift.
// 中文：使用 actor 让 Swift 并发测试中的备用调用次数断言不发生数据竞争。
private actor PTRouteWeatherCallCounter {
    private(set) var value = 0

    func increment() -> Int {
        value += 1
        return value
    }
}

// EN: Test-only provider errors keep orchestration tests deterministic and isolated from network state.
// ES: Los errores de proveedor de prueba mantienen deterministas las pruebas y aisladas de la red.
// 中文：测试专用提供方错误让编排测试稳定，并与网络状态隔离。
private enum PTRouteWeatherTestError: Error, Sendable {
    case providerUnavailable
}

// EN: Test samples make provider orchestration assertions independent from live weather services.
// ES: Las muestras de prueba hacen que las aserciones de orquestación sean independientes de servicios reales.
// 中文：测试采样数据让提供方编排断言不依赖真实天气服务。
private func makeRouteWeatherTestSample(
    coordinate: CLLocationCoordinate2D,
    date: Date,
    condition: String = "clear"
) -> PTRouteWeatherSample {
    PTRouteWeatherSample(
        coordinate: PTRideCoordinate(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        ),
        forecastDate: date,
        condition: condition,
        temperatureCelsius: 20,
        precipitationProbability: 0.1,
        windKmh: 10,
        visibilityKm: 10
    )
}
