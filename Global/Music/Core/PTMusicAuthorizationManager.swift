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
    private var subscriptionRefreshTask: Task<Void, Never>?
    private var subscriptionRefreshID: UUID?
    private var observationGeneration: UInt64 = 0
    private var authorizationRequest: Task<MusicAuthorization.Status, Never>?
    private var authorizationRequestID: UUID?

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
        if authorizationStatus != status {
            subscriptionGeneration &+= 1
            subscriptionRefreshTask?.cancel()
            subscriptionRefreshTask = nil
            subscriptionRefreshID = nil
            authorizationStatus = status
        }
        if status != .authorized {
            stopObservingSubscriptionUpdates()
            subscription = nil
            lastErrorDescription = nil
        }
    }

    @discardableResult
    public func requestAuthorization() async -> MusicAuthorization.Status {
        if let request = authorizationRequest {
            _ = await request.value
            refreshAuthorizationStatus()
            return authorizationStatus
        }
        let id = UUID()
        // Share the complete authorization transaction, not just the OS
        // prompt. A second page must not retry while subscription state
        // from this same request is still being resolved.
        let request = Task { @MainActor [weak self] () -> MusicAuthorization.Status in
            _ = await MusicAuthorization.request()
            guard let self else { return MusicAuthorization.currentStatus }
            defer {
                if self.authorizationRequestID == id {
                    self.authorizationRequest = nil
                    self.authorizationRequestID = nil
                }
            }
            // The OS is authoritative, not the earlier request result.
            self.refreshAuthorizationStatus()
            if self.isAuthorized {
                await self.refreshSubscription()
                self.refreshAuthorizationStatus()
                if self.isAuthorized { self.startObservingSubscriptionUpdates() }
            }
            return self.authorizationStatus
        }
        authorizationRequestID = id
        authorizationRequest = request
        _ = await request.value
        refreshAuthorizationStatus()
        return authorizationStatus
    }

    public func refreshSubscription() async {
        refreshAuthorizationStatus()
        guard isAuthorized else {
            subscription = nil
            return
        }
        if let subscriptionRefreshTask {
            await subscriptionRefreshTask.value
            return
        }
        subscriptionGeneration &+= 1
        let generation = subscriptionGeneration
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                if self?.subscriptionRefreshID == id {
                    self?.subscriptionRefreshTask = nil
                    self?.subscriptionRefreshID = nil
                }
            }
            do {
                let value = try await MusicSubscription.current
                guard !Task.isCancelled, let self else { return }
                self.refreshAuthorizationStatus()
                guard self.isAuthorized, self.subscriptionGeneration == generation else { return }
                self.subscription = value
                self.lastErrorDescription = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.refreshAuthorizationStatus()
                guard self.isAuthorized, self.subscriptionGeneration == generation else { return }
                self.lastErrorDescription = error.localizedDescription
            }
        }
        subscriptionRefreshID = id
        subscriptionRefreshTask = task
        await task.value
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
                guard !Task.isCancelled, let self,
                      self.observationGeneration == generation else { break }
                self.refreshAuthorizationStatus()
                guard self.isAuthorized, self.observationGeneration == generation else { break }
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
        subscriptionRefreshTask?.cancel()
        subscriptionRefreshTask = nil
        subscriptionRefreshID = nil
    }
}
