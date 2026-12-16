//
//  PTTripManager.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 23/7/2026.
//

import Foundation
import PooTools
import PToolsLogging
import CoreLocation

public nonisolated struct PTTripOffRoadEvent: Codable, Sendable {
    public let timestamp: Date
    public let latitude: Double
    public let longitude: Double
    public let slipRatio: Double
    public let info: String
}

public nonisolated struct PTLiveTripStats: Sendable {
    public let runTime: TimeInterval       // 运行时长 (秒)
    public let idleTime: TimeInterval      // 怠速时长 (秒)
    public let distanceKm: Double          // 当前行驶里程 (km)
    public let avgSpeedKmh: Double         // 实时平均速度
    public let maxSpeedKmh: Double         // 当前最高速度
    public let minSpeedKmh: Double         // 当前最低速度
    public let best0To100Time: TimeInterval? // 最佳 0-100 成绩
    public let currentSlipRatio: Double
    public let tractionLevelName: String
}

public nonisolated struct PTRoutePoint: Codable, Sendable {
    public let lat: Double
    public let lon: Double
    
    public let altitude: Double
    public let timestamp: Date
    
    public let speed: Double
    public let rpm: Int
    public let leanAngle: Double // 把倾角也导进去！
    public let gForceY: Double   // 加减速 G 值
    public let gForceX: Double   // 过弯 G 值
    public let gForceZ: Double   // 颠簸冲击 G 值
    public let slipRatio: Double
}

public nonisolated enum PTTripDistanceSource: String, Codable, Sendable {
    case odometer
    case gps
}

public nonisolated enum PTRideReviewEventType: String, Codable, Sendable, CaseIterable {
    case hardBraking
    case hardAcceleration
    case heavyBump
    case highLean
    case suspectedSlip

    public var title: String {
        switch self {
        case .hardBraking: return "急刹"
        case .hardAcceleration: return "突加速"
        case .heavyBump: return "重颠簸"
        case .highLean: return "高倾角"
        case .suspectedSlip: return "疑似打滑"
        }
    }
}

public nonisolated struct PTRideReviewEvent: Codable, Hashable, Sendable {
    public let type: PTRideReviewEventType
    public let timestamp: Date
    public let latitude: Double
    public let longitude: Double
    public let peakValue: Double
    public let speedKmh: Double
    public let severity: Double

    public init(type: PTRideReviewEventType,
                timestamp: Date,
                latitude: Double,
                longitude: Double,
                peakValue: Double,
                speedKmh: Double,
                severity: Double) {
        self.type = type
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.peakValue = peakValue
        self.speedKmh = speedKmh
        self.severity = severity
    }
}

// EN: A stable report ID prevents equal timestamps from deleting or merging the wrong ride.
// ES: Un identificador estable evita borrar o fusionar el viaje equivocado cuando las fechas coinciden.
// 中文：稳定的报告 ID 可以避免相同时间戳导致误删或错误合并行程。
public nonisolated struct PTTripReport: Codable, Sendable {
    public let schemaVersion: Int = 2
    // EN: Private setters keep metadata immutable to callers while allowing the memberwise initializer to accept it.
    // ES: Los setters privados mantienen los metadatos inmutables para los llamadores y permiten recibirlos en el inicializador miembro a miembro.
    // 中文：私有 setter 对外保持元数据不可变，同时让成员初始化器可以接收这些字段。
    public private(set) var id: String = UUID().uuidString
    public private(set) var vehicleID: UUID? = nil
    public let startTime: Date
    public let endTime: Date
    public let durationMinutes: Int
    public let maxSpeedKmh: Double
    public let maxRpm: Int
    public let startOdoKm: Double
    public let endOdoKm: Double
    public let distanceKm: Double
    public let avgConsumption: Double
    
    public let maxLeanAngleLeft: Double
    public let maxLeanAngleRight: Double
    public let leanAngleTrace: [Double]
    // 🌟 新增：极限物理状态记录
    public let maxAccelerationG: Double // 最大加速 G 值 (+Y)
    public let maxBrakingG: Double      // 最大刹车 G 值 (-Y)
    public let maxCorneringG: Double    // 最大过弯向心力 (X 绝对值)
    public let maxBumpG: Double         // 最大颠簸冲击 (Z)
    public let maxPitchUp: Double       // 最大上坡角度 (+Pitch)
    public let maxPitchDown: Double     // 最大下坡角度 (-Pitch)
    
    // 🌟 新增：时间轴遥测轨迹数组 (与 leanAngleTrace 长度严格一致)
    public let gForceYTrace: [Double]   // 加减速轨迹
    public let gForceXTrace: [Double]   // 左右侧向力轨迹
    public let gForceZTrace: [Double]   // 左右侧向力轨迹
    public let pitchTrace: [Double]     // 坡度轨迹
    public let relativeAltitudeTrace: [Double] // 海拔起伏轨迹
    
    public let pressureTrace: [Double]
    public let idleTimeSeconds: TimeInterval  // 怠速时长(秒)
    public let speedTrace: [Double]     // 车速轨迹 (km/h)
    public let rpmTrace: [Int]          // 转速轨迹 (RPM)
    public let best0To100Time: TimeInterval?  // 0-100加速最佳成绩(秒)
    public let gpsAvgSpeedKmh: Double         // GPS 平均速度
    public let gpsMaxSpeedKmh: Double         // GPS 最高速度
    public let gpsMinSpeedKmh: Double         // GPS 最低速度

    public let gpxFileName: String?
    
    public let maxSlipRatio: Double             // 本次行程极值
    public let heavySlipCount: Int              // 严重打滑次数
    public let slipRatioTrace: [Double]         // 1Hz 遥测轨迹 (用于画折线图)
    public let offRoadEvents: [PTTripOffRoadEvent] // 危险/脱困坐标点集合
    public let distanceSource: PTTripDistanceSource
    public let reviewEvents: [PTRideReviewEvent]
}


// Completed-ride value boundary. Capture once from the existing recording
// state, then build a report without reading any managers, devices, clocks,
// storage or UI. Array storage uses Swift copy-on-write.
private nonisolated enum PTCompletedRideReportBuilder {
    struct Identity: Sendable {
        let id: String
        let vehicleID: UUID?
        let startTime: Date
        let endTime: Date
        let durationMinutes: Int
        let gpxFileName: String?
    }

    struct Metrics: Sendable {
        let maxSpeedKmh: Double
        let maxRpm: Int
        let startOdoKm: Double
        let endOdoKm: Double
        let distanceKm: Double
        let avgConsumption: Double
        let maxLeanAngleLeft: Double
        let maxLeanAngleRight: Double
        let maxAccelerationG: Double
        let maxBrakingG: Double
        let maxCorneringG: Double
        let maxBumpG: Double
        let maxPitchUp: Double
        let maxPitchDown: Double
        let idleTimeSeconds: TimeInterval
        let best0To100Time: TimeInterval?
        let maxSlipRatio: Double
        let distanceSource: PTTripDistanceSource
        let recordedMinimumSpeed: Double
    }

    struct Traces: Sendable {
        let leanAngleTrace: [Double]
        let gForceYTrace: [Double]
        let gForceXTrace: [Double]
        let gForceZTrace: [Double]
        let pitchTrace: [Double]
        let relativeAltitudeTrace: [Double]
        let pressureTrace: [Double]
        let speedTrace: [Double]
        let rpmTrace: [Int]
        let slipRatioTrace: [Double]
    }

    struct Events: Sendable {
        let offRoadEvents: [PTTripOffRoadEvent]
        let reviewEvents: [PTRideReviewEvent]
    }

    static func build(identity: Identity, metrics: Metrics, traces: Traces, events: Events) -> PTTripReport {
        PTTripReport(
            id: identity.id,
            vehicleID: identity.vehicleID,
            startTime: identity.startTime,
            endTime: identity.endTime,
            durationMinutes: identity.durationMinutes,
            maxSpeedKmh: metrics.maxSpeedKmh,
            maxRpm: metrics.maxRpm,
            startOdoKm: metrics.startOdoKm,
            endOdoKm: metrics.endOdoKm,
            distanceKm: metrics.distanceKm,
            avgConsumption: metrics.avgConsumption,
            maxLeanAngleLeft: metrics.maxLeanAngleLeft,
            maxLeanAngleRight: metrics.maxLeanAngleRight,
            leanAngleTrace: traces.leanAngleTrace,
            maxAccelerationG: metrics.maxAccelerationG,
            maxBrakingG: metrics.maxBrakingG,
            maxCorneringG: metrics.maxCorneringG,
            maxBumpG: metrics.maxBumpG,
            maxPitchUp: metrics.maxPitchUp,
            maxPitchDown: metrics.maxPitchDown,
            gForceYTrace: traces.gForceYTrace,
            gForceXTrace: traces.gForceXTrace,
            gForceZTrace: traces.gForceZTrace,
            pitchTrace: traces.pitchTrace,
            relativeAltitudeTrace: traces.relativeAltitudeTrace,
            pressureTrace: traces.pressureTrace,
            idleTimeSeconds: metrics.idleTimeSeconds,
            speedTrace: traces.speedTrace,
            rpmTrace: traces.rpmTrace,
            best0To100Time: metrics.best0To100Time,
            gpsAvgSpeedKmh: PTTripPresentationStatistics.averageSpeed(distanceKm: metrics.distanceKm, durationSeconds: identity.endTime.timeIntervalSince(identity.startTime)),
            gpsMaxSpeedKmh: metrics.maxSpeedKmh,
            gpsMinSpeedKmh: PTTripPresentationStatistics.minimumSpeed(metrics.recordedMinimumSpeed),
            gpxFileName: identity.gpxFileName,
            maxSlipRatio: metrics.maxSlipRatio,
            heavySlipCount: events.offRoadEvents.count,
            slipRatioTrace: traces.slipRatioTrace,
            offRoadEvents: events.offRoadEvents,
            distanceSource: metrics.distanceSource,
            reviewEvents: events.reviewEvents
        )
    }
}

