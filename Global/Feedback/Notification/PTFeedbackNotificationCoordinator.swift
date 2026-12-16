//
//  PTFeedbackNotificationCoordinator.swift
//  CrazyDashboard
//

import Foundation
import UIKit
import PToolsLogging

nonisolated public enum PTFeedbackRefreshTrigger: Sendable {
    case cloudKitPush
    case foreground
    case manual
}

public actor PTFeedbackNotificationCoordinator {
    public static let shared = PTFeedbackNotificationCoordinator()

    private init() {}
    private var refreshTail: Task<UIBackgroundFetchResult, Never>?
    private var refreshID: UUID?

    public func refresh(
        trigger: PTFeedbackRefreshTrigger
    ) async -> UIBackgroundFetchResult {
        let predecessor = refreshTail
        let id = UUID()
        let task = Task { [weak self] in
            _ = await predecessor?.value
            guard let self else { return UIBackgroundFetchResult.failed }
            return await self.performRefresh(trigger: trigger)
        }
        refreshTail = task
        refreshID = id
        defer {
            if refreshID == id { refreshTail = nil; refreshID = nil }
        }
        return await task.value
    }

    private func performRefresh(trigger: PTFeedbackRefreshTrigger) async -> UIBackgroundFetchResult {
        do {
            let changes =
                try await PTFeedbackManager.shared
                    .refreshStatusChanges()

            guard !changes.isEmpty else {
                return .noData
            }

            await MainActor.run {
                NotificationCenter.default.post(
                    name: .ptFeedbackStatusDidChange,
                    object: changes
                )
            }

            if trigger == .cloudKitPush {
                await PTFeedbackLocalNotificationManager
                    .shared
                    .deliverStatusChanges(changes)
            }

            return .newData
        } catch {
            PTLogger.warning("feedback.status_refresh.failed", category: .general)
            return .failed
        }
    }
}
