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

    private init() {}

    public func configure(_ configuration: PTFeedbackConfiguration) {
        self.configuration = configuration
    }

    public func submit(
        feedbackID: UUID,
        drafts: [PTFeedbackAttachmentDraft]
    ) async {
        guard let configuration, !drafts.isEmpty,
              PTFeedbackConfiguration.isSubmissionEnabled() else { return }
        for draft in drafts.prefix(3) {
            guard !Task.isCancelled, PTFeedbackConfiguration.isSubmissionEnabled() else { break }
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
        guard let configuration, PTFeedbackConfiguration.isSubmissionEnabled() else { return }
        if flushing {
            flushRequestedWhileBusy = true
            return
        }
        flushing = true
        defer {
            flushing = false
            flushRequestedWhileBusy = false
        }
        repeat {
            flushRequestedWhileBusy = false
            let pending = await queue.pending(limit: 8)
            guard !pending.isEmpty else { return }
            for envelope in pending {
                guard !Task.isCancelled, PTFeedbackConfiguration.isSubmissionEnabled() else { return }
                do {
                    try await repository.upload(envelope, configuration: configuration)
                    // A request already accepted by CloudKit cannot be recalled;
                    // acknowledge its success, but recheck consent before the next.
                    await queue.remove(attachmentID: envelope.attachmentID)
                } catch {
                    return // no immediate retry storm
                }
            }
        } while flushRequestedWhileBusy
    }

    public func pendingCount() async -> Int {
        await queue.pendingCount()
    }
}
