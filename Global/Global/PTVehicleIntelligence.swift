//
//  PTVehicleIntelligence.swift
//  CrazyDashboard
//
//  EN: Build 85 turns mature read-only vehicle data into evidence-backed insights.
//  ES: Build 85 convierte datos maduros de solo lectura en observaciones con evidencia.
//  中文：Build 85 将成熟的只读车辆数据转换为带证据的可解释洞察。
//

import Foundation
import UIKit

// EN: Severity is deliberately descriptive; an insight never represents an ECU write or a repair diagnosis.
// ES: La severidad es descriptiva; una observación nunca representa una escritura en la ECU ni un diagnóstico de reparación.
// 中文：严重级别只用于描述；洞察不会代表 ECU 写入或维修诊断。
nonisolated enum PTVehicleIntelligenceSeverity: Int, Codable, CaseIterable, Equatable, Sendable {
    case unknown
    case healthy
    case observe
    case attention
    case critical
}

nonisolated enum PTVehicleIntelligenceEvidenceSource: String, Codable, CaseIterable, Equatable, Sendable {
    case healthTimeline
    case rideDNA
    case roadSurface
    case trip
    case diagnostic
    case maintenance
    case confirmedSemanticState
}

nonisolated enum PTVehicleIntelligenceEvidenceQuality: String, Codable, CaseIterable, Equatable, Sendable {
    case confirmed
    case observed
    case inferred
    case insufficient
    case syntheticExcluded

    var mayNotify: Bool {
        self == .confirmed || self == .observed
    }
}

nonisolated enum PTVehicleIntelligenceInsightKind: String, Codable, CaseIterable, Equatable, Sendable {
    case batteryTrend
    case batteryLow
    case engineBaseline
    case confirmedDTC
    case pendingDTC
    case maintenance
    case lastRide
    case rideReview
    case roadSummary
    case absWarning
}

nonisolated struct PTVehicleIntelligenceEvidence: Codable, Equatable, Sendable {
    let source: PTVehicleIntelligenceEvidenceSource
    let windowStart: Date
    let windowEnd: Date
    let sampleCount: Int
    let quality: PTVehicleIntelligenceEvidenceQuality
    let note: String

    init(
        source: PTVehicleIntelligenceEvidenceSource,
        windowStart: Date,
        windowEnd: Date,
        sampleCount: Int,
        quality: PTVehicleIntelligenceEvidenceQuality,
        note: String
    ) {
        self.source = source
        self.windowStart = min(windowStart, windowEnd)
        self.windowEnd = max(windowStart, windowEnd)
        self.sampleCount = max(sampleCount, 0)
        self.quality = quality
        self.note = String(note.prefix(240))
    }
}

nonisolated struct PTVehicleIntelligenceInsight: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let kind: PTVehicleIntelligenceInsightKind
    let titleKey: String
    let severity: PTVehicleIntelligenceSeverity
    let primaryValue: Double?
    let secondaryValue: Double?
    let sampleCount: Int
    let evidence: [PTVehicleIntelligenceEvidence]
    let generatedAt: Date
    let expiresAt: Date?
    let isActionable: Bool
    let isSynthetic: Bool

    init(
        id: String,
        kind: PTVehicleIntelligenceInsightKind,
        titleKey: String,
        severity: PTVehicleIntelligenceSeverity,
        primaryValue: Double? = nil,
        secondaryValue: Double? = nil,
        sampleCount: Int = 0,
        evidence: [PTVehicleIntelligenceEvidence],
        generatedAt: Date,
        expiresAt: Date? = nil,
        isActionable: Bool,
        isSynthetic: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.titleKey = titleKey
        self.severity = severity
        self.primaryValue = primaryValue?.isFinite == true ? primaryValue : nil
        self.secondaryValue = secondaryValue?.isFinite == true ? secondaryValue : nil
        self.sampleCount = max(sampleCount, 0)
        self.evidence = evidence
        self.generatedAt = generatedAt
        self.expiresAt = expiresAt
        self.isActionable = isActionable
        self.isSynthetic = isSynthetic
    }
}

nonisolated struct PTVehicleIntelligenceReview: Codable, Equatable, Sendable {
    let evaluatedRuleCount: Int
    let actionableInsightCount: Int
    let suppressedRuleIDs: [String]

    init(
        evaluatedRuleCount: Int,
        actionableInsightCount: Int,
        suppressedRuleIDs: [String]
    ) {
        self.evaluatedRuleCount = max(evaluatedRuleCount, 0)
        self.actionableInsightCount = max(actionableInsightCount, 0)
        self.suppressedRuleIDs = Array(Set(suppressedRuleIDs)).sorted()
    }
}

