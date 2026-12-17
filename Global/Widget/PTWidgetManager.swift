//
//  PTWidgetManager.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 30/7/2026.
//

import Foundation
import PToolsLogging
import WidgetKit
import PooTools

@objcMembers
public class PTWidgetDataManager: NSObject {
    public static let shared = PTWidgetDataManager()
    private let appGroupID = PTWidgetDataKeys.appGroupID
    private let iCloudFileName = "PTWidgetDataSnapshot.json"
    private var lastAcceptedStatus: PTWidgetSharedStatus?
    private var lastAcceptedAt: ContinuousClock.Instant?
    private var cloudRevision: Int64 = 0
    private var pendingCloudStatus: PTWidgetSharedStatus?
    private var cloudTask: Task<Void, Never>?
    private var cloudRetryTask: Task<Void, Never>?
    private var cloudGeneration: UInt64 = 0
    private(set) var lastLocalSnapshotError: String?
    private(set) var lastCloudSnapshotError: String?
    
    private var sharedDefaults: UserDefaults? {
        guard CDCapabilityPolicy.isAvailable(.appGroups),
              CDCapabilityPolicy.isAvailable(.widget) else { return nil }
        return UserDefaults(suiteName: appGroupID)
    }
    
    private override init() { super.init() }
    
    /// 更新并同步数据给小组件 (新增了 address 参数)
    public func updateWidgetData(fuelLevel: Int, tripKm: Double, isConnected: Bool, parkedLat: Double, parkedLon: Double, address: String) {
        guard let defaults = sharedDefaults else { return }
        let updateDate = Date()

        let status = PTWidgetSharedStatus(
            fuelLevel: fuelLevel,
            tripKm: tripKm,
            isConnected: isConnected,
            parkedLat: parkedLat,
            parkedLon: parkedLon,
            address: address,
            lastUpdateTime: updateDate,
            // EN: Persist the app-owned identifier so Traditional Chinese is not replaced by a resolver fallback.
            // ES: Persiste el identificador elegido por la app para que el chino tradicional no sea reemplazado por un fallback.
            // 中文：保存 App 自己维护的语言标识，避免繁体中文被第三方解析器回退成其他语言。
            languageIdentifier: PTDashboardConfig.selectedLanguageIdentifier
        )
        let now = ContinuousClock.now
        // Collapse only identical bursts. Periodic real telemetry refreshes still advance freshness.
        if let lastAcceptedStatus, let lastAcceptedAt,
           lastAcceptedStatus.hasSameContent(as: status),
           lastAcceptedAt.duration(to: now) < .seconds(2) { return }
        self.lastAcceptedStatus = status
        self.lastAcceptedAt = now
        status.write(to: defaults)
        PTWatchConnectivityManager.shared.update(status: status)
        WidgetCenter.shared.reloadTimelines(ofKind: "XP400Widget")
        enqueueCloud(status)
    }

    private func enqueueCloud(_ status: PTWidgetSharedStatus) {
        guard CDCapabilityPolicy.isAvailable(.iCloudDocuments) else { return }
        cloudGeneration &+= 1
        cloudRetryTask?.cancel()
        cloudRetryTask = nil
        pendingCloudStatus = status
        guard cloudTask == nil else { return }
        cloudTask = Task { @MainActor [weak self] in
            await self?.drainCloudQueue()
        }
    }

    private func drainCloudQueue() async {
        defer { cloudTask = nil }
        guard CDCapabilityPolicy.isAvailable(.iCloudDocuments) else {
            pendingCloudStatus = nil
            return
        }
        while let status = pendingCloudStatus {
            pendingCloudStatus = nil
            cloudRevision = max(cloudRevision + 1, Int64(Date().timeIntervalSince1970 * 1_000))
            let revision = cloudRevision
            let generation = cloudGeneration
            let fileName = iCloudFileName
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(status)
                let result = try await PTDataPersistenceActor.shared.writeData(
                    data, fileName: fileName, revision: revision, syncToICloud: true
                )
                guard cloudGeneration == generation, !result.didSkipStaleWrite else { continue }
                lastLocalSnapshotError = nil
                lastCloudSnapshotError = result.cloudErrorDescription
                if result.cloudErrorDescription != nil {
                    PTLogger.warning("widget.snapshot.cloud_sync.failed", category: .general)
                    scheduleCloudRetry(generation: generation, revision: revision)
                }
            } catch {
                guard cloudGeneration == generation else { continue }
                lastLocalSnapshotError = error.localizedDescription
                lastCloudSnapshotError = nil
                PTLogger.error("widget.snapshot.local_write.failed", category: .general)
            }
        }
    }

    // Retry only the committed current revision, once, without re-writing the
    // local snapshot or delaying a newly queued publication.
    private func scheduleCloudRetry(generation: UInt64, revision: Int64) {
        guard CDCapabilityPolicy.isAvailable(.iCloudDocuments) else { return }
        cloudRetryTask?.cancel()
        cloudRetryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, let self,
                      Self.canRetryCloud(generation: generation, currentGeneration: self.cloudGeneration,
                                         revision: revision, currentRevision: self.cloudRevision),
                      self.pendingCloudStatus == nil else { return }
                let result = try await PTDataPersistenceActor.shared.retryCloudWrite(
                    fileName: self.iCloudFileName, revision: revision
                )
                guard !Task.isCancelled,
                      Self.canRetryCloud(generation: generation, currentGeneration: self.cloudGeneration,
                                         revision: revision, currentRevision: self.cloudRevision) else { return }
                self.cloudRetryTask = nil
                guard !result.didSkipStaleWrite else { return }
                self.lastCloudSnapshotError = result.cloudErrorDescription
            } catch {
                guard !Task.isCancelled, let self,
                      Self.canRetryCloud(generation: generation, currentGeneration: self.cloudGeneration,
                                         revision: revision, currentRevision: self.cloudRevision) else { return }
                self.cloudRetryTask = nil
                self.lastCloudSnapshotError = error.localizedDescription
            }
        }
    }

    @nonobjc
    nonisolated static func canRetryCloud(generation: UInt64, currentGeneration: UInt64,
                                        revision: Int64, currentRevision: Int64) -> Bool {
        generation == currentGeneration && revision == currentRevision
    }

    // EN: Propagate a language-only change without pretending that vehicle telemetry was refreshed.
    // ES: Propaga un cambio de idioma sin fingir que se ha actualizado la telemetría del vehículo.
    // 中文：只同步语言变化，不把它伪装成车辆遥测数据刷新。
    public func updateLanguageIdentifier(_ languageIdentifier: String) {
        guard let defaults = sharedDefaults else { return }
        let current = PTWidgetSharedStatus.read(from: defaults)
        guard current.languageIdentifier != languageIdentifier else { return }
        let status = PTWidgetSharedStatus(
            fuelLevel: current.fuelLevel,
            tripKm: current.tripKm,
            isConnected: current.isConnected,
            parkedLat: current.parkedLat,
            parkedLon: current.parkedLon,
            address: current.address,
            lastUpdateTime: current.lastUpdateTime,
            languageIdentifier: languageIdentifier
        )
        status.write(to: defaults)
        // Do not create a new cloud publication on a language-only event. If a
        // normal publication is queued, keep its original vehicle timestamp.
        if let pending = pendingCloudStatus, pending.lastUpdateTime == status.lastUpdateTime {
            pendingCloudStatus = status
        }
        lastAcceptedStatus = status
        PTWatchConnectivityManager.shared.update(status: status)
        WidgetCenter.shared.reloadTimelines(ofKind: "XP400Widget")
    }
}
