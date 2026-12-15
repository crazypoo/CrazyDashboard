//
//  PTCommunityBootstrap.swift
//  CrazyDashboard
//

import Foundation

@MainActor
public enum PTCommunityBootstrap {
    public static func configure(
        cloudKit: PTCloudKitConfiguration
    ) async {
        await configureLocal(cloudKit: cloudKit)
        await reconcile(cloudKit: cloudKit)
    }

    static func configureLocal(cloudKit: PTCloudKitConfiguration) async {
        await PTAnnouncementRepository.shared.configure(cloudKit)
        await PTAnnouncementManager.shared.configure(cloudKit)
        await PTFeatureSuggestionRepository.shared.configure(cloudKit)
        await PTFeatureSuggestionManager.shared.configure(cloudKit)

    }

    static func reconcile(cloudKit: PTCloudKitConfiguration) async {
        await PTAnnouncementSubscriptionManager.shared
            .ensureSubscription(configuration: cloudKit)
        await PTFeatureSuggestionSubscriptionManager.shared
            .ensureSubscription(configuration: cloudKit)

        _ = try? await PTAnnouncementManager.shared.refresh(
            includeUnknownAsChange: false
        )
        _ = try? await PTFeatureSuggestionManager.shared.refresh()
    }
}