private nonisolated struct PTTripHistoryDocument: Codable, Sendable {
    let schemaVersion: Int
    let trips: [PTTripReport]
    let deletedTripIDs: [String: Date]
    let clearedAt: Date?
    let modifiedAt: Date

    init(
        schemaVersion: Int = 3,
        trips: [PTTripReport],
        deletedTripIDs: [String: Date] = [:],
        clearedAt: Date? = nil,
        modifiedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.trips = trips
        self.deletedTripIDs = deletedTripIDs
        self.clearedAt = clearedAt
        self.modifiedAt = modifiedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, trips, deletedTripIDs, clearedAt, modifiedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1,
            trips: try container.decode([PTTripReport].self, forKey: .trips),
            deletedTripIDs: try container.decodeIfPresent([String: Date].self, forKey: .deletedTripIDs) ?? [:],
            clearedAt: try container.decodeIfPresent(Date.self, forKey: .clearedAt),
            modifiedAt: try container.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? Date()
        )
    }
}

nonisolated struct PTTripHistorySnapshot: Sendable {
    let trips: [PTTripReport]
    let deletedTripIDs: [String: Date]
    let clearedAt: Date?
    let modifiedAt: Date
}

// Pure history codec and repository boundary, separate from the manager's
// vehicle callbacks and recording lifecycle. The existing actor remains the
// sole local/cloud file writer and all legacy JSON field names are preserved.
private nonisolated enum PTTripHistoryRepositoryError: LocalizedError {
    case unsupportedSchemaVersion(Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version): return "Unsupported trip history schema: \(version)"
        }
    }
}

private nonisolated enum PTTripHistoryRepository {
    private struct SchemaHeader: Decodable {
        let schemaVersion: Int?
    }

    /// EN: Decode history off the main thread and keep legacy array files readable.
    /// ES: Decodifica el historial fuera del hilo principal y conserva la lectura de archivos heredados en forma de array.
    /// 中文：在后台解码历史记录，并继续兼容旧版数组格式文件。
    nonisolated static func decodeHistory(_ data: Data) throws -> PTTripHistorySnapshot {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "INF",
            negativeInfinity: "-INF",
            nan: "NaN"
        )

        // Check the header before decoding report fields. A future document
        // whose report payload differs from v3 is not a corrupt v3 file.
        if let header = try? decoder.decode(SchemaHeader.self, from: data),
           let version = header.schemaVersion, !(1...3).contains(version) {
            throw PTTripHistoryRepositoryError.unsupportedSchemaVersion(version)
        }
        if let document = try? decoder.decode(PTTripHistoryDocument.self, from: data) {
            return PTTripHistorySnapshot(
                trips: document.trips,
                deletedTripIDs: document.deletedTripIDs,
                clearedAt: document.clearedAt,
                modifiedAt: document.modifiedAt
            )
        }
        return PTTripHistorySnapshot(
            trips: try decoder.decode([PTTripReport].self, from: data),
            deletedTripIDs: [:],
            clearedAt: nil,
            modifiedAt: Date()
        )
    }

    // EN: Merge local and cloud snapshots by stable ID, keeping the newer copy and honoring tombstones.
    // ES: Fusiona instantáneas locales y de nube por ID estable, conserva la copia más nueva y respeta las lápidas.
    // 中文：按稳定 ID 合并本地和云端快照，保留较新副本并尊重删除墓碑。
    nonisolated static func mergeHistory(
        local: PTTripHistorySnapshot?,
        remote: PTTripHistorySnapshot?
    ) -> PTTripHistorySnapshot? {
        let sources = [local, remote].compactMap { $0 }
        guard !sources.isEmpty else { return nil }

        // A malformed legacy snapshot may repeat an ID. Do not trap in
        // Dictionary(uniqueKeysWithValues:); keep the newest end time, local first on ties.
        var tripsByID: [String: PTTripReport] = [:]
        var deletedTripIDs: [String: Date] = [:]
        var clearedAt: Date?
        var modifiedAt = Date.distantPast
        for source in sources {
            for trip in source.trips {
                if let previous = tripsByID[trip.id], previous.endTime >= trip.endTime { continue }
                tripsByID[trip.id] = trip
            }
            for (id, date) in source.deletedTripIDs where date > (deletedTripIDs[id] ?? .distantPast) {
                deletedTripIDs[id] = date
            }
            clearedAt = maxDate(clearedAt, source.clearedAt)
            modifiedAt = max(modifiedAt, source.modifiedAt)
        }
        let visibleTrips = tripsByID.values.filter { trip in
            guard let deletedAt = deletedTripIDs[trip.id] else {
                return clearedAt.map { $0 < trip.endTime } ?? true
            }
            return deletedAt < trip.endTime && (clearedAt.map { $0 < trip.endTime } ?? true)
        }
        return PTTripHistorySnapshot(
            trips: visibleTrips.sorted {
                if $0.startTime == $1.startTime { return $0.id < $1.id }
                return $0.startTime > $1.startTime
            },
            deletedTripIDs: deletedTripIDs,
            clearedAt: clearedAt,
            modifiedAt: modifiedAt
        )
    }

    nonisolated static func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?): return max(lhs, rhs)
        case let (value?, nil), let (nil, value?): return value
        case (nil, nil): return nil
        }
    }

    nonisolated static func encodeHistory(_ snapshot: PTTripHistorySnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "INF", negativeInfinity: "-INF", nan: "NaN"
        )
        return try encoder.encode(PTTripHistoryDocument(
            schemaVersion: 3, trips: snapshot.trips, deletedTripIDs: snapshot.deletedTripIDs,
            clearedAt: snapshot.clearedAt, modifiedAt: snapshot.modifiedAt
        ))
    }


    static func commitLocal(_ snapshot: PTTripHistorySnapshot, fileName: String,
                            revision: Int64, preserveCorruptInput: Bool) async throws -> PTDataPersistenceWriteResult {
        try await PTDataPersistenceActor.shared.mergeAndWriteLocalData(
            fileName: fileName, revision: revision, preserveCorruptInput: preserveCorruptInput
        ) { previousData in
            let previous = try previousData.map { try decodeHistory($0) }
            let merged = mergeHistory(local: snapshot, remote: previous) ?? snapshot
            return try encodeHistory(merged)
        }
    }

    static func reconcileCloud(fileName: String, revision: Int64) async throws
        -> (result: PTDataPersistenceWriteResult, mergedData: Data?) {
        try await PTDataPersistenceActor.shared.reconcileCloudRevision(fileName: fileName, revision: revision) { local, remote in
            let current = try decodeHistory(local)
            guard let remote else { return local }
            let cloud = try decodeHistory(remote)
            return try encodeHistory(mergeHistory(local: current, remote: cloud) ?? current)
        }
    }
}

private nonisolated enum PTTripPresentationStatistics {
    static func averageSpeed(distanceKm: Double, durationSeconds: TimeInterval) -> Double {
        let durationHours = durationSeconds / 3600.0
        return durationHours > 0 ? distanceKm / durationHours : 0.0
    }

    static func minimumSpeed(_ recordedMinimum: Double) -> Double {
        recordedMinimum == 999.0 ? 0.0 : recordedMinimum
    }
}

// In-memory only; indexes carry array offsets rather than copying full trace arrays.
nonisolated struct PTTripHistoryIndex: Sendable {
    private struct Entry: Sendable {
        let offset: Int
        let date: Date
    }
    private struct Bucket: Sendable {
        let original: [Int]
        let sorted: [Entry]

        init(_ entries: [Entry]) {
            original = entries.map(\.offset)
            sorted = entries.sorted {
                if $0.date == $1.date { return $0.offset < $1.offset }
                return $0.date < $1.date
            }
        }

        func offsets(in interval: DateInterval?) -> [Int] {
            guard let interval else { return original }
            // DateInterval contains both endpoints. Binary-search each boundary
            // and return matching offsets in their original history order.
            var low = 0
            var high = sorted.count
            while low < high {
                let mid = low + (high - low) / 2
                if sorted[mid].date < interval.start { low = mid + 1 }
                else { high = mid }
            }
            let first = low
            high = sorted.count
            while low < high {
                let mid = low + (high - low) / 2
                if sorted[mid].date <= interval.end { low = mid + 1 }
                else { high = mid }
            }
            return sorted[first..<low].map(\.offset).sorted()
        }
    }

    private let byID: [String: Int]
    private let byVehicle: [UUID: Bucket]
    private let withoutVehicle: Bucket

    init(reports: [PTTripReport]) {
        var ids: [String: Int] = [:]
        var vehicles: [UUID: [Entry]] = [:]
        var unassigned: [Entry] = []
        for (offset, report) in reports.enumerated() {
            if ids[report.id] == nil { ids[report.id] = offset }
            let entry = Entry(offset: offset, date: report.startTime)
            if let vehicleID = report.vehicleID {
                vehicles[vehicleID, default: []].append(entry)
            } else {
                unassigned.append(entry)
            }
        }
        byID = ids
        byVehicle = vehicles.mapValues { Bucket($0) }
        withoutVehicle = Bucket(unassigned)
    }

    func offset(id: String) -> Int? { byID[id] }

    func offsets(vehicleID: UUID?, in interval: DateInterval? = nil) -> [Int] {
        if let vehicleID { return byVehicle[vehicleID]?.offsets(in: interval) ?? [] }
        return withoutVehicle.offsets(in: interval)
    }
}

