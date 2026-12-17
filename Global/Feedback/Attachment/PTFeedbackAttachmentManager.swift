//
//  PTFeedbackAttachmentManager.swift
//  CrazyDashboard
//

import Foundation

public actor PTFeedbackAttachmentManager {
    public static let shared = PTFeedbackAttachmentManager()

    private let queue = PTFeedbackAttachmentQueue.shared
    private let repository = PTFeedbackAttachmentRepository.shared
    private var configuration: PTFeedbackConfiguration?
    private var flushing = false
    private var flushRequestedWhileBusy = false
    private var consentGeneration: UInt64 = 0
    private var purgingPendingData = false
    private var activeAttachmentIDs = Set<UUID>()

    private init() {}

    public func configure(_ configuration: PTFeedbackConfiguration) {
        self.configuration = configuration
    }

    public func submit(
        feedbackID: UUID,
        drafts: [PTFeedbackAttachmentDraft]
    ) async {
        guard let configuration, !drafts.isEmpty,
              PTFeedbackConfiguration.isSubmissionEnabled(), !purgingPendingData else { return }
        let generation = consentGeneration
        for draft in drafts.prefix(3) {
            guard !Task.isCancelled, canContinueUpload(generation: generation) else { break }
            guard activeAttachmentIDs.insert(draft.attachmentID).inserted else { continue }
            defer { activeAttachmentIDs.remove(draft.attachmentID) }
            do {
                let envelope = try PTFeedbackAttachmentEncryptor.encrypt(
                    draft,
                    feedbackID: feedbackID,
                    configuration: configuration
                )
                defer { try? FileManager.default.removeItem(at: envelope.payloadFileURL) }
                try await queue.enqueue(envelope)
            } catch {
                continue
            }
        }
        await flushPendingUploads()
    }

    public func flushPendingUploads() async {
        guard CDCapabilityPolicy.isAvailable(.cloudKit), let configuration,
              PTFeedbackConfiguration.isSubmissionEnabled(), !purgingPendingData else { return }
        if flushing {
            flushRequestedWhileBusy = true
            return
        }
        flushing = true
        let generation = consentGeneration
        defer {
            flushing = false
            flushRequestedWhileBusy = false
        }
        repeat {
            flushRequestedWhileBusy = false
            let pending = await queue.pending(limit: 8)
            guard !pending.isEmpty else { return }
            for envelope in pending {
                guard !Task.isCancelled, canContinueUpload(generation: generation) else { return }
                do {
                    try await repository.upload(envelope, configuration: configuration,
                                                shouldContinue: { [weak self] in
                                                    await self?.canContinueUpload(generation: generation) == true
                                                })
                    // A request already accepted by CloudKit cannot be recalled;
                    // acknowledge its success, but recheck consent before the next.
                    await queue.remove(attachmentID: envelope.attachmentID, matchingHash: envelope.payloadHash)
                } catch PTFeedbackError.cloudDuplicateConflict {
                    // Persist the blocked state; do not let a known conflict
                    // occupy the next batch. Explicit local purge still works.
                    await queue.markConflict(attachmentID: envelope.attachmentID, matchingHash: envelope.payloadHash)
                    continue
                } catch {
                    return // no immediate retry storm
                }
            }
        } while flushRequestedWhileBusy
    }

    private func canContinueUpload(generation: UInt64) -> Bool {
        PTFeedbackConfiguration.isSubmissionEnabled() && !purgingPendingData && consentGeneration == generation
    }

    @discardableResult
    func invalidateConsent(purgePending: Bool) async -> Bool {
        consentGeneration &+= 1
        flushRequestedWhileBusy = false
        guard purgePending else { return true }
        guard !purgingPendingData else { return false }
        purgingPendingData = true
        defer { purgingPendingData = false }
        do {
            try await queue.purgeAllPersisted()
            // A previously admitted producer may still be returning from
            // its queue call. Require a later purge before lifting the gate.
            return activeAttachmentIDs.isEmpty
        } catch {
            return false
        }
    }

    public func conflictCount() async -> Int { await queue.conflictCount() }

    public func pendingCount() async -> Int {
        await queue.pendingCount()
    }
}
