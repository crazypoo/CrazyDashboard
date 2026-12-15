//
//  PTFeedbackDraftStore.swift
//  CrazyDashboard
//
//  Optional local compose draft. Never synced to iCloud.
//

import Foundation

public actor PTFeedbackDraftStore {
    public static let shared = PTFeedbackDraftStore()

    private let defaults: UserDefaults
    private let key = "CrazyDashboard.Feedback.ComposeDraft"
    private var currentOwner: UUID?
    private var submissions: [UUID: UUID] = [:]

    public init(
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
    }

    // Only the newest opened composer may mutate the shared local draft.
    // Do not restore an ID that another composer is already submitting.
    public func beginEditing(owner: UUID) -> PTFeedbackDraft? {
        guard !Task.isCancelled else { return nil }
        currentOwner = owner
        guard let draft = load(), !submissions.values.contains(draft.feedbackID) else { return nil }
        return draft
    }

    public func save(_ draft: PTFeedbackDraft, owner: UUID) {
        guard currentOwner == owner, submissions[owner] == nil else { return }
        write(draft)
    }

    public func prepareSubmission(_ draft: PTFeedbackDraft, owner: UUID) -> Bool {
        guard currentOwner == owner, submissions[owner] == nil,
              !submissions.values.contains(draft.feedbackID) else { return false }
        write(draft)
        submissions[owner] = draft.feedbackID
        return true
    }

    public func finishSubmission(owner: UUID, succeeded: Bool) {
        guard let feedbackID = submissions.removeValue(forKey: owner) else { return }
        // Never clear a newer composer's saved draft. If it has not saved yet,
        // the old submitted UUID must still be removed from disk.
        if succeeded, load()?.feedbackID == feedbackID {
            defaults.removeObject(forKey: key)
        }
        if succeeded, currentOwner == owner { currentOwner = nil }
    }

    public func save(_ draft: PTFeedbackDraft) {
        currentOwner = nil
        write(draft)
    }

    private func write(_ draft: PTFeedbackDraft) {
        guard let data = try? JSONEncoder().encode(draft) else {
            return
        }

        defaults.set(
            data,
            forKey: key
        )
    }

    public func load() -> PTFeedbackDraft? {
        guard let data = defaults.data(
            forKey: key
        ) else {
            return nil
        }

        return try? JSONDecoder().decode(
            PTFeedbackDraft.self,
            from: data
        )
    }

    public func clear() {
        currentOwner = nil
        defaults.removeObject(
            forKey: key
        )
    }
}