extension PTTripReport {
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, vehicleID, startTime, endTime, durationMinutes, maxSpeedKmh, maxRpm
        case startOdoKm, endOdoKm, distanceKm, avgConsumption, maxLeanAngleLeft, maxLeanAngleRight
        case leanAngleTrace, maxAccelerationG, maxBrakingG, maxCorneringG, maxBumpG, maxPitchUp, maxPitchDown
        case gForceYTrace, gForceXTrace, gForceZTrace, pitchTrace, relativeAltitudeTrace, pressureTrace
        case idleTimeSeconds, speedTrace, rpmTrace, best0To100Time, gpsAvgSpeedKmh, gpsMaxSpeedKmh, gpsMinSpeedKmh
        case gpxFileName, maxSlipRatio, heavySlipCount, slipRatioTrace, offRoadEvents, distanceSource, reviewEvents
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // EN: The schema and identity defaults keep older ride JSON readable.
        // ES: Los valores predeterminados del esquema y la identidad mantienen legible el JSON antiguo.
        // 中文：通过默认 schema 和身份值继续兼容旧版行程 JSON。
        id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? Self.legacyIdentifier(startTime: try container.decode(Date.self, forKey: .startTime), endTime: try container.decode(Date.self, forKey: .endTime))
        vehicleID = try container.decodeIfPresent(UUID.self, forKey: .vehicleID)
        startTime = try container.decode(Date.self, forKey: .startTime)
        endTime = try container.decode(Date.self, forKey: .endTime)
        durationMinutes = try container.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 0
        maxSpeedKmh = try container.decodeIfPresent(Double.self, forKey: .maxSpeedKmh) ?? 0
        maxRpm = try container.decodeIfPresent(Int.self, forKey: .maxRpm) ?? 0
        startOdoKm = try container.decodeIfPresent(Double.self, forKey: .startOdoKm) ?? 0
        endOdoKm = try container.decodeIfPresent(Double.self, forKey: .endOdoKm) ?? 0
        distanceKm = try container.decodeIfPresent(Double.self, forKey: .distanceKm) ?? 0
        avgConsumption = try container.decodeIfPresent(Double.self, forKey: .avgConsumption) ?? 0
        maxLeanAngleLeft = try container.decodeIfPresent(Double.self, forKey: .maxLeanAngleLeft) ?? 0
        maxLeanAngleRight = try container.decodeIfPresent(Double.self, forKey: .maxLeanAngleRight) ?? 0
        leanAngleTrace = try container.decodeIfPresent([Double].self, forKey: .leanAngleTrace) ?? []
        maxAccelerationG = try container.decodeIfPresent(Double.self, forKey: .maxAccelerationG) ?? 0
        maxBrakingG = try container.decodeIfPresent(Double.self, forKey: .maxBrakingG) ?? 0
        maxCorneringG = try container.decodeIfPresent(Double.self, forKey: .maxCorneringG) ?? 0
        maxBumpG = try container.decodeIfPresent(Double.self, forKey: .maxBumpG) ?? 0
        maxPitchUp = try container.decodeIfPresent(Double.self, forKey: .maxPitchUp) ?? 0
        maxPitchDown = try container.decodeIfPresent(Double.self, forKey: .maxPitchDown) ?? 0
        gForceYTrace = try container.decodeIfPresent([Double].self, forKey: .gForceYTrace) ?? []
        gForceXTrace = try container.decodeIfPresent([Double].self, forKey: .gForceXTrace) ?? []
        gForceZTrace = try container.decodeIfPresent([Double].self, forKey: .gForceZTrace) ?? []
        pitchTrace = try container.decodeIfPresent([Double].self, forKey: .pitchTrace) ?? []
        relativeAltitudeTrace = try container.decodeIfPresent([Double].self, forKey: .relativeAltitudeTrace) ?? []
        pressureTrace = try container.decodeIfPresent([Double].self, forKey: .pressureTrace) ?? []
        idleTimeSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .idleTimeSeconds) ?? 0
        speedTrace = try container.decodeIfPresent([Double].self, forKey: .speedTrace) ?? []
        rpmTrace = try container.decodeIfPresent([Int].self, forKey: .rpmTrace) ?? []
        best0To100Time = try container.decodeIfPresent(TimeInterval.self, forKey: .best0To100Time)
        gpsAvgSpeedKmh = try container.decodeIfPresent(Double.self, forKey: .gpsAvgSpeedKmh) ?? 0
        gpsMaxSpeedKmh = try container.decodeIfPresent(Double.self, forKey: .gpsMaxSpeedKmh) ?? 0
        gpsMinSpeedKmh = try container.decodeIfPresent(Double.self, forKey: .gpsMinSpeedKmh) ?? 0
        gpxFileName = try container.decodeIfPresent(String.self, forKey: .gpxFileName)
        maxSlipRatio = try container.decodeIfPresent(Double.self, forKey: .maxSlipRatio) ?? 0
        heavySlipCount = try container.decodeIfPresent(Int.self, forKey: .heavySlipCount) ?? 0
        slipRatioTrace = try container.decodeIfPresent([Double].self, forKey: .slipRatioTrace) ?? []
        offRoadEvents = try container.decodeIfPresent([PTTripOffRoadEvent].self, forKey: .offRoadEvents) ?? []
        distanceSource = try container.decodeIfPresent(PTTripDistanceSource.self, forKey: .distanceSource) ?? .gps
        reviewEvents = try container.decodeIfPresent([PTRideReviewEvent].self, forKey: .reviewEvents) ?? []
    }

    private static func legacyIdentifier(startTime: Date, endTime: Date) -> String {
        "legacy-\(Int(startTime.timeIntervalSince1970 * 1_000_000))-\(Int(endTime.timeIntervalSince1970 * 1_000_000))"
    }
}

// 🚨 升级 2：定义一个新的通知，告诉 UI 界面 "有新报告生成了"
public let MotorcycleTripReportGenerated = NSNotification.Name("MotorcycleTripReportGenerated")
public let MotorcycleMotionUpdate = NSNotification.Name("MotorcycleMotionUpdate")
public let MotorcycleTripHistoryLoaded = NSNotification.Name("MotorcycleTripHistoryLoaded")
public let PTRideBlackBoxUpdated = NSNotification.Name("PTRideBlackBoxUpdated")

/// 骑行行程统计与存储管理器
@objcMembers
public class PTTripManager: NSObject {
    
    public static let shared = PTTripManager()
    
    public var liveStatsBlock: ((PTLiveTripStats) -> Void)?
    private var liveStatsObservers: [UUID: (PTLiveTripStats) -> Void] = [:]

    public func addLiveStatsObserver(owner: UUID, handler: @escaping (PTLiveTripStats) -> Void) {
        liveStatsObservers[owner] = handler
    }

    public func removeLiveStatsObserver(owner: UUID) {
        liveStatsObservers.removeValue(forKey: owner)
    }
    
    private let historyFileName = "PTTripHistory.json"
    
    private var localHistoryURL: URL {
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docsDir.appendingPathComponent(historyFileName)
    }

    // 🚨 升级 3：对外暴露的历史记录数组，你的 UI 将直接读取这个属性！
    private var historyIndex = PTTripHistoryIndex(reports: [])
    public private(set) var tripHistoryRevision: UInt64 = 0
    public private(set) var tripHistory: [PTTripReport] = [] {
        didSet {
            historyIndex = PTTripHistoryIndex(reports: tripHistory)
            tripHistoryRevision &+= 1
        }
    }

    @nonobjc func historyReport(id: String) -> PTTripReport? {
        guard let index = historyIndex.offset(id: id), tripHistory.indices.contains(index) else { return nil }
        return tripHistory[index]
    }

    @nonobjc func historyReports(vehicleID: UUID?, in interval: DateInterval? = nil) -> [PTTripReport] {
        historyIndex.offsets(vehicleID: vehicleID, in: interval).compactMap { index in
            guard tripHistory.indices.contains(index) else { return nil }
            return tripHistory[index]
        }
    }

    var isHistoryLoading: Bool { !historyHasLoaded }
    public private(set) var lastPersistenceError: String?
    public private(set) var lastHistoryLocalError: String?
    public private(set) var lastHistoryCloudError: String?

    // EN: The latest read-only engine timing metadata aligns OBD runtime with the active trip.
    // ES: Los metadatos de tiempo del motor de solo lectura alinean el tiempo OBD con el viaje activo.
    // 中文：最新的只读发动机时间元数据用于把 OBD 运行时间对齐到当前行程。
    public private(set) var engineSessionMetadata: PTBuild68EngineSessionMetadata?
    
    // 用于本地存储的 Key
    private let tripStorageKey = "PTTripHistoryStorageKey"
    
    // 内部状态记录
    private var isRiding: Bool = false
    private var startTime: Date?
    private var maxSpeed: Double = 0
    private var maxRpm: Int = 0
    private var startOdo: Double = 0
    private var latestOdo: Double = 0
    private var activeTripVehicleID: UUID?
    private var hasOdometerData = false
    private var latestConsumption: Double = 0
    
    private var maxLeanLeft: Double = 0
    private var maxLeanRight: Double = 0
    private var telemetryTimer: Timer?

    // 🌟 极限值缓存
    private var maxAccelG: Double = 0.0
    private var maxBrakeG: Double = 0.0
    private var maxCornerG: Double = 0.0
    private var maxBump: Double = 0.0
    private var maxPitchUp: Double = 0.0
    private var maxPitchDown: Double = 0.0

    // 🌟 1Hz 线程安全快照缓存
    private var currentLiveRoll: Double = 0.0
    private var currentLivePitch: Double = 0.0
    private var currentLiveGForceX: Double = 0.0
    private var currentLiveGForceY: Double = 0.0
    private var currentLiveGForceZ: Double = 0.0
    private var currentLiveAltitude: Double = 0.0
    private var currentLivePressure: Double = 0.0 // 🌟 新增：当前气压缓存
    private var currentLiveSpeed: Double = 0.0 // 🌟 新增：当前车速缓存
    private var currentLiveRpm: Int = 0        // 🌟 新增：当前转速缓存

    // EN: Keep the in-memory ride window bounded; older reports remain unchanged on disk.
    // ES: Mantiene limitada la ventana de viaje en memoria; los informes antiguos no cambian en disco.
    // 中文：限制行程内存窗口；磁盘中的历史报告格式保持不变。
    private let maxTelemetrySampleCount = 43_200
    private var telemetrySamplingStride = 1
    private var telemetrySampleCounter = 0
    
