//
//  PTWatchConnectivityManager.swift
//  CrazyDashboard
//

import Foundation
@preconcurrency import WatchConnectivity
import os

@objcMembers
@MainActor
public final class PTWatchConnectivityManager: NSObject, WCSessionDelegate {
    public static let shared = PTWatchConnectivityManager()

    private let session = WCSession.default
    private var latestContext: [String: Any]
    private var pendingContext: [String: Any]?
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0
    private let logger = Logger(subsystem: "com.cxl.xp400", category: "WatchConnectivity")

    private override init() {
        latestContext = CDCapabilityPolicy.isAvailable(.watchConnectivity)
            ? session.applicationContext
            : [:]
        super.init()
        guard CDCapabilityPolicy.isAvailable(.watchConnectivity),
              WCSession.isSupported() else { return }
        session.delegate = self
        session.activate()
    }

    public func update(status: PTWidgetSharedStatus) {
        mergeAndSend(status.applicationContext, removingKeys: status.languageIdentifier == nil ? [PTWidgetDataKeys.languageIdentifier] : [])
    }

    // EN: Publish the same read-only readiness result shown by Ride Center.
    // ES: Publica el mismo resultado de preparación de solo lectura que muestra Ride Center.
    // 中文：发送与 Ride Center 相同的只读出发准备度结果。
    public func update(readiness: PTRideReadinessReport) {
        let watchReadiness = PTWatchReadinessStatus(
            state: PTWatchReadinessState(rawValue: readiness.state.rawValue) ?? .unavailable,
            vehicleName: readiness.vehicleName,
            issues: readiness.issues.compactMap {
                PTWatchReadinessIssue(rawValue: $0.rawValue)
            },
            updatedAt: readiness.checkedAt
        )
        mergeAndSend(watchReadiness.applicationContext)
    }

    // EN: Roadbook progress shares the same latest-state channel as vehicle status.
    // ES: El progreso del Roadbook comparte el mismo canal de último estado que el estado del vehículo.
    // 中文：Roadbook 进度与车辆状态共用同一个最新状态通道。
    public func update(roadbookSnapshot snapshot: PTRoadbookNavigationSnapshot) {
        guard let roadbookID = snapshot.roadbookID else {
            update(navigation: .placeholder)
            return
        }

        let totalSteps = max(snapshot.waypointCount, 0)
        let currentStep = totalSteps == 0
            ? 0
            : min(max(snapshot.currentWaypointIndex + 1, 1), totalSteps)
        let navigation = PTWatchRideAssistantState(
            source: .roadbook,
            status: Self.watchStatus(for: snapshot.state),
            routeName: snapshot.roadbookName ?? "",
            instruction: snapshot.targetInstruction ?? "",
            maneuver: PTWatchNavigationManeuver(dashboardCode: snapshot.targetManeuverCode ?? 0),
            maneuverIdentifier: "roadbook:\(roadbookID.uuidString):\(snapshot.currentWaypointIndex)",
            distanceToManeuverMeters: snapshot.distanceToTargetMeters,
            distanceToDestinationMeters: snapshot.distanceToDestinationMeters,
            currentStep: currentStep,
            totalSteps: totalSteps,
            updatedAt: snapshot.updatedAt
        )
        update(navigation: navigation)
    }

    // EN: Normal AMap navigation is projected into the same read-only Watch model without exposing BLE.
    // ES: La navegación normal de AMap se proyecta al mismo modelo de solo lectura del Watch sin exponer BLE.
    // 中文：普通高德导航投影到同一个 Watch 只读模型，不向 Watch 暴露 BLE。
    public func updateTurnByTurnNavigation(
        routeName: String,
        instruction: String,
        maneuverCode: UInt8,
        distanceToManeuverMeters: Double,
        distanceToDestinationMeters: Double,
        maneuverIdentifier: String? = nil
    ) {
        let fallbackIdentifier = "turn-by-turn:\(routeName)|\(instruction)|\(maneuverCode)"
        let navigation = PTWatchRideAssistantState(
            source: .turnByTurn,
            status: .active,
            routeName: routeName,
            instruction: instruction,
            maneuver: PTWatchNavigationManeuver(dashboardCode: maneuverCode),
            maneuverIdentifier: maneuverIdentifier ?? fallbackIdentifier,
            distanceToManeuverMeters: distanceToManeuverMeters,
            distanceToDestinationMeters: distanceToDestinationMeters,
            currentStep: 0,
            totalSteps: 0
        )
        update(navigation: navigation)
    }

    // EN: Ending either navigation mode removes stale prompts while preserving the last parking state.
    // ES: Terminar cualquier modo de navegación elimina avisos obsoletos y conserva el último estacionamiento.
    // 中文：结束任一导航模式时清除过期提示，但保留最近停车状态。
    public func clearNavigation() {
        update(navigation: .placeholder)
    }

    private func update(navigation: PTWatchRideAssistantState) {
        mergeAndSend(navigation.applicationContext)
    }

    private func mergeAndSend(_ values: [String: Any], removingKeys: [String] = []) {
        guard CDCapabilityPolicy.isAvailable(.watchConnectivity) else { return }
        var merged = latestContext
        merged.merge(values) { _, newValue in newValue }
        for key in removingKeys { merged.removeValue(forKey: key) }
        if NSDictionary(dictionary: latestContext).isEqual(to: merged), pendingContext == nil { return }
        latestContext = merged
        pendingContext = merged
        // Keep exactly one retry timer and the newest payload, never an obsolete queue.
        guard retryTask == nil else { return }
        flushPendingContextIfPossible()
    }

    private func flushPendingContextIfPossible() {
        guard CDCapabilityPolicy.isAvailable(.watchConnectivity),
              WCSession.isSupported(), session.activationState == .activated,
              let context = pendingContext else { return }
        #if os(iOS)
        guard session.isPaired, session.isWatchAppInstalled else { return }
        #endif
        do {
            try session.updateApplicationContext(context)
            pendingContext = nil
            retryAttempt = 0
            retryTask?.cancel()
            retryTask = nil
        } catch {
            logger.error("watch.context_update.failed")
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil, retryAttempt < 3 else { return }
        let delay = 1 << retryAttempt
        retryAttempt += 1
        retryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            self.retryTask = nil
            self.flushPendingContextIfPossible()
        }
    }

    private func reconcileActivatedSession() {
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        if !latestContext.isEmpty { pendingContext = latestContext }
        flushPendingContextIfPossible()
    }

    private nonisolated static func watchStatus(for state: PTRoadbookState) -> PTWatchNavigationStatus {
        switch state {
        case .idle:
            return .idle
        case .active:
            return .active
        case .paused:
            return .paused
        case .offRoute:
            return .offRoute
        case .completed:
            return .completed
        }
    }

    nonisolated public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if error != nil {
                self.logger.error("watch.activation.failed")
            }
            if activationState == .activated {
                self.reconcileActivatedSession()
            }
        }
    }

    #if os(iOS)
    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor [weak self] in
            guard let self, self.session.activationState != .activated else { return }
            self.retryTask?.cancel()
            self.retryTask = nil
        }
    }

    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.reconcileActivatedSession() }
    }

    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
    #endif
}