nonisolated struct PTVehicleIntelligenceSummary: Codable, Equatable, Sendable {
    let vehicleID: UUID
    let generatedAt: Date
    let overallState: PTVehicleIntelligenceSeverity
    let insights: [PTVehicleIntelligenceInsight]
    let evidenceCount: Int
    let lastRideAt: Date?
    let maintenanceRemainingKm: Double?
    let falsePositiveReview: PTVehicleIntelligenceReview

    init(
        vehicleID: UUID,
        generatedAt: Date,
        overallState: PTVehicleIntelligenceSeverity,
        insights: [PTVehicleIntelligenceInsight],
        evidenceCount: Int,
        lastRideAt: Date?,
        maintenanceRemainingKm: Double?,
        falsePositiveReview: PTVehicleIntelligenceReview
    ) {
        self.vehicleID = vehicleID
        self.generatedAt = generatedAt
        self.overallState = overallState
        self.insights = insights
        self.evidenceCount = max(evidenceCount, 0)
        self.lastRideAt = lastRideAt
        self.maintenanceRemainingKm = maintenanceRemainingKm
        self.falsePositiveReview = falsePositiveReview
    }
}

// EN: The Twin adapter exposes only bounded, read-only presentation data to the renderer.
// ES: El adaptador del Twin expone al renderizador solo datos acotados y de presentación de solo lectura.
// 中文：Twin 适配器只向渲染器提供有界的只读展示数据。
nonisolated struct PTVehicleTwinIntelligencePresentation: Equatable, Sendable {
    let state: PTVehicleIntelligenceSeverity
    let evidenceCount: Int
    let maintenanceRemainingKm: Double?
    let insights: [PTVehicleIntelligenceInsight]
}

nonisolated enum PTVehicleTwinIntelligenceAdapter {
    static func make(from summary: PTVehicleIntelligenceSummary) -> PTVehicleTwinIntelligencePresentation {
        PTVehicleTwinIntelligencePresentation(
            state: summary.overallState,
            evidenceCount: summary.evidenceCount,
            maintenanceRemainingKm: summary.maintenanceRemainingKm,
            insights: Array(summary.insights.prefix(5))
        )
    }
}

// EN: The input is a snapshot of existing stores, so analysis cannot open BLE, ELM327, YMOBD, or a write path.
// ES: La entrada es una instantánea de almacenes existentes; el análisis no puede abrir BLE, ELM327, YMOBD ni una ruta de escritura.
// 中文：输入只是现有存储的快照，分析层不会打开 BLE、ELM327、YMOBD，也不会进入写入路径。
nonisolated struct PTVehicleIntelligenceInput: Sendable {
    let vehicleID: UUID
    let healthPoints: [PTVehicleHealthPoint]
    let roadSegments: [PTRoadSurfaceSegment]
    let tripReports: [PTTripReport]
    let profile: PTMotorcycleProfile?
    let twin: PTVehicleTwinSnapshot
    let now: Date
}