    // 🌟 轨迹数组
    private var leanTraceArray: [Double] = []
    private var pitchTraceArray: [Double] = []
    private var gForceXTraceArray: [Double] = []
    private var gForceYTraceArray: [Double] = []
    private var gForceZTraceArray: [Double] = []
    private var altitudeTraceArray: [Double] = []
    private var pressureTraceArray: [Double] = [] // 🌟 新增：气压轨迹数组
    private var routeArray: [PTRoutePoint] = []
    private var speedTraceArray: [Double] = [] // 🌟 新增：车速轨迹数组
    private var rpmTraceArray: [Int] = []      // 🌟 新增：转速轨迹数组

    private var minSpeed: Double = 999.0
    private var idleTime: TimeInterval = 0.0
    private var lastControlUpdateTime: Date?       // 用于计算帧间差的怠速时间
    private var zeroToHundredStartTime: Date?      // 0-100 起步时刻
    private var best0To100Time: TimeInterval?      // 本次行程的最佳 0-100 成绩

    private var lastGpsLocation: CLLocation?
    private var accumulatedGpsDistance: Double = 0.0 // 纯 GPS 累计行驶里程 (km)

    // 🌟 新增 (ADV越野)：实时状态快照
    private var currentLiveSlipRatio: Double = 0.0
    private var currentTractionLevelName: String = "抓地力良好"
    private var latestRearSpeedSample: PTTelemetrySample<Double>?
    private var latestFrontSpeedSample: PTTelemetrySample<Double>?
    private var wheelSpeedConsistencyTracker = PTWheelSpeedConsistencyTracker()
    
    // 🌟 新增 (ADV越野)：统计与轨迹缓存
    private var maxSlipRatio: Double = 0.0
    private var slipRatioTraceArray: [Double] = []
    private var offRoadEventsArray: [PTTripOffRoadEvent] = []
    private var lastOffRoadEventTime: Date? // 防抖控制
    private var manualBlackBoxEvents: [PTRideBlackBoxEvent] = []
    private var lastBlackBoxCheckpointAt: Date?
    private var blackBoxCheckpointTask: Task<Void, Never>?
    private var blackBoxRecoveryTask: Task<Void, Never>?
    private var blackBoxMutationTask: Task<Void, Never>?
    private var blackBoxMutationID: UUID?

    // Serialize completed-ride append/delete/clear at the presentation owner's
    // intent boundary, not at detached clip-build completion time. Checkpoints
    // keep their existing separate, bounded recording cadence.
    private func enqueueBlackBoxMutation(_ operation: @escaping @MainActor () async -> Void) {
        let previous = blackBoxMutationTask
        let id = UUID()
        blackBoxMutationID = id
        blackBoxMutationTask = Task { @MainActor [weak self] in
            _ = await previous?.value
            guard !Task.isCancelled else { return }
            await operation()
            if self?.blackBoxMutationID == id {
                self?.blackBoxMutationTask = nil
                self?.blackBoxMutationID = nil
            }
        }
    }

    private var historyWriteRevision: Int64 = 0
    private var historyCloudTask: Task<Void, Never>?
    private var pendingHistoryCloudRevision: Int64?
    private var historyClearGeneration: UInt64 = 0
    private var historyLoadTask: Task<Void, Never>?
    private var historyHasLoaded = false
    private var historyMutationPendingBeforeLoad = false
    private var historyWasClearedBeforeLoad = false
    private var historyDeletedTripIDs: [String: Date] = [:]
    private var historyClearedAt: Date?
    private var historyDeletedTripIDsBeforeLoad = Set<String>()

    private override init() {
        super.init()
        loadHistory()
        setupObservers()
        recoverBlackBoxJournal()
    }

    // EN: Store only derived engine timing; this method never sends a vehicle command.
    // ES: Guarda solo el tiempo derivado del motor; este método nunca envía comandos al vehículo.
    // 中文：这里只保存推导出的发动机时间，不会向车辆发送任何指令。
    public func recordEngineSessionMetadata(_ metadata: PTBuild68EngineSessionMetadata) {
        engineSessionMetadata = metadata
    }
    
