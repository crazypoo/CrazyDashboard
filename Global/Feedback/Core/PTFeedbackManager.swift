//
//  PTFeedbackManager.swift
//  CrazyDashboard
//
//  High-level Feedback orchestration.
//  No UIKit / BLE / OBD / CAN command logic belongs here.
//

import Foundation

public actor PTFeedbackManager {
    public static let shared = PTFeedbackManager()

    private let queue: PTFeedbackUploadQueue
    private let statusStore: PTFeedbackStatusStore
    private let repository: PTCloudKitFeedbackRepository
    private let subscriptionManager: PTFeedbackSubscriptionManager
    private let defaults: UserDefaults

    private var configuration: PTFeedbackConfiguration?
    private var uploadInProgress = false
    private var uploadRequestedWhileBusy = false
    private var consentGeneration: UInt64 = 0
    private var purgingPendingData = false
    private var activeSubmissions = Set<UUID>()
    private var localHistoryGeneration: UInt64 = 0

    public init(
        queue: PTFeedbackUploadQueue = .shared,
        statusStore: PTFeedbackStatusStore = .shared,
        repository: PTCloudKitFeedbackRepository = .shared,
        subscriptionManager: PTFeedbackSubscriptionManager = .shared,
        defaults: UserDefaults = .standard
    ) {
        self.queue = queue
        self.statusStore = statusStore
        self.repository = repository
        self.subscriptionManager = subscriptionManager
        self.defaults = defaults
    }

    public func configure(
        _ configuration: PTFeedbackConfiguration
    ) {
        self.configuration = configuration
    }

    public func isFeedbackEnabled() -> Bool {
        PTFeedbackConfiguration.isSubmissionEnabled(defaults: defaults)
    }

    public func setFeedbackEnabled(
        _ enabled: Bool,
        purgePendingDataWhenDisabled: Bool = false
    ) async {
        let didChange = enabled != isFeedbackEnabled()
        if didChange { consentGeneration &+= 1 }
        defaults.set(
            enabled,
            forKey: PTFeedbackConfiguration.consentDefaultsKey
        )

        // Establish the local purge barrier before any await so an immediate
        // re-enable cannot start a new submission while this purge is running.
        let shouldPurge = !enabled && purgePendingDataWhenDisabled
        if shouldPurge, !purgingPendingData {
            consentGeneration &+= 1
            purgingPendingData = true
            defer { purgingPendingData = false }
            if defaults === UserDefaults.standard {
                await PTFeedbackAttachmentManager.shared.invalidateConsent(purgePending: true)
            }
            await queue.purgeAll()
        } else if didChange, defaults === UserDefaults.standard {
            // An injected defaults suite must not mutate the shared queue.
            await PTFeedbackAttachmentManager.shared.invalidateConsent(purgePending: false)
        }
    }

    @discardableResult
    public func submit(
        draft: PTFeedbackDraft,
        context: PTFeedbackContext,
        diagnostics: PTFeedbackDiagnosticsSnapshot?,
        telemetrySessionID: UUID?,
        telemetrySessionOffsetMilliseconds: Int64? = nil
    ) async throws -> PTFeedbackSubmissionResult {
        guard let configuration else {
            throw PTFeedbackError.missingConfiguration(
                "PTFeedbackManager 尚未 configure。"
            )
        }

        guard isFeedbackEnabled(), !purgingPendingData else {
            throw PTFeedbackError.missingConfiguration(
                "用户已关闭 Feedback Cloud 提交。"
            )
        }

        guard activeSubmissions.insert(draft.feedbackID).inserted else {
            throw PTFeedbackError.storageFailure("Feedback submission already in progress.")
        }
        defer { activeSubmissions.remove(draft.feedbackID) }
        let generation = consentGeneration
        let historyGeneration = localHistoryGeneration
        try Task.checkCancellation()
        let payload = try PTFeedbackPrivacySanitizer.sanitize(
            draft: draft,
            context: context,
            diagnostics: diagnostics,
            telemetrySessionID: telemetrySessionID,
            telemetrySessionOffsetMilliseconds:
                telemetrySessionOffsetMilliseconds
        )

        let envelope = try PTFeedbackEncryptor.encrypt(
            payload,
            configuration: configuration
        )

        defer {
            try? FileManager.default.removeItem(
                at: envelope.payloadFileURL
            )
        }

        try await queue.enqueue(envelope)
        // If consent changed while queueing, retain or purge the ciphertext
        // according to the explicit purge operation, but never start upload.
        guard canContinueUpload(generation: generation), !Task.isCancelled,
              localHistoryGeneration == historyGeneration else { throw CancellationError() }

        let preview = String(
            payload.body.prefix(160)
        )

        try await statusStore.upsert(
            .init(
                feedbackID: draft.feedbackID,
                category: draft.category,
                module: draft.module,
                title: payload.title,
                bodyPreview: preview
            )
        )

        guard canContinueUpload(generation: generation), !Task.isCancelled,
              localHistoryGeneration == historyGeneration else { throw CancellationError() }
        var uploadedImmediately = false

        if configuration.autoFlushAfterSubmit {
            uploadedImmediately = await flushPendingUploads(
                targetFeedbackID: draft.feedbackID
            )
        }

        return .init(
            feedbackID: draft.feedbackID,
            uploadedImmediately: uploadedImmediately
        )
    }

    @discardableResult
    public func flushPendingUploads(
        targetFeedbackID: UUID? = nil
    ) async -> Bool {
        guard let configuration,
              isFeedbackEnabled(), !purgingPendingData else {
            return false
        }

        if uploadInProgress {
            uploadRequestedWhileBusy = true
            return false
        }

        uploadInProgress = true
        let generation = consentGeneration
        defer {
            uploadInProgress = false
        }

        var uploadedTarget = false
        var shouldStop = false

        repeat {
            uploadRequestedWhileBusy = false

            let pending = await queue.pending(
                limit: configuration.uploadBatchSize
            )

            guard !pending.isEmpty, isFeedbackEnabled(),
                  consentGeneration == generation else { break }

            for envelope in pending {
                guard isFeedbackEnabled(), consentGeneration == generation else {
                    shouldStop = true
                    break
                }
                do {
                    try Task.checkCancellation()

                    try await repository.upload(
                        envelope,
                        configuration: configuration,
                        shouldContinue: { [weak self] in
                            await self?.canContinueUpload(generation: generation) == true
                        }
                    )

                    await queue.markUploaded(
                        feedbackID: envelope.feedbackID,
                        matchingHash: envelope.payloadHash
                    )

                    if envelope.feedbackID == targetFeedbackID {
                        uploadedTarget = true
                    }
                    // An already completed upload is recorded, but revoking
                    // consent prevents starting any subsequent network work.
                    guard isFeedbackEnabled(), consentGeneration == generation else {
                        shouldStop = true
                        break
                    }

                    // A push is only a signal. Failing to create the
                    // subscription must never turn a successful submission
                    // into a failed submission.
                    try? await subscriptionManager.ensureSubscription(
                        feedbackID: envelope.feedbackID,
                        configuration: configuration
                    )
                } catch is CancellationError {
                    shouldStop = true
                    break
                } catch PTFeedbackError.cloudDuplicateConflict {
                    // Keep the conflicting encrypted entry for review, but do
                    // not let one deterministic conflict block this batch.
                    await queue.markFailed(feedbackID: envelope.feedbackID,
                                           error: PTFeedbackError.cloudDuplicateConflict,
                                           matchingHash: envelope.payloadHash)
                    continue
                } catch {
                    await queue.markFailed(
                        feedbackID: envelope.feedbackID,
                        error: error,
                        matchingHash: envelope.payloadHash
                    )

                    // Avoid a retry storm when iCloud/network is unavailable.
                    shouldStop = true
                    break
                }
            }

            if shouldStop {
                break
            }
        } while uploadRequestedWhileBusy

        return uploadedTarget
    }

    public func feedbackRecords() async throws -> [PTFeedbackLocalRecord] {
        try await statusStore.records()
    }

    public func refreshStatusChanges() async throws
        -> [PTFeedbackStatusChange] {
        guard let configuration else {
            throw PTFeedbackError.missingConfiguration(
                "PTFeedbackManager 尚未 configure。"
            )
        }

        let ids = try await statusStore.feedbackIDs()

        let remote = try await repository.fetchStatuses(
            feedbackIDs: ids,
            configuration: configuration
        )

        return try await statusStore.applyAndCollectChanges(
            remote
        )
    }

    @discardableResult
    public func refreshStatuses() async throws -> [PTFeedbackLocalRecord] {
        _ = try await refreshStatusChanges()
        return try await statusStore.records()
    }

    public func pendingUploadCount() async -> Int {
        await queue.pendingCount()
    }

    private func canContinueUpload(generation: UInt64) -> Bool {
        isFeedbackEnabled() && !purgingPendingData && consentGeneration == generation
    }

    public func purgePendingEncryptedFeedback() async {
        guard !purgingPendingData else { return }
        consentGeneration &+= 1
        purgingPendingData = true
        defer { purgingPendingData = false }
        if defaults === UserDefaults.standard {
            await PTFeedbackAttachmentManager.shared.invalidateConsent(purgePending: true)
        }
        await queue.purgeAll()
    }

    public func purgeLocalFeedbackHistory() async {
        localHistoryGeneration &+= 1
        await statusStore.removeAll()
    }
}
