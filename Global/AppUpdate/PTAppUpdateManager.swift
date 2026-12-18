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
    private var inFlight: Task<Void, Never>?
    private var waiters: [UUID: CheckedContinuation<PTAppUpdateResult, Never>] = [:]

    private let manifestURL = URL(
        string: "https://crazypoo.github.io/CrazyDashboard/testflight/version.json"
    )!

    private init() {}

    func checkIfNeeded(force: Bool = false) async -> PTAppUpdateResult {
        // The manifest is derived from TestFlight/ASC state. Do not fetch it until
        // this build is explicitly cleared to use the update service.
        guard CDCapabilityPolicy.isAvailable(.appUpdateManifest) else {
            return .unavailable
        }
        guard !Task.isCancelled else { return .unavailable }
        if inFlight == nil, !force, let lastCheckDate {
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

        let id = UUID()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<PTAppUpdateResult, Never>) in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                waiters[id] = continuation
                guard inFlight == nil else { return }
                let url = manifestURL
                // The shared manifest request outlives any single scene.
                inFlight = Task { @MainActor [weak self] in
                    let worker = Task.detached(priority: .utility) {
                        try? await Self.requestManifest(at: url)
                    }
                    let manifest = await withTaskCancellationHandler {
                        await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    self?.finishManifestRequest(manifest)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiters.removeValue(forKey: id)?.resume(returning: .unavailable)
            }
        }
        return Task.isCancelled ? .unavailable : result
    }

    private func finishManifestRequest(_ manifest: PTAppUpdateManifest?) {
        lastManifest = manifest
        lastCheckDate = Date()
        inFlight = nil
        let pending = waiters
        waiters.removeAll()
        let result = evaluate(manifest)
        for waiter in pending.values { waiter.resume(returning: result) }
    }

    private func evaluate(_ manifest: PTAppUpdateManifest?) -> PTAppUpdateResult {
        PTAppUpdateDecision.evaluate(manifest, current: .current,
                                     bundleIdentifier: Bundle.main.bundleIdentifier, now: Date())
    }

    // The pinned PTools executor cannot express Foundation's per-request
    // reloadIgnoringLocalCacheData policy or timeout. Its cache/identity
    // pipeline and 304 handling also differ. Retain native URLSession for
    // this public manifest; no global network configuration is changed.
    private nonisolated static func requestManifest(at url: URL) async throws -> PTAppUpdateManifest {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10

        // Enforce a bounded manifest, including chunked responses. The
        // foreground scenes share this one read, not one read per presenter.
        let maximumBytes = PTAppUpdateManifestCodec.maximumBytes
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }
        guard response.expectedContentLength <= Int64(maximumBytes) else {
            bytes.task.cancel()
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < maximumBytes else {
                    throw URLError(.dataLengthExceedsMaximum)
                }
                data.append(byte)
            }
        } catch {
            bytes.task.cancel()
            throw error
        }
        try Task.checkCancellation()
        return try PTAppUpdateManifestCodec.decode(data)
    }
}