    private func broadcastLiveStats() {
        guard isRiding, let start = startTime else { return }
        
        let runTime = Date().timeIntervalSince(start)
        let distance = currentDistanceKm
        let avgSpeed = PTTripPresentationStatistics.averageSpeed(distanceKm: distance, durationSeconds: runTime)
        
        let stats = PTLiveTripStats(
            runTime: runTime,
            idleTime: idleTime,
            distanceKm: distance,
            avgSpeedKmh: avgSpeed,
            maxSpeedKmh: maxSpeed,
            minSpeedKmh: PTTripPresentationStatistics.minimumSpeed(minSpeed),
            best0To100Time: best0To100Time,
            currentSlipRatio: currentLiveSlipRatio,
            tractionLevelName: currentTractionLevelName
        )
        
        // 保证回调在主线程执行，防止 UI 界面崩溃
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.liveStatsBlock?(stats)
            for observer in Array(self.liveStatsObservers.values) { observer(stats) }
        }
    }

    // MARK: - 持久化存储逻辑
    private enum HistoryLoadResult: Sendable {
        case loaded(PTTripHistorySnapshot, localError: String?, cloudError: String?)
        case empty(cloudError: String?)
        case corrupt(String)
        case failed(String)
    }

    // Preserve the established fixture/API entry points.
    nonisolated static func decodeHistory(_ data: Data) throws -> PTTripHistorySnapshot {
        try PTTripHistoryRepository.decodeHistory(data)
    }

    // The same codec used by local/cloud reconciliation is available to
    // compatibility fixtures; no alternate test-only JSON encoder.
    nonisolated static func encodeHistory(_ snapshot: PTTripHistorySnapshot) throws -> Data {
        try PTTripHistoryRepository.encodeHistory(snapshot)
    }

    nonisolated static func mergeHistory(local: PTTripHistorySnapshot?, remote: PTTripHistorySnapshot?) -> PTTripHistorySnapshot? {
        PTTripHistoryRepository.mergeHistory(local: local, remote: remote)
    }

    /// EN: Loading is asynchronous so first launch never performs large disk or cloud I/O on the UI thread.
    /// ES: La carga es asíncrona para que el primer lanzamiento nunca haga I/O grande de disco o nube en la UI.
    /// 中文：异步加载，确保首次启动不会在 UI 线程执行大文件或云端 I/O。
    private func loadHistory() {
        let fileName = historyFileName
        let loadTask = Task.detached(priority: .utility) {
            var localSnapshot: PTTripHistorySnapshot?
            var remoteSnapshot: PTTripHistorySnapshot?
            var localError: String?
            var corruptLocalData: Data?
            var cloudError: String?

            do {
                let data = try await PTDataPersistenceActor.shared.readData(
                    fileName: fileName,
                    restoreFromICloud: false,
                    downloadTimeout: 8
                )
                do {
                    localSnapshot = try Self.decodeHistory(data)
                } catch let error as PTTripHistoryRepositoryError {
                    // A newer schema is not corruption. Never duplicate it to
                    // a corrupt-backup path, or replace its contents on downgrade.
                    return HistoryLoadResult.failed(error.localizedDescription)
                } catch {
                    localError = error.localizedDescription
                    corruptLocalData = data
                }
            } catch let error as PTDataPersistenceError {
                if case .fileNotFound = error {
                    localSnapshot = nil
                } else {
                    localError = error.localizedDescription
                }
            } catch {
                localError = error.localizedDescription
            }

            if let corruptLocalData {
                do {
                    _ = try await PTDataPersistenceActor.shared.preserveCorruptData(corruptLocalData, fileName: fileName)
                } catch {
                    return HistoryLoadResult.failed(error.localizedDescription)
                }
            }

            do {
                let data = try await PTDataPersistenceActor.shared.readCloudData(fileName: fileName, downloadTimeout: 8)
                remoteSnapshot = try Self.decodeHistory(data)
            } catch PTDataPersistenceError.fileNotFound {
                remoteSnapshot = nil
            } catch {
                cloudError = error.localizedDescription
            }

            guard let merged = Self.mergeHistory(local: localSnapshot, remote: remoteSnapshot) else {
                if let localError {
                    return HistoryLoadResult.corrupt(localError)
                }
                return HistoryLoadResult.empty(cloudError: cloudError)
            }
            return HistoryLoadResult.loaded(merged, localError: localError, cloudError: cloudError)
        }

        historyLoadTask = Task { [weak self] in
            let result = await loadTask.value
            await MainActor.run { [weak self] in
                self?.applyHistoryLoadResult(result)
            }
        }
    }

    private func applyHistoryLoadResult(_ result: HistoryLoadResult) {
        switch result {
        case .loaded(let snapshot, let localError, let cloudError):
            lastHistoryLocalError = localError
            lastHistoryCloudError = cloudError
            var mergedDeletedTripIDs = snapshot.deletedTripIDs
            for (id, date) in historyDeletedTripIDs where date > (mergedDeletedTripIDs[id] ?? .distantPast) {
                mergedDeletedTripIDs[id] = date
            }
            historyDeletedTripIDs = mergedDeletedTripIDs
            historyClearedAt = PTTripHistoryRepository.maxDate(historyClearedAt, snapshot.clearedAt)

            if historyMutationPendingBeforeLoad {
                // clearAllTrips already removed pre-clear records. Keep new records
                // completed after clear while the original history was still loading.
                var mergedTrips = tripHistory
                let existingTripIDs = Set(mergedTrips.map(\.id))
                if !historyWasClearedBeforeLoad {
                    for savedTrip in snapshot.trips where
                        !historyDeletedTripIDsBeforeLoad.contains(savedTrip.id) &&
                        !existingTripIDs.contains(savedTrip.id) {
                        mergedTrips.append(savedTrip)
                    }
                }
                tripHistory = mergedTrips
                    .filter(isTripVisible(_:))
                    .sorted { $0.startTime > $1.startTime }
                lastPersistenceError = localError ?? cloudError
                historyHasLoaded = true
                resetPendingHistoryMutations()
                saveHistory()
                PTLogger.debug("trip.history.merge.completed", category: .database)
            } else {
                tripHistory = snapshot.trips
                    .filter(isTripVisible(_:))
                    .sorted { $0.startTime > $1.startTime }
                historyHasLoaded = true
                lastPersistenceError = localError ?? cloudError
                // Commit the reconciled document locally, including a remote-only
                // restore, and compare cloud again before publishing.
                saveHistory()
                PTLogger.debug("trip.history.load.completed", category: .database)
            }
        case .empty(let cloudError):
            lastHistoryCloudError = cloudError
            historyHasLoaded = true
            let hadPendingMutation = historyMutationPendingBeforeLoad
            resetPendingHistoryMutations()
            if hadPendingMutation {
                // Pre-load writes commit locally; publish the reconciled state
                // only once the initial local/cloud read has finished.
                saveHistory()
            } else {
                lastPersistenceError = cloudError
            }
            PTLogger.debug("trip.history.empty.retained_memory", category: .database)
        case .corrupt(let message):
            historyHasLoaded = true
            lastHistoryLocalError = message
            lastPersistenceError = "历史数据损坏：\(message)"
            PTLogger.error("history.load.decode_failed", category: .database)
        case .failed(let message):
            historyHasLoaded = true
            lastHistoryLocalError = message
            lastPersistenceError = message
            PTLogger.error("history.load.failed", category: .database)
        }
        NotificationCenter.default.post(name: MotorcycleTripHistoryLoaded, object: self)
    }

    /// EN: Keep user mutations made before the asynchronous load finishes.
    /// ES: Conserva las mutaciones del usuario realizadas antes de terminar la carga asíncrona.
    /// 中文：保留异步加载完成前用户已经做出的修改。
    private func markHistoryMutation() {
        guard !historyHasLoaded else { return }
        historyMutationPendingBeforeLoad = true
    }

    /// EN: Clear the temporary merge markers after applying a loaded snapshot.
    /// ES: Limpia los marcadores temporales después de aplicar una instantánea cargada.
    /// 中文：应用加载快照后清理临时合并标记。
    private func resetPendingHistoryMutations() {
        historyMutationPendingBeforeLoad = false
        historyWasClearedBeforeLoad = false
        historyDeletedTripIDsBeforeLoad.removeAll()
    }

    private func isTripVisible(_ trip: PTTripReport) -> Bool {
        guard let deletedAt = historyDeletedTripIDs[trip.id] else {
            return historyClearedAt.map { $0 < trip.endTime } ?? true
        }
        return deletedAt < trip.endTime && (historyClearedAt.map { $0 < trip.endTime } ?? true)
    }

    /// EN: Encode and persist a snapshot in a utility task; the actor serializes writes and rejects stale snapshots.
    /// ES: Codifica y guarda una instantánea en una tarea de utilidad; el actor serializa las escrituras y rechaza instantáneas obsoletas.
    /// 中文：在后台任务编码并保存快照，由 actor 串行写入并拒绝过期快照。
    private func saveHistory() {
        markHistoryMutation()
        historyWriteRevision &+= 1
        let revision = historyWriteRevision
        let snapshot = PTTripHistorySnapshot(trips: tripHistory, deletedTripIDs: historyDeletedTripIDs,
                                             clearedAt: historyClearedAt, modifiedAt: Date())
        let fileName = historyFileName
        let isInitialLoad = !historyHasLoaded

        Task.detached(priority: .utility) { [weak self] in
            do {
                // Every user mutation commits locally immediately. Merge the
                // on-disk version first so unseen records and tombstones survive.
                let localResult = try await PTTripHistoryRepository.commitLocal(
                    snapshot, fileName: fileName, revision: revision,
                    preserveCorruptInput: !isInitialLoad
                )
                guard !localResult.didSkipStaleWrite else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.historyWriteRevision == revision else { return }
                    self.lastHistoryLocalError = nil
                    self.lastPersistenceError = self.lastHistoryCloudError
                }
                guard !isInitialLoad else { return }
                await MainActor.run { [weak self] in
                    self?.enqueueHistoryCloudSync(revision: revision)
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.historyWriteRevision == revision else { return }
                    self.lastHistoryLocalError = error.localizedDescription
                    self.lastPersistenceError = error.localizedDescription
                    PTLogger.error("history.local_commit.failed", category: .database)
                }
            }
        }
    }
    
    // Critical end-of-ride/delete/clear mutations still write local data
    // immediately. Only the ordinary cloud publication is latest-slot single-flight.
    private func enqueueHistoryCloudSync(revision: Int64) {
        guard historyWriteRevision == revision else { return }
        pendingHistoryCloudRevision = revision
        guard historyCloudTask == nil else { return }
        historyCloudTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.historyCloudTask = nil }
            while !Task.isCancelled, let revision = self.pendingHistoryCloudRevision {
                self.pendingHistoryCloudRevision = nil
                await self.syncHistoryCloud(revision: revision)
            }
        }
    }

    private func syncHistoryCloud(revision: Int64) async {
        let fileName = historyFileName
        for attempt in 0...1 {
            do {
                guard historyWriteRevision == revision, !Task.isCancelled else { return }
                if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
                guard historyWriteRevision == revision, !Task.isCancelled else { return }
                let reconciled = try await PTTripHistoryRepository.reconcileCloud(fileName: fileName, revision: revision)
                guard !reconciled.result.didSkipStaleWrite, historyWriteRevision == revision else { return }
                let merged: PTTripHistorySnapshot?
                if let data = reconciled.mergedData {
                    merged = try await Task.detached(priority: .utility) {
                        try Self.decodeHistory(data)
                    }.value
                } else { merged = nil }
                guard historyWriteRevision == revision, !Task.isCancelled else { return }
                lastHistoryCloudError = reconciled.result.cloudErrorDescription
                lastPersistenceError = lastHistoryLocalError ?? lastHistoryCloudError
                if let merged {
                    historyDeletedTripIDs = merged.deletedTripIDs
                    historyClearedAt = merged.clearedAt
                    tripHistory = merged.trips
                    NotificationCenter.default.post(name: MotorcycleTripHistoryLoaded, object: self)
                }
                if reconciled.result.cloudErrorDescription == nil { return }
            } catch {
                guard historyWriteRevision == revision, !Task.isCancelled else { return }
                lastHistoryCloudError = error.localizedDescription
                lastPersistenceError = lastHistoryLocalError ?? lastHistoryCloudError
            }
        }
    }

    /// 提供给外部：清空所有历史记录 (可绑定到 UI 上的"清空记录"按钮)
    public func clearAllTrips() {
        markHistoryMutation()
        historyClearGeneration &+= 1
        historyClearedAt = Date()
        if !historyHasLoaded {
            historyWasClearedBeforeLoad = true
            historyDeletedTripIDsBeforeLoad.removeAll()
        }
        tripHistory.removeAll()
        saveHistory()
        let generation = historyClearGeneration
        enqueueBlackBoxMutation { [weak self] in
            do {
                try await PTRideBlackBoxStore.shared.deleteAll()
                guard self?.historyClearGeneration == generation else { return }
                NotificationCenter.default.post(name: PTRideBlackBoxUpdated, object: nil)
            } catch {
                PTLogger.warning("trip.history.blackbox_cleanup.failed", category: .database)
            }
        }
        PTLogger.debug("trip.history.clear.requested", category: .database)
    }
    
    // MARK: - 绑定蓝牙数据源
    private func setupObservers() {
        PTMotion.shared.addDelegate(self)
        PTBluetoothServerManager.shared.addDelegate(self)
        PTMotoTelemetryManager.shared.addDelegate(self)
        NotificationCenter.default.addObserver(self, selector: #selector(handleLocationUpdate(_:)), name: PTLocationEngineDidUpdate, object: nil)
    }
    
    // MARK: - 业务逻辑处理
    @objc public func handleConnect() {
        guard !isRiding else { return }
        isRiding = true
        startTime = Date()
        maxSpeed = 0
        maxRpm = 0
        startOdo = 0
        latestOdo = 0
        hasOdometerData = false
        latestConsumption = 0
        activeTripVehicleID = PTMotorcycleGarageStore.shared.selectedVehicleID
        accumulatedGpsDistance = 0.0 // 🌟 重置 GPS 里程
        lastGpsLocation = nil        // 🌟 重置 GPS 参考点
        
        // 重置倾角状态
        maxLeanLeft = 0
        maxLeanRight = 0
        currentLiveRoll = 0.0
        maxAccelG = 0
        maxBrakeG = 0
        maxCornerG = 0
        maxBump = 0
        maxPitchUp = 0
        maxPitchDown = 0
        currentLivePressure = 0
        currentLiveSpeed = 0.0 // 🌟 重置
        currentLiveRpm = 0     // 🌟 重置

        leanTraceArray.removeAll()
        pitchTraceArray.removeAll()
        gForceXTraceArray.removeAll()
        gForceYTraceArray.removeAll()
        gForceZTraceArray.removeAll()
        altitudeTraceArray.removeAll()
        pressureTraceArray.removeAll()
        routeArray.removeAll()
        speedTraceArray.removeAll() // 🌟 清空
        rpmTraceArray.removeAll()   // 🌟 清空
        telemetrySamplingStride = 1
        telemetrySampleCounter = 0

        minSpeed = 999.0
        idleTime = 0.0
        lastControlUpdateTime = nil
        zeroToHundredStartTime = nil
        best0To100Time = nil

        maxSlipRatio = 0.0
        currentLiveSlipRatio = 0.0
        latestRearSpeedSample = nil
        latestFrontSpeedSample = nil
        wheelSpeedConsistencyTracker = PTWheelSpeedConsistencyTracker()
        currentTractionLevelName = "抓地力良好"
        slipRatioTraceArray.removeAll()
        offRoadEventsArray.removeAll()
        lastOffRoadEventTime = nil
        manualBlackBoxEvents.removeAll()
        lastBlackBoxCheckpointAt = nil
        blackBoxCheckpointTask = nil

        PTMotion.shared.resetLeanAngles()
        PTMotion.shared.startMotion()
        
        // 🚨 启动遥测定时器 (1Hz 采样率)
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isRiding else { return }
            self.appendTelemetrySample()
            self.broadcastLiveStats()
        }
            
        PTLocationUsageCoordinator.shared.acquire(.ride)
    }
        
    @objc private func handleLocationUpdate(_ notification: Notification) {
        guard let tripData = notification.object as? PTTripData,
              let coordinate = tripData.currentLocation,
              self.isRiding else { return }

        guard coordinate.horizontalAccuracy >= 0,
              coordinate.horizontalAccuracy <= 50,
              Date().timeIntervalSince(coordinate.timestamp) <= 10 else { return }
        
        if let last = lastGpsLocation {
            let distMeters = coordinate.distance(from: last)
            let elapsed = max(coordinate.timestamp.timeIntervalSince(last.timestamp), 0.1)
            let jumpSpeedKmh = distMeters / elapsed * 3.6
            // 过滤 GPS 漂移燥点 (位移大于 2 米才算有效移动)
            if distMeters > 2.0, jumpSpeedKmh <= 300 {
                accumulatedGpsDistance += (distMeters / 1000.0) // 转换为 km
            }
        }
        self.lastGpsLocation = coordinate

        if !PTDashboardConfig.shared.blueConnected {
            // iOS 系统的 coordinate.speed 是 m/s，需乘以 3.6 转换为 km/h
            let gpsSpeedKmh = max(0, coordinate.speed * 3.6)
            processSpeedMetrics(speedKmh: gpsSpeedKmh, timestamp: Date())
        }

        let point = PTRoutePoint(
            lat: coordinate.coordinate.latitude,
            lon: coordinate.coordinate.longitude,
            altitude: coordinate.altitude,
            timestamp: Date(),
            speed: PTMotion.shared.currentSpeedKmh,
            rpm: self.currentLiveRpm,
            leanAngle: self.currentLiveRoll,
            gForceY: self.currentLiveGForceY,
            gForceX: self.currentLiveGForceX,
            gForceZ: self.currentLiveGForceZ,
            slipRatio: self.currentLiveSlipRatio
        )
        self.routeArray.append(point)
        trimRouteSamplesIfNeeded()
        checkpointBlackBoxIfNeeded()
    }
        
    @objc public func handleDisconnect() {
        guard isRiding, let start = startTime else { return }
        checkpointBlackBoxIfNeeded(force: true)
        isRiding = false
                
        // 🚨 停止采样定时器
        telemetryTimer?.invalidate()
        telemetryTimer = nil

        let endTime = Date()
        let durationSec = endTime.timeIntervalSince(start)
        let durationMin = Int(durationSec / 60.0)
        
        let finalDistance = currentDistanceKm
        
        guard durationMin > 0 || finalDistance > 0.1 else {
            PTLogger.debug("trip.history.insufficient_ride", category: .database)
            let checkpointTask = blackBoxCheckpointTask
            Task {
                _ = await checkpointTask?.value
                try? await PTRideBlackBoxStore.shared.clearJournal(forRideStartTime: start, through: endTime)
            }
            PTLocationUsageCoordinator.shared.release(.ride)
            activeTripVehicleID = nil
            return
        }
        
        let reviewEvents = PTRideReviewAnalyzer.analyze(points: routeArray)
        let offRoadEventsForBlackBox = offRoadEventsArray
        let manualEventsForBlackBox = manualBlackBoxEvents
        let reportID = UUID().uuidString
        // The old timestamp-only name can collide across rides/devices. New
        // exports keep the existing prefix/extension and add report identity.
        // Existing reports and their GPX filenames remain readable unchanged.
        let generatedFileName: String? = routeArray.isEmpty ? nil :
            URL(fileURLWithPath: PTGPXRecorder.shared.makeGPXFileName())
                .deletingPathExtension().lastPathComponent + "-" + reportID + ".gpx"
        let routePointsForExport = routeArray
        let coordinatesForSnapshot = routeArray.map {
            CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)
        }
        
        PTLocationUsageCoordinator.shared.release(.ride)

        let report = PTCompletedRideReportBuilder.build(
            identity: .init(
                id: reportID,
                vehicleID: activeTripVehicleID,
                startTime: start,
                endTime: endTime,
                durationMinutes: durationMin,
                gpxFileName: generatedFileName
            ),
            metrics: .init(
                maxSpeedKmh: maxSpeed,
                maxRpm: maxRpm,
                startOdoKm: startOdo,
                endOdoKm: latestOdo,
                distanceKm: finalDistance,
                avgConsumption: latestConsumption,
                maxLeanAngleLeft: maxLeanLeft,
                maxLeanAngleRight: maxLeanRight,
                maxAccelerationG: maxAccelG,
                maxBrakingG: maxBrakeG,
                maxCorneringG: maxCornerG,
                maxBumpG: maxBump,
                maxPitchUp: maxPitchUp,
                maxPitchDown: maxPitchDown,
                idleTimeSeconds: idleTime,
                best0To100Time: best0To100Time,
                maxSlipRatio: maxSlipRatio,
                distanceSource: hasOdometerData ? .odometer : .gps,
                recordedMinimumSpeed: minSpeed
            ),
            traces: .init(
                leanAngleTrace: leanTraceArray,
                gForceYTrace: gForceYTraceArray,
                gForceXTrace: gForceXTraceArray,
                gForceZTrace: gForceZTraceArray,
                pitchTrace: pitchTraceArray,
                relativeAltitudeTrace: altitudeTraceArray,
                pressureTrace: pressureTraceArray,
                speedTrace: speedTraceArray,
                rpmTrace: rpmTraceArray,
                slipRatioTrace: slipRatioTraceArray
            ),
            events: .init(
                offRoadEvents: offRoadEventsArray,
                reviewEvents: reviewEvents
            )
        )
        activeTripVehicleID = nil
        
        // 1. 存入内存数组的最前面 (保证最新记录在列表顶部)
        tripHistory.insert(report, at: 0)
        
        // 2. 写入本地磁盘
        saveHistory()
        
        // 3. 🚨 核心：向 UI 界面发出带数据的全局广播！
        NotificationCenter.default.post(name: MotorcycleTripReportGenerated, object: report)
        
        if let fileName = generatedFileName {
            exportCompletedRoute(reportID: reportID, fileName: fileName, routePointsForExport: routePointsForExport,
                                 coordinatesForSnapshot: coordinatesForSnapshot, reviewEvents: reviewEvents)
        }

        // EN: Persist local event clips after the ride report is built; no telemetry transport is added.
        // ES: Guarda clips locales después de crear el informe; no se añade ningún transporte de telemetría.
        // 中文：行程报告生成后保存本地事件片段，不新增任何遥测传输层。
        let blackBoxPoints = routePointsForExport
        let blackBoxBuildTask = Task.detached(priority: .utility) {
            PTRideBlackBoxBuilder.makeClips(
                rideStartTime: start,
                reviewEvents: reviewEvents,
                offRoadEvents: offRoadEventsForBlackBox,
                manualEvents: manualEventsForBlackBox,
                points: blackBoxPoints
            )
        }
        let checkpointTask = blackBoxCheckpointTask
        let clearGeneration = historyClearGeneration
        enqueueBlackBoxMutation { [weak self] in
            let clips = await blackBoxBuildTask.value
            do {
                _ = await checkpointTask?.value
                if !clips.isEmpty, self?.historyClearGeneration == clearGeneration,
                   self?.historyReport(id: reportID) != nil {
                    _ = try await PTRideBlackBoxStore.shared.append(clips)
                    if self?.historyClearGeneration == clearGeneration,
                       self?.historyReport(id: reportID) != nil {
                        NotificationCenter.default.post(name: PTRideBlackBoxUpdated, object: clips)
                    }
                }
                // Finalize only this ride's checkpoint even if its report
                // was deleted while the detached builder was running.
                try await PTRideBlackBoxStore.shared.clearJournal(forRideStartTime: start, through: endTime)
            } catch {
                PTLogger.error("blackbox.commit.failed", category: .database)
            }
        }

        PTLogger.debug("trip.history.report.persistence_requested", category: .database)
    }

    private func exportCompletedRoute(reportID: String, fileName: String, routePointsForExport: [PTRoutePoint],
                                      coordinatesForSnapshot: [CLLocationCoordinate2D], reviewEvents: [PTRideReviewEvent]) {
        // EN: Persist GPX off the main thread before asking the map SDK to render its snapshot.
        // ES: Guarda el GPX fuera del hilo principal antes de pedir al SDK del mapa la instantánea.
        // 中文：先在后台完成 GPX 持久化，再请求地图 SDK 生成缩略图。
        Task { [weak self, routePointsForExport, coordinatesForSnapshot, reviewEvents] in
            do {
                guard self?.historyReport(id: reportID)?.gpxFileName == fileName else { return }
                _ = try await PTGPXRecorder.shared.exportGPXAsync(
                    from: routePointsForExport,
                    fileName: fileName
                )
                guard self?.historyReport(id: reportID)?.gpxFileName == fileName else {
                    // This filename belongs only to the new report, so a
                    // delete/clear while encoding cannot leave an orphan export.
                    _ = try? await PTDataPersistenceActor.shared.delete(fileName: fileName)
                    return
                }
                await MainActor.run {
                    guard self?.historyReport(id: reportID)?.gpxFileName == fileName else { return }
                    PTRouteSnapshotManager.shared.generateAndSaveSnapshot(
                        coordinates: coordinatesForSnapshot,
                        gpxFileName: fileName,
                        reviewEvents: reviewEvents
                    )
                }
            } catch {
                PTLogger.error("ride.export.failed", category: .media)
            }
        }
    }

    public var isRecordingRide: Bool {
        isRiding
    }

    /// EN: Add a manual marker to the current ride without changing the vehicle command path.
    /// ES: Añade una marca manual a la ruta actual sin cambiar el canal de comandos del vehículo.
    /// 中文：为当前行程添加手动标记，不改变车辆指令链路。
    @discardableResult
    public func markCurrentRideEvent(title: String = "手动事件") -> Bool {
        guard isRiding,
              let timestamp = routeArray.last?.timestamp ?? lastGpsLocation?.timestamp else {
            return false
        }

        let coordinate = routeArray.last.map {
            PTRideCoordinate(latitude: $0.lat, longitude: $0.lon)
        } ?? lastGpsLocation.map {
            PTRideCoordinate(
                latitude: $0.coordinate.latitude,
                longitude: $0.coordinate.longitude
            )
        }
        guard let coordinate, coordinate.isValid else { return false }

        let event = PTRideBlackBoxEvent(
            rideStartTime: startTime ?? timestamp,
            timestamp: timestamp,
            source: .manual,
            title: title.isEmpty ? "手动事件" : title,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            peakValue: 0,
            speedKmh: currentLiveSpeed,
            severity: 1
        )
        manualBlackBoxEvents.append(event)
        checkpointBlackBoxIfNeeded(force: true)
        PTLogger.debug("trip.blackbox.manual_event", category: .general)
        return true
    }

    // EN: Checkpoint only the bounded active-ride window; this is best-effort and never blocks telemetry.
    // ES: Solo guarda un punto de control de la ventana limitada; es un esfuerzo opcional y nunca bloquea la telemetría.
    // 中文：只检查点保存活动行程的有界窗口，失败可接受且不会阻塞遥测。
    private func checkpointBlackBoxIfNeeded(force: Bool = false) {
        guard let rideStartTime = startTime else { return }
        let now = Date()
        if !force,
           let lastBlackBoxCheckpointAt,
           now.timeIntervalSince(lastBlackBoxCheckpointAt) < 10 {
            return
        }
        lastBlackBoxCheckpointAt = now
        let points = Array(routeArray.suffix(PTRideBlackBoxStore.maximumJournalPointCount))
        let events = Array(manualBlackBoxEvents.suffix(PTRideBlackBoxStore.maximumJournalEventCount))
        let previousCheckpoint = blackBoxCheckpointTask
        let recovery = blackBoxRecoveryTask
        let checkpointTask = Task.detached(priority: .utility) {
            // Never overwrite the previous process's interrupted-ride journal
            // while its recovery is still reading/finalizing it.
            _ = await recovery?.value
            // Preserve the existing sample cadence; serialize disk ownership
            // so completion of the last checkpoint also waits for earlier ones.
            _ = await previousCheckpoint?.value
            do {
                try await PTRideBlackBoxStore.shared.checkpoint(
                    rideStartTime: rideStartTime,
                    points: points,
                    manualEvents: events,
                    checkpointAt: now
                )
            } catch {
                PTLogger.warning("blackbox.checkpoint.failed", category: .database)
            }
        }
        blackBoxCheckpointTask = checkpointTask
    }

    // EN: Recover an interrupted ride journal before the next ride can overwrite its bounded checkpoint.
    // ES: Recupera el diario de un viaje interrumpido antes de que el siguiente viaje sobrescriba su punto de control limitado.
    // 中文：在下一次行程覆盖有界检查点前，先恢复被中断行程的日志。
    private func recoverBlackBoxJournal() {
        let clearGeneration = historyClearGeneration
        let load = historyLoadTask
        let id = UUID()
        blackBoxMutationID = id
        let task = Task { @MainActor [weak self] in
            defer {
                self?.blackBoxRecoveryTask = nil
                if self?.blackBoxMutationID == id {
                    self?.blackBoxMutationID = nil
                    self?.blackBoxMutationTask = nil
                }
            }
            do {
                guard let journal = try await PTRideBlackBoxStore.shared.recoverJournal() else { return }
                // Existing history tombstones survive process termination.
                // Do not revive a completed checkpoint predating a clear.
                _ = await load?.value
                guard !Task.isCancelled, let self else { return }
                if let cutoff = self.historyClearedAt, journal.checkpointAt <= cutoff {
                    try await PTRideBlackBoxStore.shared.clearJournal(forRideStartTime: journal.rideStartTime, through: journal.checkpointAt)
                    return
                }
                let reviewEvents = PTRideReviewAnalyzer.analyze(points: journal.points)
                let clips = PTRideBlackBoxBuilder.makeClips(
                    rideStartTime: journal.rideStartTime,
                    reviewEvents: reviewEvents,
                    offRoadEvents: [],
                    manualEvents: journal.manualEvents,
                    points: journal.points,
                    createdAt: journal.checkpointAt,
                    origin: .recovered
                )
                if !clips.isEmpty, self.historyClearGeneration == clearGeneration {
                    _ = try await PTRideBlackBoxStore.shared.append(clips)
                    if self.historyClearGeneration == clearGeneration {
                        NotificationCenter.default.post(name: PTRideBlackBoxUpdated, object: clips)
                    }
                }
                try await PTRideBlackBoxStore.shared.clearJournal(forRideStartTime: journal.rideStartTime, through: journal.checkpointAt)
            } catch {
                PTLogger.warning("blackbox.recovery.failed", category: .database)
            }
        }
        blackBoxRecoveryTask = task
        blackBoxMutationTask = task
    }
    
    deinit {
        blackBoxRecoveryTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    private var currentDistanceKm: Double {
        if hasOdometerData, latestOdo >= startOdo {
            return latestOdo - startOdo
        }
        return accumulatedGpsDistance
    }

    // EN: Sample all parallel traces together and compact by two when the active ride exceeds the memory budget.
    // ES: Muestrea todas las trazas paralelas juntas y reduce a la mitad cuando el viaje supera el presupuesto de memoria.
    // 中文：所有并行轨迹一起采样，超过内存预算时成对压缩，保证各数组长度一致。
    private func appendTelemetrySample() {
        telemetrySampleCounter += 1
        guard telemetrySampleCounter.isMultiple(of: telemetrySamplingStride) else { return }

        leanTraceArray.append(currentLiveRoll)
        pitchTraceArray.append(currentLivePitch)
        gForceXTraceArray.append(currentLiveGForceX)
        gForceYTraceArray.append(currentLiveGForceY)
        gForceZTraceArray.append(currentLiveGForceZ)
        altitudeTraceArray.append(currentLiveAltitude)
        pressureTraceArray.append(currentLivePressure)
        speedTraceArray.append(currentLiveSpeed)
        rpmTraceArray.append(currentLiveRpm)
        slipRatioTraceArray.append(currentLiveSlipRatio)

        guard leanTraceArray.count > maxTelemetrySampleCount else { return }

        func compact<T>(_ values: [T]) -> [T] {
            values.enumerated().compactMap { index, value in
                index.isMultiple(of: 2) ? value : nil
            }
        }

        leanTraceArray = compact(leanTraceArray)
        pitchTraceArray = compact(pitchTraceArray)
        gForceXTraceArray = compact(gForceXTraceArray)
        gForceYTraceArray = compact(gForceYTraceArray)
        gForceZTraceArray = compact(gForceZTraceArray)
        altitudeTraceArray = compact(altitudeTraceArray)
        pressureTraceArray = compact(pressureTraceArray)
        speedTraceArray = compact(speedTraceArray)
        rpmTraceArray = compact(rpmTraceArray)
        slipRatioTraceArray = compact(slipRatioTraceArray)
        telemetrySamplingStride = min(telemetrySamplingStride * 2, maxTelemetrySampleCount)
        telemetrySampleCounter = 0
    }

    private func trimRouteSamplesIfNeeded() {
        guard routeArray.count > maxTelemetrySampleCount else { return }
        routeArray = routeArray.enumerated().compactMap { index, point in
            index.isMultiple(of: 2) ? point : nil
        }
    }
}

