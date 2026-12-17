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
    private var statusConfigurationGeneration: UInt64 = 0
    private var statusRefreshTail: Task<[PTFeedbackStatusChange], Error>?
    private var statusRefreshID: UUID?
    private var statusRefreshCount = 0
    private var uploadInProgress = false
    private var uploadRequestedWhileBusy = false
    private var consentGeneration: UInt64 = 0
    private var purgingPendingData = false
    private var activeSubmissions = Set<UUID>()
    // A recovery/flush owns an ID across storage-actor suspension. A new
    // producer cannot replace the journal while this owner is inspecting it.
    private var activeHistoryIO = Set<UUID>()
    private var localHistoryGeneration: UInt64 = 0
    private var purgingLocalHistory = false
    private var historyRecoveryFailureCount = 0
    private var historyRecoveryTask: Task<Void, Never>?
    public var localHistoryPurgeFailed: Bool {
        PTLocalAppFlags.feedbackHistoryPurgeRequired.isEnabled(in: defaults) && !purgingLocalHistory
    }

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
        if self.configuration != configuration { statusConfigurationGeneration &+= 1 }
        self.configuration = configuration
    }

    public func isFeedbackEnabled() -> Bool {
        PTFeedbackConfiguration.isSubmissionEnabled(defaults: defaults)
    }

    public func setFeedbackEnabled(
        _ enabled: Bool,
        purgePendingDataWhenDisabled: Bool = false
    ) async {
        let didChange = enabled != PTLocalAppFlags.feedbackSubmission.isEnabled(in: defaults)
        if didChange { consentGeneration &+= 1 }
        let requestedPurge = !enabled && purgePendingDataWhenDisabled
        if requestedPurge {
            // Establish the durable, local gate before changing consent or
            // awaiting either encrypted queue.
            PTLocalAppFlags.feedbackPendingPurge.set(true, in: defaults)
        }
        PTLocalAppFlags.feedbackSubmission.set(enabled, in: defaults)

        if requestedPurge || (enabled && pendingEncryptedPurgeRequired()) {
            // Explicit re-enable retries incomplete deletion; it does not
            // grant permission to upload the old queue.
            await purgePendingEncryptedFeedback()
        } else if didChange, defaults === UserDefaults.standard {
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

        guard isFeedbackEnabled(), !purgingPendingData, !purgingLocalHistory else {
            throw PTFeedbackError.missingConfiguration(
                "用户已关闭 Feedback Cloud 提交。"
            )
        }

        guard !activeHistoryIO.contains(draft.feedbackID),
              activeSubmissions.insert(draft.feedbackID).inserted else {
            throw PTFeedbackError.storageFailure("Feedback submission already in progress.")
        }
        defer { activeSubmissions.remove(draft.feedbackID) }
        let generation = consentGeneration
        let historyGeneration = localHistoryGeneration
        try Task.checkCancellation()
        let storageScope = await statusStore.mutationScope()
        guard canContinueUpload(generation: generation), localHistoryGeneration == historyGeneration,
              !Task.isCancelled else { throw CancellationError() }
        // Recover an interrupted earlier submission before encrypting a
        // duplicate UUID. A deliberately cleared local history is not recreated.
        if let existingHash = try await queue.committedHash(feedbackID: draft.feedbackID) {
            guard canContinueUpload(generation: generation), localHistoryGeneration == historyGeneration else {
                throw CancellationError()
            }
            try await statusStore.reconcileHistory(feedbackID: draft.feedbackID, payloadHash: existingHash, scope: storageScope)
            guard canContinueUpload(generation: generation), localHistoryGeneration == historyGeneration,
                  !Task.isCancelled else { throw CancellationError() }
            let uploaded = configuration.autoFlushAfterSubmit
                ? await flushPendingUploads(targetFeedbackID: draft.feedbackID) : false
            return .init(feedbackID: draft.feedbackID, uploadedImmediately: uploaded)
        }
        if try await statusStore.contains(feedbackID: draft.feedbackID) {
            return .init(feedbackID: draft.feedbackID, uploadedImmediately: false)
        }
        guard canContinueUpload(generation: generation), localHistoryGeneration == historyGeneration,
              !Task.isCancelled else { throw CancellationError() }
        // A previous attempt that never committed ciphertext cannot be recovered.
        try await statusStore.discardStagedHistory(feedbackID: draft.feedbackID, scope: storageScope)
        guard canContinueUpload(generation: generation), localHistoryGeneration == historyGeneration,
              !Task.isCancelled else { throw CancellationError() }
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

        let record = PTFeedbackLocalRecord(
            feedbackID: draft.feedbackID, category: draft.category, module: draft.module,
            title: payload.title, bodyPreview: String(payload.body.prefix(160))
        )
        // Journal first, ciphertext second, then atomically publish local history.
        // A crash between the latter two is recoverable before upload.
        try await statusStore.stageHistory(record, payloadHash: envelope.payloadHash, scope: storageScope)
        guard canContinueUpload(generation: generation), localHistoryGeneration == historyGeneration,
              !Task.isCancelled else { throw CancellationError() }
        try await queue.enqueue(envelope)
        guard canContinueUpload(generation: generation), localHistoryGeneration == historyGeneration,
              !Task.isCancelled else { throw CancellationError() }
        try await statusStore.reconcileHistory(feedbackID: draft.feedbackID, payloadHash: envelope.payloadHash, scope: storageScope)
        guard canContinueUpload(generation: generation), localHistoryGeneration == historyGeneration,
              !Task.isCancelled else { throw CancellationError() }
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
        guard CDServiceAvailability(state: CDCapabilityPolicy.availability(for: .cloudKit).state, capability: .cloudKit).isAvailable,
              let configuration,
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
                    // Never race an in-process submit or upload an envelope
                    // whose durable local history has not been reconciled.
                    if activeSubmissions.contains(envelope.feedbackID), envelope.feedbackID != targetFeedbackID { continue }
                    guard activeHistoryIO.insert(envelope.feedbackID).inserted else { continue }
                    defer { activeHistoryIO.remove(envelope.feedbackID) }
                    let storageScope = await statusStore.mutationScope()
                    guard canContinueUpload(generation: generation), !Task.isCancelled else { throw CancellationError() }
                    do {
                        try await statusStore.reconcileHistory(feedbackID: envelope.feedbackID, payloadHash: envelope.payloadHash, scope: storageScope)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Do not upload an entry with an unresolved local journal,
                        // and do not block unrelated, valid entries in this batch.
                        await queue.markFailed(feedbackID: envelope.feedbackID, error: error,
                                               matchingHash: envelope.payloadHash)
                        continue
                    }
                    guard canContinueUpload(generation: generation) else { throw CancellationError() }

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

    private func recoverPendingHistory() async {
        guard !Task.isCancelled, !purgingLocalHistory, !purgingPendingData,
              !pendingEncryptedPurgeRequired() else { return }
        if let historyRecoveryTask {
            await historyRecoveryTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performHistoryRecovery()
        }
        historyRecoveryTask = task
        await task.value
        historyRecoveryTask = nil
    }

    private func performHistoryRecovery() async {
        let generation = localHistoryGeneration
        guard !purgingLocalHistory, !purgingPendingData, !pendingEncryptedPurgeRequired() else { return }
        var failures = 0
        let scope: PTFeedbackStatusStore.RecoveryScope
        do {
            scope = try await statusStore.recoveryScope()
        } catch {
            if localHistoryGeneration == generation { historyRecoveryFailureCount = 1 }
            return
        }
        for id in scope.ids {
            guard !Task.isCancelled, localHistoryGeneration == generation,
                  !purgingLocalHistory, !purgingPendingData, !pendingEncryptedPurgeRequired() else { return }
            guard !activeSubmissions.contains(id), activeHistoryIO.insert(id).inserted else { continue }
            do {
                defer { activeHistoryIO.remove(id) }
                guard let identity = try await statusStore.recoveryIdentity(feedbackID: id, scope: scope) else { continue }
                guard !Task.isCancelled, localHistoryGeneration == generation, !purgingLocalHistory,
                      !purgingPendingData, !pendingEncryptedPurgeRequired() else { return }
                let hash = try await queue.committedHash(feedbackID: id)
                guard !Task.isCancelled, localHistoryGeneration == generation, !purgingLocalHistory, !purgingPendingData,
                      !pendingEncryptedPurgeRequired() else { return }
                try await statusStore.recoverStagedHistory(feedbackID: id, payloadHash: hash, expectedJournal: identity, scope: scope)
            } catch is CancellationError {
                // A different local owner or explicit purge superseded this work.
                continue
            } catch {
                // Keep the journal and encrypted bytes for recovery. Never
                // expose their contents in logs or block the other history rows.
                failures += 1
            }
        }
        if localHistoryGeneration == generation { historyRecoveryFailureCount = failures }
    }

    public func pendingHistoryRecoveryFailureCount() async -> Int {
        await recoverPendingHistory()
        return historyRecoveryFailureCount
    }

    public func feedbackRecords() async throws -> [PTFeedbackLocalRecord] {
        await recoverPendingHistory()
        return try await statusStore.records()
    }

    public func refreshStatusChanges() async throws
        -> [PTFeedbackStatusChange] {
        try Task.checkCancellation()
        guard !purgingLocalHistory else { throw CancellationError() }
        guard statusRefreshCount < 8 else { throw URLError(.resourceUnavailable) }
        statusRefreshCount += 1
        defer { statusRefreshCount -= 1 }
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        let historyGeneration = localHistoryGeneration
        let configurationGeneration = statusConfigurationGeneration
        let predecessor = statusRefreshTail
        let id = UUID()
        let task = Task { [weak self] () throws -> [PTFeedbackStatusChange] in
            _ = try? await predecessor?.value
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime <= deadline else { throw URLError(.timedOut) }
            guard let self else { throw CancellationError() }
            return try await self.performStatusRefresh(historyGeneration: historyGeneration,
                                                       configurationGeneration: configurationGeneration)
        }
        statusRefreshTail = task
        statusRefreshID = id
        defer {
            if statusRefreshID == id { statusRefreshID = nil; statusRefreshTail = nil }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private func isCurrentStatusRefresh(historyGeneration: UInt64, configurationGeneration: UInt64) -> Bool {
        localHistoryGeneration == historyGeneration &&
        statusConfigurationGeneration == configurationGeneration && !purgingLocalHistory
    }

    private func performStatusRefresh(historyGeneration: UInt64,
                                      configurationGeneration: UInt64) async throws -> [PTFeedbackStatusChange] {
        guard let configuration else {
            throw PTFeedbackError.missingConfiguration("PTFeedbackManager 尚未 configure。")
        }
        guard isCurrentStatusRefresh(historyGeneration: historyGeneration, configurationGeneration: configurationGeneration) else { throw CancellationError() }
        await recoverPendingHistory()
        try Task.checkCancellation()
        guard isCurrentStatusRefresh(historyGeneration: historyGeneration, configurationGeneration: configurationGeneration) else { throw CancellationError() }
        let scope = try await statusStore.refreshScope()
        guard isCurrentStatusRefresh(historyGeneration: historyGeneration, configurationGeneration: configurationGeneration) else { throw CancellationError() }
        let remote = try await repository.fetchStatuses(feedbackIDs: scope.ids, configuration: configuration)
        try Task.checkCancellation()
        guard isCurrentStatusRefresh(historyGeneration: historyGeneration, configurationGeneration: configurationGeneration) else { throw CancellationError() }
        return try await statusStore.apply(remote, scope: scope)
    }

    @discardableResult
    public func refreshStatuses() async throws -> [PTFeedbackLocalRecord] {
        _ = try await refreshStatusChanges()
        return try await statusStore.records()
    }

    public func conflictCount() async -> Int { await queue.conflictCount() }

    public func pendingUploadCount() async -> Int {
        await queue.pendingCount()
    }

    private func canContinueUpload(generation: UInt64) -> Bool {
        isFeedbackEnabled() && !purgingPendingData && !purgingLocalHistory && consentGeneration == generation
    }

    // A retry button is not a new deletion request. Another scene may
    // already have completed the original purge before the tap arrives.
    public func retryPendingEncryptedPurge() async {
        guard pendingEncryptedPurgeRequired(), !purgingPendingData else { return }
        await purgePendingEncryptedFeedback()
    }

    public func retryFailedLocalHistoryPurge() async {
        guard localHistoryPurgeFailed, !purgingLocalHistory else { return }
        await purgeLocalFeedbackHistory()
    }

    public struct LocalMaintenanceState: Sendable {
        public let submissionEnabled: Bool
        public let pendingPurgeRequired: Bool
        public let pendingPurgeInProgress: Bool
        public let historyPurgeFailed: Bool
        public let historyPurgeInProgress: Bool
    }

    public func localMaintenanceState() -> LocalMaintenanceState {
        LocalMaintenanceState(
            submissionEnabled: isFeedbackEnabled() && !purgingPendingData && !purgingLocalHistory,
            pendingPurgeRequired: pendingEncryptedPurgeRequired(),
            pendingPurgeInProgress: purgingPendingData,
            historyPurgeFailed: localHistoryPurgeFailed,
            historyPurgeInProgress: purgingLocalHistory
        )
    }

    public func pendingEncryptedPurgeRequired() -> Bool {
        PTLocalAppFlags.feedbackPendingPurge.isEnabled(in: defaults)
    }

    public func purgePendingEncryptedFeedback() async {
        // Persist intent even when consent is currently enabled. A later
        // process must not upload until both queues have been removed.
        PTLocalAppFlags.feedbackPendingPurge.set(true, in: defaults)
        guard !purgingPendingData else { return }
        consentGeneration &+= 1
        purgingPendingData = true
        defer { purgingPendingData = false }
        let attachmentsPurged: Bool
        if defaults === UserDefaults.standard {
            attachmentsPurged = await PTFeedbackAttachmentManager.shared.invalidateConsent(purgePending: true)
        } else {
            // An injected defaults suite must not mutate the shared queue.
            attachmentsPurged = true
        }
        var feedbackPurged = false
        do {
            try await queue.purgeAllPersisted()
            try await statusStore.discardAllStagedHistory()
            feedbackPurged = true
        } catch {
            // Keep the gate on disk; do not log paths or payloads.
        }
        guard attachmentsPurged, feedbackPurged, activeSubmissions.isEmpty else { return }
        PTLocalAppFlags.feedbackPendingPurge.set(false, in: defaults)
    }

    public func purgeLocalFeedbackHistory() async {
        guard !purgingLocalHistory else { return }
        PTLocalAppFlags.feedbackHistoryPurgeRequired.set(true, in: defaults)
        purgingLocalHistory = true
        localHistoryGeneration &+= 1
        defer { purgingLocalHistory = false }
        do {
            try await statusStore.removeAllPersisted()
            PTLocalAppFlags.feedbackHistoryPurgeRequired.set(false, in: defaults)
        } catch {
            // Retain intent on disk for an explicit, confirmed retry.
            // Never automatically delete newly added records on restart.
        }
    }
}
