//
//  PTPerformanceMonitor.swift
//  CrazyDashboard
//
//  EN: Small native diagnostics bridge for measuring the app without collecting vehicle content.
//  ES: Puente pequeño y nativo para medir la app sin recopilar contenido del vehículo.
//  中文：使用系统能力进行轻量性能诊断，不收集车辆内容。
//

import Foundation
import MetricKit
import os.log
import os.signpost
import PToolsLogging
import PToolsObservabilityCore

// EN: MetricKit reports aggregate health data; it is never used as a vehicle telemetry source.
// ES: MetricKit informa datos de salud agregados; nunca se usa como fuente de telemetría del vehículo.
// 中文：MetricKit 只报告聚合健康数据，绝不作为车辆遥测来源。
public final class PTPerformanceMonitor: NSObject, MXMetricManagerSubscriber {
    public static let shared = PTPerformanceMonitor()

    private let log = OSLog(subsystem: "com.cxl.xp400", category: "Performance")
    @MainActor private var isRegistered = false

    private override init() {
        super.init()
    }

    // Registration is an app lifecycle operation. Serialize the state and
    // the actual system call together, not just the Bool before the call.
    @MainActor
    public func start() {
        guard !isRegistered else { return }
        isRegistered = true
        MXMetricManager.shared.add(self)
    }

    @MainActor
    public func stop() {
        guard isRegistered else { return }
        isRegistered = false
        MXMetricManager.shared.remove(self)
    }

    public func begin(_ name: StaticString) -> OSSignpostID {
        let identifier = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: name, signpostID: identifier)
        return identifier
    }

    public func end(_ name: StaticString, identifier: OSSignpostID) {
        os_signpost(.end, log: log, name: name, signpostID: identifier)
    }

    public func didReceive(_ payloads: [MXMetricPayload]) {
        PTLogger.debug("metrickit.metrics.received", category: .performance,
                       metadata: ["count": String(payloads.count)])
    }

    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        PTLogger.debug("metrickit.diagnostics.received", category: .performance,
                       metadata: ["count": String(payloads.count)])
    }
}

// Local, explicitly enabled measurements for ordinary app business work.
// No vehicle content, arbitrary labels, request URLs, persistent storage or
// sinks. Existing MetricKit and signposts remain independent of this switch.
@MainActor
final class PTOrdinaryPerformanceMetrics {
    static let shared = PTOrdinaryPerformanceMetrics()

    enum Operation: String, CaseIterable {
        case startup, announcementList, updateManifest, garageImport, ridePhotoImport
        case offlineReplayPreparation, tripListPreparation
        case suggestionList, feedbackList
    }

    struct Token {
        fileprivate let operation: Operation
        fileprivate let start: TimeInterval
        fileprivate let generation: UInt64
        fileprivate let id: UUID
    }

    private(set) var enabled = PTLocalAppFlags.localPerformanceMetrics.isEnabled()
    private var generation: UInt64 = 0
    private var counts: [Operation: UInt64] = [:]
    private var samples: [Operation: [PTObservabilityRecord]] = [:]
    private var breadcrumbs: [PTObservabilityBreadcrumb] = []
    // Bound open measurement ownership as well as completed samples.
    private var activeTokens = Set<UUID>()
    private let maximumActiveTokens = 128

    private init() {}

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        PTLocalAppFlags.localPerformanceMetrics.set(enabled)
        reset()
        if enabled { breadcrumbs = [.init(message: "recording.enabled", category: "ordinary.performance")] }
    }

    func reset() {
        generation &+= 1
        counts.removeAll()
        activeTokens.removeAll()
        samples.removeAll()
        breadcrumbs.removeAll()
        if enabled { breadcrumbs.append(.init(message: "samples.reset", category: "ordinary.performance")) }
    }

    func begin(_ operation: Operation) -> Token? {
        guard enabled else { return nil }
        let count = counts[operation, default: 0]
        counts[operation] = count &+ 1
        // Sample frequently repeated list renders one in four; record the
        // low-frequency startup and explicit user IO actions individually.
        switch operation {
        case .announcementList, .suggestionList, .feedbackList:
            guard count % 4 == 0 else { return nil }
        default: break
        }
        guard activeTokens.count < maximumActiveTokens else { return nil }
        let id = UUID()
        activeTokens.insert(id)
        return Token(operation: operation, start: ProcessInfo.processInfo.systemUptime, generation: generation, id: id)
    }

    func end(_ token: Token?) {
        guard enabled, let token, token.generation == generation,
              activeTokens.remove(token.id) != nil else { return }
        let milliseconds = (ProcessInfo.processInfo.systemUptime - token.start) * 1000
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        let record: PTObservabilityRecord
        switch token.operation {
        case .announcementList, .suggestionList, .feedbackList, .tripListPreparation:
            record = .metric(PTObservabilityMetric(name: token.operation.rawValue, value: milliseconds, unit: "ms"))
        default:
            record = .span(PTObservabilitySpan(name: token.operation.rawValue, duration: milliseconds / 1000))
        }
        var recent = samples[token.operation, default: []]
        if recent.count >= 64 { recent.removeFirst() }
        recent.append(record)
        samples[token.operation] = recent
    }

    nonisolated struct Summary: Sendable {
        let operation: String
        let sampleCount: Int
        let meanMilliseconds: Double
        let medianMilliseconds: Double
        let p95Milliseconds: Double
        let maximumMilliseconds: Double
    }

    // Use nearest-rank P95 and the conventional median of the observed
    // sample window. Never mix operations or include invalid durations.
    nonisolated static func summarize(operation: String, milliseconds: [Double]) -> Summary? {
        let sorted = milliseconds.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2)
            ? sorted[middle - 1] / 2 + sorted[middle] / 2 : sorted[middle]
        let p95Index = max(0, Int(ceil(Double(sorted.count) * 0.95)) - 1)
        let mean = sorted.reduce(0.0) { $0 + $1 / Double(sorted.count) }
        return Summary(operation: operation, sampleCount: sorted.count,
                       meanMilliseconds: mean, medianMilliseconds: median,
                       p95Milliseconds: sorted[p95Index],
                       maximumMilliseconds: sorted[sorted.count - 1])
    }

    func summaries() -> [Summary] {
        Operation.allCases.compactMap { operation in
            guard let values = samples[operation] else { return nil }
            return Self.summarize(operation: operation.rawValue, milliseconds: values.compactMap(Self.milliseconds))
        }
    }

    nonisolated private static func milliseconds(_ record: PTObservabilityRecord) -> Double? {
        switch record {
        case .metric(let metric): return metric.unit == "ms" ? metric.value : nil
        case .span(let span): return span.duration * 1000
        default: return nil
        }
    }

    func localBreadcrumbs() -> [String] {
        breadcrumbs.map(\.message)
    }

    // Bounded value snapshot for developer inspection; no external sink.
    func snapshot() -> [String: [Double]] {
        Dictionary(uniqueKeysWithValues: samples.map { ($0.key.rawValue, $0.value.compactMap(Self.milliseconds)) })
    }
}