nonisolated enum PTVehicleIntelligenceAnalyzer {
    static let evaluatedRuleCount = 10

    static func make(input: PTVehicleIntelligenceInput, rideProjection: PTRideDNAIntelligenceProjection? = nil) -> PTVehicleIntelligenceSummary {
        let health = input.healthPoints
            .filter { $0.vehicleID == input.vehicleID }
            .sorted { $0.capturedAt < $1.capturedAt }
        let realHealth = health.filter { !$0.isSynthetic }
        let realRoad = input.roadSegments
            .filter { $0.vehicleID == input.vehicleID && !$0.isSynthetic }
            .sorted { $0.endedAt < $1.endedAt }
        let vehicleTrips = input.tripReports
            .filter { $0.vehicleID == input.vehicleID }
            .sorted { $0.endTime < $1.endTime }

        var insights: [PTVehicleIntelligenceInsight] = []
        var suppressed: [String] = []

        appendBatteryInsights(
            health: health,
            realHealth: realHealth,
            now: input.now,
            insights: &insights,
            suppressed: &suppressed
        )
        appendEngineBaseline(
            realHealth: realHealth,
            now: input.now,
            insights: &insights,
            suppressed: &suppressed
        )
        appendDiagnosticInsights(
            realHealth: realHealth,
            now: input.now,
            insights: &insights,
            suppressed: &suppressed
        )
        let maintenanceRemaining = appendMaintenanceInsight(
            health: realHealth,
            profile: input.profile,
            now: input.now,
            insights: &insights,
            suppressed: &suppressed
        )
        appendRideInsights(
            trips: vehicleTrips,
            rideProjection: rideProjection,
            now: input.now,
            insights: &insights,
            suppressed: &suppressed
        )
        appendRoadInsights(
            segments: realRoad,
            vehicleID: input.vehicleID,
            now: input.now,
            insights: &insights,
            suppressed: &suppressed
        )
        appendConfirmedSemanticInsights(
            twin: input.twin,
            now: input.now,
            insights: &insights,
            suppressed: &suppressed
        )

        let activeInsights = deduplicated(insights, now: input.now)
        let actionableCount = activeInsights.filter { $0.isActionable }.count
        let state: PTVehicleIntelligenceSeverity
        if let highest = activeInsights
            .filter({ $0.isActionable })
            .map(\.severity)
            .max(by: { $0.rawValue < $1.rawValue }) {
            state = highest
        } else if !activeInsights.isEmpty {
            state = .observe
        } else if !realHealth.isEmpty || !realRoad.isEmpty || !vehicleTrips.isEmpty {
            state = .healthy
        } else {
            state = .unknown
        }

        return PTVehicleIntelligenceSummary(
            vehicleID: input.vehicleID,
            generatedAt: input.now,
            overallState: state,
            insights: activeInsights,
            evidenceCount: activeInsights.reduce(0) { partial, insight in
                partial + insight.evidence.reduce(0) { $0 + $1.sampleCount }
            },
            lastRideAt: vehicleTrips.last?.endTime,
            maintenanceRemainingKm: maintenanceRemaining,
            falsePositiveReview: PTVehicleIntelligenceReview(
                evaluatedRuleCount: evaluatedRuleCount,
                actionableInsightCount: actionableCount,
                suppressedRuleIDs: suppressed
            )
        )
    }

    private static func appendBatteryInsights(
        health: [PTVehicleHealthPoint],
        realHealth: [PTVehicleHealthPoint],
        now: Date,
        insights: inout [PTVehicleIntelligenceInsight],
        suppressed: inout [String]
    ) {
        let allSamples = health.compactMap { point -> (date: Date, value: Double, synthetic: Bool)? in
            let value = point.crankVoltage ?? point.restingVoltage ?? point.batteryVoltage
            guard let value, value.isFinite, value > 0 else { return nil }
            return (point.capturedAt, value, point.isSynthetic)
        }.sorted { $0.date < $1.date }
        let realSamples = realHealth.compactMap { point -> (date: Date, value: Double)? in
            let value = point.crankVoltage ?? point.restingVoltage ?? point.batteryVoltage
            guard let value, value.isFinite, value > 0 else { return nil }
            return (point.capturedAt, value)
        }.sorted { $0.date < $1.date }

        if realSamples.count < 6 {
            suppressed.append("battery.crank.trend.insufficient-samples")
        }

        if realSamples.count >= 6 {
            let window = Array(realSamples.suffix(6))
            let nonIncreasingTransitions = zip(window, window.dropFirst()).filter { $0.value >= $1.value }.count
            if nonIncreasingTransitions >= 4, let first = window.first, let latest = window.last, latest.value < first.value {
                insights.append(
                    PTVehicleIntelligenceInsight(
                        id: "battery.crank.trend",
                        kind: .batteryTrend,
                        titleKey: "obd_diagnostic_battery",
                        severity: .attention,
                        primaryValue: latest.value,
                        secondaryValue: first.value,
                        sampleCount: window.count,
                        evidence: [evidence(
                            source: .healthTimeline,
                            dates: window.map(\.date),
                            count: window.count,
                            quality: .observed,
                            note: "Six real startup voltage observations show a mostly non-increasing trend."
                        )],
                        generatedAt: now,
                        isActionable: true
                    )
                )
                return
            }
        }

        guard let latest = realSamples.last else {
            if allSamples.contains(where: { $0.synthetic }) {
                suppressed.append("battery.low.synthetic-only")
            }
            return
        }
        guard latest.value < 10.0, latest.value >= 6.0 else { return }
        insights.append(
            PTVehicleIntelligenceInsight(
                id: "battery.low-voltage",
                kind: .batteryLow,
                titleKey: "obd_diagnostic_battery",
                severity: .attention,
                primaryValue: latest.value,
                sampleCount: 1,
                evidence: [evidence(
                    source: .healthTimeline,
                    dates: [latest.date],
                    count: 1,
                    quality: .observed,
                    note: "The latest real startup or resting voltage is below the observation threshold."
                )],
                generatedAt: now,
                isActionable: true
            )
        )
    }

    private static func appendEngineBaseline(
        realHealth: [PTVehicleHealthPoint],
        now: Date,
        insights: inout [PTVehicleIntelligenceInsight],
        suppressed: inout [String]
    ) {
        let samples = realHealth.compactMap { point in
            point.idleRPM.map { (date: point.capturedAt, value: $0) }
        }
        guard samples.count >= 3 else {
            suppressed.append("engine.idle.baseline.insufficient-samples")
            return
        }
        let values = samples.map(\.value)
        let average = values.reduce(0, +) / Double(values.count)
        insights.append(
            PTVehicleIntelligenceInsight(
                id: "engine.idle.baseline",
                kind: .engineBaseline,
                titleKey: "ride_dna_engine",
                severity: .observe,
                primaryValue: average,
                secondaryValue: values.max(),
                sampleCount: values.count,
                evidence: [evidence(
                    source: .healthTimeline,
                    dates: samples.map(\.date),
                    count: samples.count,
                    quality: .observed,
                    note: "Observed idle RPM baseline; no factory fault threshold is asserted."
                )],
                generatedAt: now,
                isActionable: false
            )
        )
    }

    private static func appendDiagnosticInsights(
        realHealth: [PTVehicleHealthPoint],
        now: Date,
        insights: inout [PTVehicleIntelligenceInsight],
        suppressed: inout [String]
    ) {
        guard let point = realHealth.reversed().first(where: {
            $0.confirmedDTCCount != nil || $0.pendingDTCCount != nil || $0.permanentDTCCount != nil
        }) else {
            suppressed.append("diagnostic.no-confirmed-snapshot")
            return
        }
        let confirmed = max(point.confirmedDTCCount ?? 0, 0)
        let pending = max(point.pendingDTCCount ?? 0, 0)
        let permanent = max(point.permanentDTCCount ?? 0, 0)
        if confirmed > 0 {
            insights.append(
                diagnosticInsight(
                    id: "diagnostic.confirmed-dtc",
                    kind: .confirmedDTC,
                    count: confirmed,
                    severity: .critical,
                    point: point,
                    quality: .confirmed,
                    now: now,
                    actionable: true
                )
            )
        }
        if pending + permanent > 0 {
            insights.append(
                diagnosticInsight(
                    id: "diagnostic.pending-dtc",
                    kind: .pendingDTC,
                    count: pending + permanent,
                    severity: .attention,
                    point: point,
                    quality: .observed,
                    now: now,
                    actionable: true
                )
            )
        }
        if confirmed == 0, pending == 0, permanent == 0 {
            suppressed.append("diagnostic.empty-dtc-snapshot")
        }
    }

    private static func diagnosticInsight(
        id: String,
        kind: PTVehicleIntelligenceInsightKind,
        count: Int,
        severity: PTVehicleIntelligenceSeverity,
        point: PTVehicleHealthPoint,
        quality: PTVehicleIntelligenceEvidenceQuality,
        now: Date,
        actionable: Bool
    ) -> PTVehicleIntelligenceInsight {
        PTVehicleIntelligenceInsight(
            id: id,
            kind: kind,
            titleKey: "obd_diagnostic_dtcs",
            severity: severity,
            primaryValue: Double(count),
            sampleCount: 1,
            evidence: [evidence(
                source: .diagnostic,
                dates: [point.capturedAt],
                count: 1,
                quality: quality,
                note: "Structured diagnostic counts from the latest real diagnostic snapshot."
            )],
            generatedAt: now,
            isActionable: actionable
        )
    }

    private static func appendRideInsights(
        trips: [PTTripReport],
        rideProjection: PTRideDNAIntelligenceProjection?,
        now: Date,
        insights: inout [PTVehicleIntelligenceInsight],
        suppressed: inout [String]
    ) {
        guard let latest = trips.last else {
            suppressed.append("ride.last.no-report")
            return
        }
        let rideExpiry = latest.endTime.addingTimeInterval(24 * 60 * 60)
        // The final deduplication previously discarded these same expired insights.
        guard rideExpiry > now else { return }
        let dna: PTRideDNAIntelligenceProjection
        if let rideProjection, rideProjection.reportID == latest.id, rideProjection.vehicleID == latest.vehicleID {
            dna = rideProjection
        } else {
            dna = PTRideDNABuilder.intelligenceProjection(report: latest)
        }
        insights.append(
            PTVehicleIntelligenceInsight(
                id: "ride.last-summary",
                kind: .lastRide,
                titleKey: "ride_analysis_history",
                severity: .observe,
                primaryValue: latest.distanceKm,
                secondaryValue: latest.maxSpeedKmh,
                sampleCount: max(dna.sampleCount, 1),
                evidence: [
                    evidence(
                        source: .trip,
                        dates: [latest.startTime, latest.endTime],
                        count: 1,
                        quality: .observed,
                        note: "Latest completed trip report for the selected vehicle."
                    ),
                    evidence(
                        source: .rideDNA,
                        dates: [now, now],
                        count: max(dna.sampleCount, 1),
                        quality: .inferred,
                        note: "Ride DNA is descriptive and is not a mechanical fault diagnosis."
                    )
                ],
                generatedAt: now,
                expiresAt: rideExpiry,
                isActionable: false
            )
        )

        guard let marker = dna.reviewMarker else { return }
        insights.append(
            PTVehicleIntelligenceInsight(
                id: "ride.review.\(marker.kind.rawValue)",
                kind: .rideReview,
                titleKey: "ride_dna_title",
                severity: .observe,
                primaryValue: marker.value,
                secondaryValue: marker.severity,
                sampleCount: max(dna.sampleCount, 1),
                evidence: [evidence(
                    source: .rideDNA,
                    dates: [latest.startTime, latest.endTime],
                    count: max(dna.sampleCount, 1),
                    quality: .inferred,
                    note: "A high-severity descriptive ride marker needs human review before any conclusion."
                )],
                generatedAt: now,
                expiresAt: rideExpiry,
                isActionable: false
            )
        )
    }

    private static func appendRoadInsights(
        segments: [PTRoadSurfaceSegment],
        vehicleID: UUID,
        now: Date,
        insights: inout [PTVehicleIntelligenceInsight],
        suppressed: inout [String]
    ) {
        guard !segments.isEmpty else {
            suppressed.append("road.summary.no-real-segment")
            return
        }
        let summary = PTRoadSurfaceAnalyzer.summary(for: segments, vehicleID: vehicleID, now: now)
        guard summary.roughSegmentCount > 0 || summary.severeSegmentCount > 0 || (summary.maximumVerticalImpactG ?? 0) >= 1.25 else {
            return
        }
        let roadExpiry = (summary.latestSegmentAt ?? segments.last?.endedAt ?? now)
            .addingTimeInterval(24 * 60 * 60)
        insights.append(
            PTVehicleIntelligenceInsight(
                id: "road.latest-summary",
                kind: .roadSummary,
                titleKey: "road_surface_intelligence",
                severity: .observe,
                primaryValue: summary.maximumVerticalImpactG,
                secondaryValue: Double(summary.roughSegmentCount + summary.severeSegmentCount),
                sampleCount: summary.sampleCount,
                evidence: [evidence(
                    source: .roadSurface,
                    dates: segments.map(\.endedAt),
                    count: summary.sampleCount,
                    quality: .inferred,
                    note: "Road surface evidence describes ride comfort and is not a vehicle fault signal."
                )],
                generatedAt: now,
                expiresAt: roadExpiry,
                isActionable: false
            )
        )
    }

    private static func appendConfirmedSemanticInsights(
        twin: PTVehicleTwinSnapshot,
        now: Date,
        insights: inout [PTVehicleIntelligenceInsight],
        suppressed: inout [String]
    ) {
        guard let abs = twin.absState else {
            suppressed.append("semantic.abs.no-value")
            return
        }
        guard abs.source == .xp400BLE, abs.freshness == .fresh, !abs.isSynthetic else {
            if abs.value == .warning {
                suppressed.append("semantic.abs-warning.unconfirmed")
            }
            return
        }
        guard abs.value == .warning else { return }
        insights.append(
            PTVehicleIntelligenceInsight(
                id: "semantic.abs-warning",
                kind: .absWarning,
                titleKey: "vehicle_intelligence_abs_warning",
                severity: .attention,
                sampleCount: 1,
                evidence: [evidence(
                    source: .confirmedSemanticState,
                    dates: [abs.capturedAt],
                    count: 1,
                    quality: .confirmed,
                    note: "Fresh, non-synthetic ABS state from the confirmed XP400 BLE semantic projection."
                )],
                generatedAt: now,
                isActionable: false
            )
        )
    }

    private static func appendMaintenanceInsight(
        health: [PTVehicleHealthPoint],
        profile: PTMotorcycleProfile?,
        now: Date,
        insights: inout [PTVehicleIntelligenceInsight],
        suppressed: inout [String]
    ) -> Double? {
        let remaining: Double?
        if let dashboardDistance = profile?.dashboardMaintenanceDistanceKm {
            remaining = Double(dashboardDistance)
        } else if let profile {
            remaining = profile.maintenanceRecords
                .compactMap { record in
                    record.nextDueMileageKm.map { $0 - profile.odometerKm }
                }
                .min()
        } else {
            remaining = health.reversed().compactMap(\.maintenanceDistanceKm).first
        }
        guard let remaining, remaining.isFinite else {
            suppressed.append("maintenance.no-distance")
            return nil
        }
        let warning = profile?.maintenanceWarningDistanceKm ?? 500
        guard remaining <= warning else { return remaining }
        let date = profile?.updatedAt ?? health.last?.capturedAt ?? now
        insights.append(
            PTVehicleIntelligenceInsight(
                id: remaining <= 0 ? "maintenance.due" : "maintenance.due-soon",
                kind: .maintenance,
                titleKey: "garage_maintenance",
                severity: remaining <= 0 ? .attention : .observe,
                primaryValue: remaining,
                sampleCount: 1,
                evidence: [evidence(
                    source: .maintenance,
                    dates: [date],
                    count: 1,
                    quality: .observed,
                    note: "Maintenance distance comes from the selected vehicle garage record."
                )],
                generatedAt: now,
                isActionable: false
            )
        )
        return remaining
    }

    private static func deduplicated(
        _ insights: [PTVehicleIntelligenceInsight],
        now: Date
    ) -> [PTVehicleIntelligenceInsight] {
        var byID: [String: PTVehicleIntelligenceInsight] = [:]
        for insight in insights {
            if let expiresAt = insight.expiresAt, expiresAt <= now { continue }
            guard insight.evidence.contains(where: { $0.quality != .syntheticExcluded && $0.sampleCount > 0 }) else { continue }
            if let existing = byID[insight.id], existing.severity.rawValue > insight.severity.rawValue { continue }
            byID[insight.id] = insight
        }
        return byID.values.sorted {
            if $0.severity.rawValue != $1.severity.rawValue {
                return $0.severity.rawValue > $1.severity.rawValue
            }
            return $0.generatedAt > $1.generatedAt
        }
    }

    private static func evidence(
        source: PTVehicleIntelligenceEvidenceSource,
        dates: [Date],
        count: Int,
        quality: PTVehicleIntelligenceEvidenceQuality,
        note: String
    ) -> PTVehicleIntelligenceEvidence {
        let fallback = dates.first ?? .distantPast
        return PTVehicleIntelligenceEvidence(
            source: source,
            windowStart: dates.min() ?? fallback,
            windowEnd: dates.max() ?? fallback,
            sampleCount: count,
            quality: quality,
            note: note
        )
    }
}

