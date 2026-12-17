//
//  PTFeedbackPushManager.swift
//  CrazyDashboard
//

@preconcurrency import CloudKit
import Foundation
import UIKit

extension Notification.Name {
    static let ptFeedbackStatusDidChange = Notification.Name(
        "CrazyDashboard.PTFeedbackStatusDidChange"
    )
}

@MainActor
final class PTFeedbackPushManager {
    static let shared = PTFeedbackPushManager()
    private init() {}
    private var foregroundRefreshTask: Task<Void, Never>?

    func registerForRemoteNotifications() {
        guard CDCapabilityPolicy.isAvailable(.remoteNotifications),
              CDCapabilityPolicy.isAvailable(.cloudKit) else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func canHandleRemoteNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard CDCapabilityPolicy.isAvailable(.remoteNotifications),
              CDCapabilityPolicy.isAvailable(.cloudKit),
              let id = CKNotification(
            fromRemoteNotificationDictionary: userInfo
        )?.subscriptionID else { return false }
        return id.hasPrefix(PTFeedbackSubscriptionManager.subscriptionPrefix)
    }

    func handleRemoteNotification(
        _ userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        guard canHandleRemoteNotification(userInfo) else { return .noData }
        return await PTFeedbackNotificationCoordinator.shared.refresh(
            trigger: .cloudKitPush
        )
    }

    func refreshOnForeground() async {
        // Several iPhone scenes can activate together. Share one app-level reconciliation,
        // without coupling an existing consented upload to any particular UI scene.
        guard CDCapabilityPolicy.isAvailable(.cloudKit) else { return }
        if let task = foregroundRefreshTask {
            await task.value
            return
        }
        let task = Task { @MainActor in
            await PTFeedbackBootstrap.configureFromInfoPlist()
            _ = await PTFeedbackNotificationCoordinator.shared.refresh(trigger: .foreground)
            await PTCommunityPushCoordinator.shared.refreshOnForeground()
            await PTFeedbackAttachmentManager.shared.flushPendingUploads()
        }
        foregroundRefreshTask = task
        await task.value
        foregroundRefreshTask = nil
    }
}
