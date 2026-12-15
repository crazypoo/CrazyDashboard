//
//  PTAppUpdateManager.swift
//  PTSpeed
//
//  Created by 邓杰豪 on 17/9/2026.
//

import Foundation

// Keep request transport and version policy independent. The same manifest
// can be re-evaluated for multiple scenes without manufacturing a .latest result.
enum PTAppUpdateDecision {
    static func evaluate(_ manifest: PTAppUpdateManifest?, current: PTAppVersion,
                         bundleIdentifier: String?, now: Date,
                         requiredMaxAge: TimeInterval = 24 * 60 * 60) -> PTAppUpdateResult {
        guard let manifest else { return .unavailable }
        guard manifest.policy.enabled else { return .latest }
        guard manifest.app.bundleId == bundleIdentifier, manifest.latest.expiresAt > now else {
            return .unavailable
        }
        let latest = PTAppVersion(version: manifest.latest.version, build: manifest.latest.build)
        guard current < latest else { return .latest }
        if let minimum = manifest.policy.minimumSupported {
            let minimumVersion = PTAppVersion(version: minimum.version, build: minimum.build)
            let age = now.timeIntervalSince(manifest.generatedAt)
            // Future-dated or stale data cannot enforce a mandatory update.
            if minimumVersion <= latest, current < minimumVersion,
               age >= 0, age <= requiredMaxAge {
                return .required(manifest: manifest)
            }
        }
        return .optional(manifest: manifest)
    }
}

@MainActor
final class PTAppUpdateManager {
    static let shared = PTAppUpdateManager()
    private let checkInterval: TimeInterval = 30 * 60
    private let failedCheckInterval: TimeInterval = 60
    private var lastCheckDate: Date?
    private var lastManifest: PTAppUpdateManifest?
    private var inFlight: Task<PTAppUpdateManifest?, Never>?

    private let manifestURL = URL(
        string: "https://crazypoo.github.io/CrazyDashboard/testflight/version.json"
    )!

    private init() {}

    func checkIfNeeded(force: Bool = false) async -> PTAppUpdateResult {
        if let inFlight {
            return evaluate(await inFlight.value)
        }
        if !force, let lastCheckDate {
            let elapsed = Date().timeIntervalSince(lastCheckDate)
            let cached = evaluate(lastManifest)
            let interval: TimeInterval
            if case .unavailable = cached {
                interval = failedCheckInterval
            } else {
                interval = checkInterval
            }
            if elapsed >= 0, elapsed < interval { return cached }
        }

        let task = Task { @MainActor in try? await self.requestManifest() }
        inFlight = task
        let manifest = await task.value
        lastManifest = manifest
        lastCheckDate = Date()
        inFlight = nil
        return evaluate(manifest)
    }

    private func evaluate(_ manifest: PTAppUpdateManifest?) -> PTAppUpdateResult {
        PTAppUpdateDecision.evaluate(manifest, current: .current,
                                     bundleIdentifier: Bundle.main.bundleIdentifier, now: Date())
    }

    private func requestManifest() async throws -> PTAppUpdateManifest {

        var request = URLRequest(
            url: manifestURL
        )

        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10

        let (data, response) = try await URLSession.shared.data(
            for: request
        )

        guard
            let httpResponse = response as? HTTPURLResponse,
            200..<300 ~= httpResponse.statusCode
        else {
            throw URLError(.badServerResponse)
        }

        let decoder = JSONDecoder()

        decoder.dateDecodingStrategy = .iso8601

        return try decoder.decode(
            PTAppUpdateManifest.self,
            from: data
        )
    }
}
