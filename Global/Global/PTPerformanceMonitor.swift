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

// EN: MetricKit reports aggregate health data; it is never used as a vehicle telemetry source.
// ES: MetricKit informa datos de salud agregados; nunca se usa como fuente de telemetría del vehículo.
// 中文：MetricKit 只报告聚合健康数据，绝不作为车辆遥测来源。
public final class PTPerformanceMonitor: NSObject, MXMetricManagerSubscriber {
    public static let shared = PTPerformanceMonitor()

    private let log = OSLog(subsystem: "com.cxl.xp400", category: "Performance")
    private let stateLock = NSLock()
    private var isRegistered = false

    private override init() {
        super.init()
    }

    public func start() {
        stateLock.lock()
        guard !isRegistered else {
            stateLock.unlock()
            return
        }
        isRegistered = true
        stateLock.unlock()
        MXMetricManager.shared.add(self)
    }

    public func stop() {
        stateLock.lock()
        guard isRegistered else {
            stateLock.unlock()
            return
        }
        isRegistered = false
        stateLock.unlock()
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
        case offlineReplayPreparation
    }

    struct Token {
        fileprivate let operation: Operation
        fileprivate let start: TimeInterval
        fileprivate let generation: UInt64
    }

    private(set) var enabled = PTLocalAppFlags.localPerformanceMetrics.isEnabled()
    private var generation: UInt64 = 0
    private var counts: [Operation: UInt64] = [:]
    private var samples: [Operation: [Double]] = [:]

    private init() {}

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        PTLocalAppFlags.localPerformanceMetrics.set(enabled)
        generation &+= 1
        counts.removeAll()
        samples.removeAll()
    }

    func begin(_ operation: Operation) -> Token? {
        guard enabled else { return nil }
        let count = counts[operation, default: 0]
        counts[operation] = count &+ 1
        // Sample frequently repeated list renders one in four; record the
        // low-frequency startup and explicit user IO actions individually.
        guard operation != .announcementList || count % 4 == 0 else { return nil }
        return Token(operation: operation, start: ProcessInfo.processInfo.systemUptime, generation: generation)
    }

    func end(_ token: Token?) {
        guard enabled, let token, token.generation == generation else { return }
        let milliseconds = (ProcessInfo.processInfo.systemUptime - token.start) * 1000
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        var recent = samples[token.operation, default: []]
        if recent.count >= 64 { recent.removeFirst() }
        recent.append(milliseconds)
        samples[token.operation] = recent
    }

    // Bounded value snapshot for developer inspection; no external sink.
    func snapshot() -> [String: [Double]] {
        Dictionary(uniqueKeysWithValues: samples.map { ($0.key.rawValue, $0.value) })
    }
}
