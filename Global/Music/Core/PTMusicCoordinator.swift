//
//  PTMusicCoordinator.swift
//  CrazyDashboard
//

import Foundation
import UIKit
import Combine
import MusicKit

@MainActor
public final class PTMusicCoordinator {

    public static let shared = PTMusicCoordinator()

    public let authorizationManager: PTMusicAuthorizationManager
    public let playbackManager: PTMusicPlaybackManager

    private var cancellables = Set<AnyCancellable>()
    private var isBootstrapped = false
    private var refreshTask: Task<Void, Never>?

    private init(
        authorizationManager: PTMusicAuthorizationManager,
        playbackManager: PTMusicPlaybackManager
    ) {
        self.authorizationManager = authorizationManager
        self.playbackManager = playbackManager
        installLifecycleObservers()
    }

    private convenience init() {
        self.init(
            authorizationManager: PTMusicAuthorizationManager.shared,
            playbackManager: PTMusicPlaybackManager.shared
        )
    }

    /// Call once from app startup, or lazily when the Music screen is opened.
    ///
    /// Pass `requestAuthorizationIfNeeded: false` at app startup if you don't
    /// want a permission prompt before the user enters the Music feature.
    public func bootstrap(
        requestAuthorizationIfNeeded: Bool = false
    ) async {
        // A passive scene bootstrap must not suppress a later explicit
        // authorization request. The authorization manager owns its own
        // single-flight OS prompt.
        authorizationManager.refreshAuthorizationStatus()
        if requestAuthorizationIfNeeded,
           authorizationManager.authorizationStatus == .notDetermined {
            _ = await authorizationManager.requestAuthorization()
        }
        await refresh()
        isBootstrapped = true
    }

    public func refresh() async {
        if let task = refreshTask {
            await task.value
            // If authorization changed during the shared read, the OS is
            // authoritative; refresh status before handing control back.
            authorizationManager.refreshAuthorizationStatus()
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.refreshTask = nil }
            self.authorizationManager.refreshAuthorizationStatus()
            if self.authorizationManager.isAuthorized {
                await self.authorizationManager.refreshSubscription()
                self.authorizationManager.refreshAuthorizationStatus()
                if self.authorizationManager.isAuthorized {
                    self.authorizationManager.startObservingSubscriptionUpdates()
                }
            }
            self.playbackManager.refresh()
        }
        refreshTask = task
        await task.value
    }

    public func sceneWillEnterForeground() {
        Task { @MainActor [weak self] in
            await self?.refresh()
        }
    }

    public func sceneDidEnterBackground() {
        // SystemMusicPlayer continues independently.
        // Do not stop it here.
    }

    private func installLifecycleObservers() {
        NotificationCenter.default.publisher(
            for: UIApplication.didBecomeActiveNotification
        )
        .sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isBootstrapped else { return }
                await self.refresh()
            }
        }
        .store(in: &cancellables)
    }
}
