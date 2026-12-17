//
//  PTFeedbackBootstrap.swift
//  CrazyDashboard
//

import Foundation
import PToolsLogging

@MainActor
public enum PTFeedbackBootstrap {
    /// Safe to call more than once. Visible notification permission is never
    /// requested here.
    private static var configurationTask: Task<Bool, Never>?
    private static var configured = false
    private static var startupMaintenanceTask: Task<Void, Never>?
    private static var didScheduleStartupMaintenance = false

    // Install local configuration once. Opening an ordinary UI page must
    // not wait on CloudKit subscriptions, uploads or status fetches.
    public static func configureFromInfoPlist() async {
        if configured { return }
        if let configurationTask {
            _ = await configurationTask.value
            return
        }
        let task = Task { @MainActor in await configure() }
        configurationTask = task
        configured = await task.value
        configurationTask = nil
    }

    // Preserve the existing launch reconciliation without replaying it on
    // every feedback-center appearance or every newly connected scene.
    public static func start() {
        guard !didScheduleStartupMaintenance else { return }
        didScheduleStartupMaintenance = true
        _ = requestReconciliation()
    }

    // Keep the pre-existing feedback-center retry opportunity, but make it
    // independent of initial rendering. All callers join the same work.
    @discardableResult
    static func requestReconciliation() -> Task<Void, Never> {
        if let startupMaintenanceTask { return startupMaintenanceTask }
        let task = Task { @MainActor in
            defer { startupMaintenanceTask = nil }
            await configureFromInfoPlist()
            await runStartupMaintenance()
        }
        startupMaintenanceTask = task
        return task
    }

    private static func configure() async -> Bool {
        let cloudKit = try? PTCloudKitConfiguration.feedbackFromInfoPlist()
        if let cloudKit {
            PTFeedbackPushManager.shared.registerForRemoteNotifications()
            await PTCommunityBootstrap.configureLocal(cloudKit: cloudKit)
        }
        do {
            let configuration: PTFeedbackConfiguration
            if CDCapabilityPolicy.isAvailable(.cloudKit) {
                configuration = try PTFeedbackConfiguration.fromInfoPlist()
            } else {
                configuration = try PTFeedbackConfiguration.localDraftFromInfoPlist()
            }
            await PTFeedbackManager.shared.configure(configuration)
            await PTFeedbackAttachmentManager.shared.configure(configuration)
            return true
        } catch {
            PTLogger.warning("feedback.configuration.unavailable", category: .general)
            return false
        }
    }

    private static func runStartupMaintenance() async {
        // Local drafts remain available, but cloud queues and subscription reconciliation stay dormant.
        guard CDCapabilityPolicy.isAvailable(.cloudKit) else { return }
        if let cloudKit = try? PTCloudKitConfiguration.feedbackFromInfoPlist() {
            await PTCommunityBootstrap.reconcile(cloudKit: cloudKit)
        }
        guard let configuration = try? PTFeedbackConfiguration.fromInfoPlist() else { return }
        let manager = PTFeedbackManager.shared
        guard let records = try? await manager.feedbackRecords() else { return }
        await PTFeedbackSubscriptionManager.shared.ensureSubscriptions(
            feedbackIDs: records.map(\.feedbackID), configuration: configuration
        )
        _ = await manager.flushPendingUploads()
        await PTFeedbackAttachmentManager.shared.flushPendingUploads()
        _ = await PTFeedbackNotificationCoordinator.shared.refresh(trigger: .foreground)
    }
}