nonisolated enum PTVehicleIntelligenceNotificationPolicy {
    static func eligibleInsights(from summary: PTVehicleIntelligenceSummary) -> [PTVehicleIntelligenceInsight] {
        summary.insights.filter { insight in
            guard insight.isActionable, !insight.isSynthetic else { return false }
            guard insight.kind != .maintenance else { return false }
            return insight.evidence.contains { $0.quality.mayNotify && $0.sampleCount > 0 }
        }
    }
}

// EN: The repository debounces only derived analysis; it never changes polling, pairing, or YMOBD sequencing.
// ES: El repositorio solo agrupa el análisis derivado; nunca cambia el sondeo, el emparejamiento ni la secuencia YMOBD.
// 中文：仓库只对派生分析做防抖，不改变轮询、配对或 YMOBD 时序。
@MainActor
final class PTVehicleIntelligenceRepository: NSObject {
    static let shared = PTVehicleIntelligenceRepository()
    static let didChange = Notification.Name("PTVehicleIntelligenceRepository.didChange")

    private(set) var lastSummary: PTVehicleIntelligenceSummary?
    // Bounded derived caches. A history revision invalidates all ride projections;
    // ordinary source changes invalidate summaries, not the expensive ride projection.
    private var summaries: [UUID: PTVehicleIntelligenceSummary] = [:]
    private var rideProjections: [UUID: PTRideDNAIntelligenceProjection] = [:]
    private var historyRevision: UInt64?
    private let cacheLimit = 8
    private var recomputeTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private var analysisTaskVehicleID: UUID?
    private var analysisTaskGeneration: UInt64?
    private var pendingAnalysisVehicleID: UUID?
    private var analysisGeneration: UInt64 = 0
    private var pendingSummaryCompletions: [UUID: [UUID: SummaryCompletion]] = [:]
    private let repositorySummaryRequestOwner = UUID()
    private var didStart = false
    private var lastNotificationSignature = ""
    private var lastPublishedSummary: PTVehicleIntelligenceSummary?