//MARK: No Connect ble
extension PTTripManager {
    private func processSpeedMetrics(speedKmh: Double, timestamp: Date) {
        self.currentLiveSpeed = speedKmh
        
        // 1. 怠速时长计算 (利用两次数据包的时间差累加)
        if let lastTime = lastControlUpdateTime {
            let delta = timestamp.timeIntervalSince(lastTime)
            if speedKmh < 2.0 {
                idleTime += delta
            }
        }
        lastControlUpdateTime = timestamp
        
        // 2. 0-100 km/h 高精度自动计时
        if speedKmh <= 2.0 {
            zeroToHundredStartTime = timestamp
        } else if speedKmh >= 100.0 {
            if let start = zeroToHundredStartTime {
                let achievedTime = timestamp.timeIntervalSince(start)
                // 基础防噪：成绩需大于2秒才合理
                if achievedTime > 2.0 {
                    if best0To100Time == nil || achievedTime < best0To100Time! {
                        best0To100Time = achievedTime
                        PTLogger.debug("trip.acceleration.best.updated", category: .general)
                    }
                }
                zeroToHundredStartTime = nil
            }
        }
        
        // 3. 更新极限速度极值
        PTMotion.shared.currentSpeedKmh = speedKmh
        if speedKmh > maxSpeed { maxSpeed = speedKmh }
        if speedKmh > 1.0 && speedKmh < minSpeed { minSpeed = speedKmh }
    }
}

