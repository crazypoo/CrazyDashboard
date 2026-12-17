//
//  PTWatchStatusStore.swift
//  xp400watch Watch App
//

import Foundation
import Combine
@preconcurrency import WatchConnectivity
import WatchKit

@MainActor
final class PTWatchStatusStore: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var status: PTWidgetSharedStatus
    @Published private(set) var navigation: PTWatchRideAssistantState
    @Published private(set) var readiness: PTWatchReadinessStatus

    private let session = WCSession.default
    private var lastHapticIdentifier: String?
    private var lastReadinessHapticIdentifier: String?

    override init() {
        let initialContext = PTWidgetDataKeys.watchConnectivityReviewedAndAllowed
            ? WCSession.default.receivedApplicationContext
            : [:]
        let initialStatus = PTWidgetSharedStatus(applicationContext: initialContext) ?? .placeholder
        let initialNavigation = PTWatchRideAssistantState(applicationContext: initialContext) ?? .placeholder
        let initialReadiness = PTWatchReadinessStatus(applicationContext: initialContext) ?? .placeholder
        status = initialStatus
        navigation = initialNavigation
        readiness = initialReadiness
        lastHapticIdentifier = initialNavigation.hapticIdentifier
        lastReadinessHapticIdentifier = initialReadiness.hapticIdentifier

        super.init()

        guard PTWidgetDataKeys.watchConnectivityReviewedAndAllowed,
              WCSession.isSupported() else { return }
        session.delegate = self
        session.activate()
    }

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        guard PTWidgetDataKeys.watchConnectivityReviewedAndAllowed,
              activationState == .activated else { return }
        Task { @MainActor [weak self] in
            self?.apply(applicationContext: session.receivedApplicationContext, playHaptic: false)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard PTWidgetDataKeys.watchConnectivityReviewedAndAllowed else { return }
        Task { @MainActor [weak self] in
            self?.apply(applicationContext: applicationContext, playHaptic: true)
        }
    }

    #if os(iOS)
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        guard PTWidgetDataKeys.watchConnectivityReviewedAndAllowed else { return }
        session.activate()
    }
    #endif

    // EN: Apply one merged context so Watch status and navigation never drift apart.
    // ES: Aplica un contexto combinado para que el estado y la navegación del Watch no se separen.
    // 中文：应用合并后的上下文，避免 Watch 车辆状态和导航状态相互脱节。
    private func apply(applicationContext: [String: Any], playHaptic: Bool) {
        if let nextStatus = PTWidgetSharedStatus(applicationContext: applicationContext) {
            status = nextStatus
        }

        if let nextReadiness = PTWatchReadinessStatus(applicationContext: applicationContext) {
            let previousReadiness = readiness
            readiness = nextReadiness
            if playHaptic {
                playReadinessHapticIfNeeded(previous: previousReadiness, next: nextReadiness)
            }
        }

        guard let nextNavigation = PTWatchRideAssistantState(applicationContext: applicationContext) else {
            return
        }

        navigation = nextNavigation
        guard playHaptic else { return }
        playHapticIfNeeded(next: nextNavigation)
    }

    // EN: Readiness haptics fire only on a ready-to-attention edge and never on repeated snapshots.
    // ES: El háptico de preparación solo se activa al pasar de listo a atención y nunca por instantáneas repetidas.
    // 中文：准备度触觉只在“正常→需要注意”边沿触发，不会因重复快照持续震动。
    private func playReadinessHapticIfNeeded(
        previous: PTWatchReadinessStatus,
        next: PTWatchReadinessStatus
    ) {
        guard previous.state == .ready,
              next.state == .attention,
              let identifier = next.hapticIdentifier,
              identifier != lastReadinessHapticIdentifier else {
            if next.state == .ready {
                lastReadinessHapticIdentifier = nil
            }
            return
        }

        lastReadinessHapticIdentifier = identifier
        WKInterfaceDevice.current().play(.notification)
    }

    // EN: Haptics are edge-triggered by maneuver identity, never by every GPS update.
    // ES: Los hápticos se activan por el cambio de maniobra, nunca por cada actualización GPS.
    // 中文：触觉只在转向标识变化时触发，不会随每次 GPS 更新重复触发。
    private func playHapticIfNeeded(next: PTWatchRideAssistantState) {
        guard next.status.canTriggerHaptic,
              next.isFresh,
              let identifier = next.hapticIdentifier,
              identifier != lastHapticIdentifier else {
            if next.status == .idle {
                lastHapticIdentifier = nil
            }
            return
        }

        lastHapticIdentifier = identifier
        switch next.status {
        case .completed:
            WKInterfaceDevice.current().play(.success)
        case .offRoute:
            WKInterfaceDevice.current().play(.retry)
        case .rerouting, .searchingGPS:
            WKInterfaceDevice.current().play(.notification)
        case .active:
            switch next.maneuver {
            case .left, .keepLeft, .sharpLeft, .uTurnLeft:
                WKInterfaceDevice.current().play(.navigationLeftTurn)
            case .right, .keepRight, .sharpRight, .uTurnRight:
                WKInterfaceDevice.current().play(.navigationRightTurn)
            default:
                WKInterfaceDevice.current().play(.navigationGenericManeuver)
            }
        case .idle, .paused:
            break
        }

    }

}