    typealias SummaryCompletion = @MainActor (PTVehicleIntelligenceSummary?) -> Void

    private override init() {
        super.init()
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        PTVehicleHealthRepository.shared.start()
        PTRoadSurfaceRepository.shared.start()
        let names: [Notification.Name] = [
            PTVehicleHealthRepository.didChange,
            PTRoadSurfaceRepository.didChange,
            PTMotorcycleGarageStore.didChangeNotification,
            MotorcycleTripReportGenerated,
            MotorcycleTripHistoryLoaded,
            PTBuild68DiagnosticCoordinator.didChange
        ]
        for name in names {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(sourceDidChange),
                name: name,
                object: nil
            )
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(telemetryDidChange),
            name: PTVehicleConnectivityCoordinator.telemetryDidChange, object: nil
        )
        scheduleRecompute()
    }

    // EN: Synchronous compatibility reads are cache-only; misses are analyzed asynchronously.
    // ES: Las lecturas síncronas solo consultan la caché; los fallos se analizan de forma asíncrona.
    // 中文：同步兼容接口只读缓存；未命中时转为异步分析。
    func summary(for vehicleID: UUID) -> PTVehicleIntelligenceSummary? {
        if let cached = cachedSummary(for: vehicleID) {
            lastSummary = cached
            return cached
        }
        enqueueAnalysis(for: vehicleID)
        return nil
    }

    func cachedSummary(for vehicleID: UUID) -> PTVehicleIntelligenceSummary? {
        if !didStart {
            start()
        }
        invalidateRideCacheIfNeeded()
        return cachedSummary(for: vehicleID, now: Date())
    }

    func requestSummary(
        for vehicleID: UUID,
        owner: UUID,
        completion: @escaping SummaryCompletion
    ) {
        if !didStart {
            start()
        }
        invalidateRideCacheIfNeeded()
        if let cached = cachedSummary(for: vehicleID, now: Date()) {
            completion(cached)
            return
        }
        pendingSummaryCompletions[vehicleID, default: [:]][owner] = completion
        enqueueAnalysis(for: vehicleID)
    }

    @objc private func sourceDidChange() {
        analysisGeneration &+= 1
        summaries.removeAll(keepingCapacity: true)
        scheduleRecompute()
    }

    @objc private func telemetryDidChange() {
        // Invalidate only derived work. Raw telemetry and safety delivery remain immediate.
        analysisGeneration &+= 1
        scheduleRecompute()
    }

    private func scheduleRecompute() {
        // A trailing debounce was perpetually cancelled by continuous telemetry.
        // One pending delivery uses the latest available state at execution time.
        guard recomputeTask == nil else { return }
        recomputeTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.recomputeTask = nil
            self.recomputeCurrent()
        }
    }

    private func recomputeCurrent() {
        cancelSummaryRequest(owner: repositorySummaryRequestOwner)
        guard let vehicleID = currentVehicleID else {
            analysisGeneration &+= 1
            lastSummary = nil
            lastPublishedSummary = nil
            return
        }
        requestSummary(for: vehicleID, owner: repositorySummaryRequestOwner) { [weak self] summary in
            guard let self, let summary else { return }
            self.publishCurrent(summary, vehicleID: vehicleID)
        }
    }

    private var currentVehicleID: UUID? {
        PTVehicleConnectivityCoordinator.shared.dashboardGarageVehicleID
            ?? PTMotorcycleGarageStore.shared.selectedVehicleID
    }

    private func publishCurrent(_ summary: PTVehicleIntelligenceSummary, vehicleID: UUID) {
        guard currentVehicleID == vehicleID else { return }
        lastSummary = summary
        guard lastPublishedSummary != summary else { return }
        lastPublishedSummary = summary
        scheduleNotifications(for: summary)
        NotificationCenter.default.post(
            name: Self.didChange,
            object: self,
            userInfo: ["vehicleID": vehicleID]
        )
    }

    private func cachedSummary(
        for vehicleID: UUID,
        now: Date
    ) -> PTVehicleIntelligenceSummary? {
        let twin = twinForVehicle(vehicleID, now: now)
        let hasConfirmedABSWarning = twin.absState.map {
            $0.value == .warning && $0.source == .xp400BLE && $0.freshness == .fresh && !$0.isSynthetic
        } ?? false
        guard let cached = summaries[vehicleID],
              now >= cached.generatedAt,
              now.timeIntervalSince(cached.generatedAt) < 1,
              cached.insights.contains(where: { $0.kind == .absWarning }) == hasConfirmedABSWarning,
              !cached.insights.contains(where: { $0.expiresAt.map { $0 <= now } == true }) else {
            return nil
        }
        return cached
    }

    private func enqueueAnalysis(for vehicleID: UUID) {
        if analysisTask != nil {
            guard analysisTaskVehicleID != vehicleID || analysisTaskGeneration != analysisGeneration else {
                return
            }
            pendingAnalysisVehicleID = vehicleID
            return
        }
        pendingAnalysisVehicleID = vehicleID
        beginPendingAnalysis()
    }

    private func beginPendingAnalysis() {
        guard analysisTask == nil, let vehicleID = pendingAnalysisVehicleID else { return }
        pendingAnalysisVehicleID = nil
        invalidateRideCacheIfNeeded()
        let now = Date()
        if let cached = cachedSummary(for: vehicleID, now: now) {
            lastSummary = cached
            deliver(cached, for: vehicleID)
            if currentVehicleID == vehicleID {
                publishCurrent(cached, vehicleID: vehicleID)
            }
            beginPendingAnalysis()
            return
        }

        let generation = analysisGeneration
        let snapshotHistoryRevision = historyRevision
        let twin = twinForVehicle(vehicleID, now: now)
        let reports = Array(PTTripManager.shared.historyReports(vehicleID: vehicleID).prefix(48))
        let latestReport = reports.sorted(by: { $0.endTime < $1.endTime }).last
        let cachedProjection: PTRideDNAIntelligenceProjection?
        if let latestReport,
           latestReport.endTime.addingTimeInterval(24 * 60 * 60) > now,
           let cached = rideProjections[vehicleID],
           cached.reportID == latestReport.id,
           cached.vehicleID == latestReport.vehicleID {
            cachedProjection = cached
        } else {
            cachedProjection = nil
        }
        let input = PTVehicleIntelligenceInput(
            vehicleID: vehicleID,
            healthPoints: PTVehicleHealthRepository.shared.points(for: vehicleID),
            roadSegments: PTRoadSurfaceRepository.shared.segments(for: vehicleID),
            tripReports: reports,
            profile: PTMotorcycleGarageStore.shared.vehicle(id: vehicleID),
            twin: twin,
            now: now
        )

        analysisTaskVehicleID = vehicleID
        analysisTaskGeneration = generation
        analysisTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) {
                let projection: PTRideDNAIntelligenceProjection?
                if let latestReport,
                   latestReport.endTime.addingTimeInterval(24 * 60 * 60) > now {
                    projection = cachedProjection
                        ?? PTRideDNABuilder.intelligenceProjection(report: latestReport)
                } else {
                    projection = nil
                }
                let summary = PTVehicleIntelligenceAnalyzer.make(
                    input: input,
                    rideProjection: projection
                )
                return (
                    summary: summary,
                    rideProjection: projection,
                    rideReportID: projection == nil ? nil : latestReport?.id
                )
            }.value

            guard let self else { return }
            self.analysisTask = nil
            self.analysisTaskVehicleID = nil
            self.analysisTaskGeneration = nil
            self.invalidateRideCacheIfNeeded()
            guard self.analysisGeneration == generation,
                  self.historyRevision == snapshotHistoryRevision else {
                self.beginPendingAnalysis()
                return
            }

            if let reportID = result.rideReportID, let projection = result.rideProjection {
                self.store(projection, for: vehicleID, reportID: reportID)
            }
            self.store(result.summary)
            self.deliver(result.summary, for: vehicleID)
            self.publishCurrent(result.summary, vehicleID: vehicleID)
            self.beginPendingAnalysis()
        }
    }

    func cancelSummaryRequest(owner: UUID) {
        for vehicleID in Array(pendingSummaryCompletions.keys) {
            pendingSummaryCompletions[vehicleID]?.removeValue(forKey: owner)
            if pendingSummaryCompletions[vehicleID]?.isEmpty == true {
                pendingSummaryCompletions.removeValue(forKey: vehicleID)
            }
        }
    }

    private func deliver(_ summary: PTVehicleIntelligenceSummary, for vehicleID: UUID) {
        let completions = pendingSummaryCompletions.removeValue(forKey: vehicleID) ?? [:]
        completions.values.forEach { $0(summary) }
    }

    private func invalidateRideCacheIfNeeded() {
        let revision = PTTripManager.shared.tripHistoryRevision
        guard historyRevision != revision else { return }
        historyRevision = revision
        analysisGeneration &+= 1
        summaries.removeAll(keepingCapacity: true)
        rideProjections.removeAll(keepingCapacity: true)
    }

    private func store(_ summary: PTVehicleIntelligenceSummary) {
        if summaries[summary.vehicleID] == nil, summaries.count >= cacheLimit {
            if let oldest = summaries.min(by: { $0.value.generatedAt < $1.value.generatedAt })?.key {
                summaries.removeValue(forKey: oldest)
            }
        }
        summaries[summary.vehicleID] = summary
        lastSummary = summary
    }

    private func store(
        _ projection: PTRideDNAIntelligenceProjection,
        for vehicleID: UUID,
        reportID: String
    ) {
        if rideProjections[vehicleID] == nil, rideProjections.count >= cacheLimit {
            rideProjections.removeAll(keepingCapacity: true)
        }
        guard projection.reportID == reportID else { return }
        rideProjections[vehicleID] = projection
    }

    private func twinForVehicle(_ vehicleID: UUID, now: Date) -> PTVehicleTwinSnapshot {
        // A selected historical vehicle must not inherit a different connected
        // vehicle's current ABS evidence. The live mapper itself is unchanged.
        return currentVehicleID == vehicleID ? PTVehicleTwinStateMapper.makeCurrent(now: now) : .empty
    }

    private func scheduleNotifications(for summary: PTVehicleIntelligenceSummary) {
        let eligible = PTVehicleIntelligenceNotificationPolicy.eligibleInsights(from: summary)
        let signature = [summary.vehicleID.uuidString]
            + eligible.map { "\($0.id):\($0.severity.rawValue):\($0.primaryValue ?? 0)" }
        let notificationSignature = signature.joined(separator: "|")
        guard notificationSignature != lastNotificationSignature else { return }
        lastNotificationSignature = notificationSignature

        for insight in eligible {
            let title: String
            let body: String
            switch insight.kind {
            case .batteryTrend, .batteryLow:
                title = "⚠️" + PTDashboardConfig.languageFunc(text: "batt_warning_title")
                body = PTDashboardConfig.language(key: "batt_warning_msg", insight.primaryValue ?? 0)
            case .confirmedDTC, .pendingDTC:
                title = PTDashboardConfig.languageFunc(text: "obd_diagnostic_notification_title")
                body = PTDashboardConfig.languageFunc(text: "obd_diagnostic_notification_body")
            default:
                continue
            }
            PTNotificationCenter.schedule(
                PTNotificationRequest(
                    kind: .diagnostic,
                    title: title,
                    body: body,
                    identifier: "pt.notification.intelligence.\(summary.vehicleID.uuidString).\(insight.id)",
                    deduplicationKey: "vehicle-intelligence-\(summary.vehicleID.uuidString)-\(insight.id)",
                    cooldown: 24 * 60 * 60,
                    categoryIdentifier: PTNotificationCenter.diagnosticCategoryIdentifier,
                    userInfo: [
                        "pt_notification_kind": PTAppNotificationKind.diagnostic.rawValue,
                        "pt_vehicle_id": summary.vehicleID.uuidString,
                        "pt_insight_id": insight.id
                    ]
                )
            )
        }
    }
}
