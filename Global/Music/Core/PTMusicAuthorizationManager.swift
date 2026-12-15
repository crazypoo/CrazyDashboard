//
//  PTMusicAuthorizationManager.swift
//  CrazyDashboard
//

import Foundation
import Combine
import MusicKit

@MainActor
public final class PTMusicAuthorizationManager: ObservableObject {

    public static let shared = PTMusicAuthorizationManager()

    @Published public private(set) var authorizationStatus: MusicAuthorization.Status
    @Published public private(set) var subscription: MusicSubscription?
    @Published public private(set) var lastErrorDescription: String?

    private var subscriptionUpdatesTask: Task<Void, Never>?
    private var subscriptionGeneration: UInt64 = 0
    private var observationGeneration: UInt64 = 0

    private init() {
        authorizationStatus = MusicAuthorization.currentStatus
    }

    public var isAuthorized: Bool {
        authorizationStatus == .authorized
    }

    public var canPlayCatalogContent: Bool {
        subscription?.canPlayCatalogContent == true
    }

    public var canBecomeSubscriber: Bool {
        subscription?.canBecomeSubscriber == true
    }

    public var hasCloudLibraryEnabled: Bool {
        subscription?.hasCloudLibraryEnabled == true
    }

    public func refreshAuthorizationStatus() {
        applyAuthorizationStatus(MusicAuthorization.currentStatus)
    }

    private func applyAuthorizationStatus(_ status: MusicAuthorization.Status) {
        if authorizationStatus != status { subscriptionGeneration &+= 1 }
        authorizationStatus = status
        if status != .authorized {
            stopObservingSubscriptionUpdates()
            subscription = nil
            lastErrorDescription = nil
        }
    }

    @discardableResult
    public func requestAuthorization() async -> MusicAuthorization.Status {
        let result = await MusicAuthorization.request()
        applyAuthorizationStatus(result)

        if result == .authorized {
            await refreshSubscription()
            if isAuthorized { startObservingSubscriptionUpdates() }
        }

        return authorizationStatus
    }

    public func refreshSubscription() async {
        guard isAuthorized else {
            subscription = nil
            return
        }

        subscriptionGeneration &+= 1
        let generation = subscriptionGeneration
        do {
            let value = try await MusicSubscription.current
            guard !Task.isCancelled, isAuthorized,
                  subscriptionGeneration == generation else { return }
            subscription = value
            lastErrorDescription = nil
        } catch {
            guard !Task.isCancelled, isAuthorized,
                  subscriptionGeneration == generation else { return }
            lastErrorDescription = error.localizedDescription
        }
    }

    public func startObservingSubscriptionUpdates() {
        guard isAuthorized, subscriptionUpdatesTask == nil else { return }
        observationGeneration &+= 1
        let generation = observationGeneration
        subscriptionUpdatesTask = Task { [weak self] in
            defer {
                if let self, self.observationGeneration == generation {
                    self.subscriptionUpdatesTask = nil
                }
            }
            for await update in MusicSubscription.subscriptionUpdates {
                guard !Task.isCancelled, let self, self.isAuthorized,
                      self.observationGeneration == generation else { break }
                self.subscriptionGeneration &+= 1
                self.subscription = update
                self.lastErrorDescription = nil
            }
        }
    }

    public func stopObservingSubscriptionUpdates() {
        observationGeneration &+= 1
        subscriptionGeneration &+= 1
        subscriptionUpdatesTask?.cancel()
        subscriptionUpdatesTask = nil
    }
}