//MARK: - ADV 打滑率与事件引擎
extension PTTripManager {
    private func updateRearWheelSpeed(
        _ value: Double,
        source: PTVehicleTelemetrySource,
        timestamp: Date
    ) {
        guard value.isFinite, value >= 0 else { return }
        latestRearSpeedSample = PTTelemetrySample(
            value: value,
            source: source,
            capturedAt: timestamp
        )
        evaluateWheelSpeedConsistency(at: timestamp)
    }

    private func updateFrontWheelSpeed(
        _ value: Double,
        source: PTVehicleTelemetrySource,
        timestamp: Date
    ) {
        guard value.isFinite, value >= 0 else { return }
        latestFrontSpeedSample = PTTelemetrySample(
            value: value,
            source: source,
            capturedAt: timestamp
        )
        evaluateWheelSpeedConsistency(at: timestamp)
    }

    // EN: Report only time-aligned wheel-speed mismatch; do not infer road type or traction control intervention.
    // ES: Informa solo diferencias de velocidad de rueda alineadas en el tiempo; no infiere el tipo de camino ni la intervención del control de tracción.
    // 中文：只报告时间对齐后的轮速差异，不推断路面类型或 TCS 介入。
    private func evaluateWheelSpeedConsistency(at timestamp: Date) {
        let result = wheelSpeedConsistencyTracker.update(
            rear: latestRearSpeedSample,
            front: latestFrontSpeedSample,
            at: timestamp
        )
        let signedRatio = result.rearMinusFrontKmh / max(
            max(latestRearSpeedSample?.value ?? 0, latestFrontSpeedSample?.value ?? 0),
            1
        ) * 100
        let clampedRatio = min(max(signedRatio, -50), 200)

        switch result.state {
        case .mismatch:
            currentLiveSlipRatio = clampedRatio
            maxSlipRatio = max(maxSlipRatio, abs(clampedRatio))
            currentTractionLevelName = PTDashboardConfig.languageFunc(text: "ride_readiness_attention")
            recordOffRoadEvent(ratio: abs(clampedRatio))
        case .normal:
            currentLiveSlipRatio = clampedRatio
            maxSlipRatio = max(maxSlipRatio, abs(clampedRatio))
            currentTractionLevelName = PTDashboardConfig.languageFunc(text: "ride_readiness_ready")
        case .unavailable:
            currentLiveSlipRatio = 0
            currentTractionLevelName = PTDashboardConfig.languageFunc(text: "ride_readiness_unavailable")
        }
    }
    
    private func recordOffRoadEvent(ratio: Double) {
        let now = Date()
        // ⏲ 防抖 5 秒：防止泥坑里疯狂打点
        if let last = lastOffRoadEventTime, now.timeIntervalSince(last) < 5.0 { return }
        guard let loc = lastGpsLocation else { return }
        
        let event = PTTripOffRoadEvent(
            timestamp: now,
            latitude: loc.coordinate.latitude,
            longitude: loc.coordinate.longitude,
            slipRatio: ratio,
            info: PTDashboardConfig.languageFunc(text: "ride_readiness_attention")
        )
        self.offRoadEventsArray.append(event)
        self.lastOffRoadEventTime = now
        PTLogger.debug("trip.offroad.event.recorded", category: .general)
    }
}

// MARK: - 单条历史记录删除引擎
extension PTTripManager {
    
    /// 删除指定的行程记录（包含清理本地 GPX 与 JPG 缓存文件）
    /// - Parameter trip: 需要删除的行程模型
    public func deleteTrip(_ trip: PTTripReport) {
        
        // 1. 从内存数组中安全移除 (利用 startTime 作为唯一标识符)
        // 使用 removeAll(where:) 是 Swift 中最高效的做法
        markHistoryMutation()
        if !historyHasLoaded {
            historyDeletedTripIDsBeforeLoad.insert(trip.id)
        }
        historyDeletedTripIDs[trip.id] = Date()
        tripHistory.removeAll { $0.id == trip.id }
        
        // 2. 重新写入历史记录的 JSON 文件，并触发 iCloud 同步
        saveHistory()
        
        // 3. 深度清理：销毁与之关联的 GPX 轨迹文件和 JPG 缩略图文件
        if let gpxName = trip.gpxFileName,
           // Legacy same-second filenames may have multiple owners. Before
           // initial history restoration, conservatively retain the resource.
           historyHasLoaded, !tripHistory.contains(where: { $0.gpxFileName == gpxName }) {
            let jpgName = gpxName.replacingOccurrences(of: ".gpx", with: ".jpg")
            deleteFileFromDisk(fileName: gpxName)
            deleteFileFromDisk(fileName: jpgName)
        }

        enqueueBlackBoxMutation {
            do {
                let deletedCount = try await PTRideBlackBoxStore.shared.deleteClips(
                    forRideStartTime: trip.startTime
                )
                if deletedCount > 0 {
                    await MainActor.run {
                        NotificationCenter.default.post(name: PTRideBlackBoxUpdated, object: nil)
                    }
                }
            } catch {
                PTLogger.warning("trip.history.related_clip_cleanup.failed", category: .database)
            }
        }

        PTLogger.debug("history.delete.requested", category: .database)
    }
    
    /// 辅助方法：物理删除 iOS 沙盒中的指定文件
    private func deleteFileFromDisk(fileName: String) {
        // EN: Delete local and cloud copies through the same serialized persistence boundary.
        // ES: Elimina las copias local y de nube mediante el mismo límite de persistencia serializado.
        // 中文：通过同一个串行持久化边界删除本地和云端副本。
        Task {
            do {
                let result = try await PTDataPersistenceActor.shared.delete(
                    fileName: fileName,
                    deleteFromICloud: true
                )
                if result.didDeleteLocal {
                    PTLogger.debug("history.asset.local_delete.success", category: .database)
                }
                if result.cloudErrorDescription != nil {
                    PTLogger.warning("history.asset.cloud_delete.failed", category: .database)
                } else if result.didDeleteCloud {
                    PTLogger.debug("history.asset.cloud_delete.success", category: .database)
                }
            } catch {
                PTLogger.error("history.asset.delete.failed", category: .database)
            }
        }
    }
}

extension PTTripManager:PTMotionDelegate {
    public func motionManager(_ manager: PTMotion, didUpdateData data: PTMotionData) {
        self.maxLeanLeft = data.maxLeftLean
        self.maxLeanRight = data.maxRightLean
        self.currentLiveRoll = data.roll
        self.currentLivePitch = data.pitch
        self.currentLiveGForceX = data.gForceX
        self.currentLiveGForceY = data.gForceY
        self.currentLiveGForceZ = data.gForceZ
        self.currentLiveAltitude = data.relativeAltitude
        self.currentLivePressure = data.pressure
        
        if data.gForceY > self.maxAccelG { self.maxAccelG = data.gForceY }
        if data.gForceY < self.maxBrakeG { self.maxBrakeG = data.gForceY } // 刹车通常为负值
        if abs(data.gForceX) > self.maxCornerG { self.maxCornerG = abs(data.gForceX) }
        if abs(data.gForceZ) > self.maxBump { self.maxBump = abs(data.gForceZ) }
        if data.pitch > self.maxPitchUp { self.maxPitchUp = data.pitch }
        if data.pitch < self.maxPitchDown { self.maxPitchDown = data.pitch }
    }
}

extension PTTripManager:PTBLEDashboardDelegate {
    func dashboardManager(_ manager: PTBluetoothServerManager, didChangeConnectionState isConnected: Bool) {
        if isConnected {
            handleConnect()
        } else {
            handleDisconnect()
        }
    }
    
    func dashboardManager(_ manager: PTBluetoothServerManager, dashboardData data: Any?) {
        if isRiding, let data1 = data as? PTDashboardData1 {
            // EN: Ignore unavailable dashboard metrics so a sentinel cannot alter trip statistics.
            // ES: Ignora las métricas no disponibles para que un centinela no altere las estadísticas.
            // 中文：忽略不可用仪表指标，避免哨兵值改变骑行统计。
            if data1.odometerAvailability.isAvailable, !hasOdometerData, data1.odoKm > 0 {
                startOdo = data1.odoKm
                hasOdometerData = true
            }
            if data1.odometerAvailability.isAvailable {
                latestOdo = data1.odoKm
            }
            if data1.averageConsumptionAvailability.isAvailable {
                latestConsumption = data1.avgConsumptionLt
            }
        } else if isRiding, let control = data as? PTDashboardControl,!PTMotoTelemetryManager.shared.isConnected{
            if control.engineRpmAvailability.isAvailable {
                let rpm = control.engineRpm
                self.currentLiveRpm = rpm
                if rpm > maxRpm { maxRpm = rpm }
            }

            // EN: Feed only an available BLE speed into ride metrics.
            // ES: Alimenta las métricas solo con una velocidad BLE disponible.
            // 中文：只有 BLE 车速有效时，才写入骑行分析。
            if control.vehicleSpeedAvailability.isAvailable {
                let timestamp = Date()
                let source: PTVehicleTelemetrySource = manager.dashboardConnectionIdentity?.isUsable == true
                    ? .dashboardBluetooth
                    : .unknown
                processSpeedMetrics(speedKmh: control.vehicleSpeedKmh, timestamp: timestamp)
                updateRearWheelSpeed(
                    control.vehicleSpeedKmh,
                    source: source,
                    timestamp: timestamp
                )
            }
        } else if isRiding, let absStatus = data as? PTAbsStatus {
            if absStatus.frontWheelSpeedAvailability.isAvailable {
                let source: PTVehicleTelemetrySource = manager.dashboardConnectionIdentity?.isUsable == true
                    ? .dashboardBluetooth
                    : .unknown
                updateFrontWheelSpeed(
                    absStatus.frontWheelSpeedKmh,
                    source: source,
                    timestamp: Date()
                )
            }
        }
    }
}

extension PTTripManager:PTMotoTelemetryDelegate {
    public func telemetryManager(_ manager: PTMotoTelemetryManager, didUpdateMeasurements measurements: [String: Any]) {
        if let speed = measurements[OBDCommand.mode1(.speed).properties.command] as? Double {
            processSpeedMetrics(speedKmh: speed, timestamp: Date())
        }
        if let rpm = measurements[OBDCommand.mode1(.rpm).properties.command] as? Double {
            self.currentLiveRpm = Int(rpm)
            if Int(rpm) > maxRpm { maxRpm = Int(rpm) }
        }
    }
}
