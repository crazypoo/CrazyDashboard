//
//  PTFeedbackStatusStore.swift
//  CrazyDashboard
//  Build75: statusRevision covers both lifecycle and developer-reply changes.
//

import Foundation

public actor PTFeedbackStatusStore {
    public static let shared = PTFeedbackStatusStore()

    private let fileManager: FileManager
    private let fileURL: URL
    private var cache: [UUID: PTFeedbackLocalRecord]?

    public init(fileManager: FileManager = .default, fileURL: URL? = nil) {
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.fileURL = base
                .appendingPathComponent("CrazyDashboard", isDirectory: true)
                .appendingPathComponent("Feedback", isDirectory: true)
                .appendingPathComponent("status.json")
        }
    }

    public func upsert(_ record: PTFeedbackLocalRecord) throws {
        var values = try load()
        // Retried submission must not reset a previously delivered developer
        // response, status revision or original local submission identity.
        guard values[record.feedbackID] == nil else { return }
        values[record.feedbackID] = record
        try persist(values)
        cache = values
    }

    public func records() throws -> [PTFeedbackLocalRecord] {
        try load().values.sorted { $0.createdAt > $1.createdAt }
    }

    public func feedbackIDs() throws -> [UUID] {
        Array(try load().keys)
    }

    public func apply(_ remote: [PTFeedbackRemoteStatus]) throws {
        _ = try applyAndCollectChanges(remote)
    }

    public func applyAndCollectChanges(
        _ remote: [PTFeedbackRemoteStatus]
    ) throws -> [PTFeedbackStatusChange] {
        var values = try load()
        var changes: [PTFeedbackStatusChange] = []

        for status in remote {
            guard var local = values[status.feedbackID] else { continue }
            guard status.statusRevision > local.statusRevision else { continue }

            let previousStatus = local.status
            let previousRevision = local.statusRevision
            let previousIssueNumber = local.issueNumber
            let previousResolutionBuild = local.resolutionBuild
            let previousReplyZH = local.developerReplyZH
            let previousReplyEN = local.developerReplyEN
            let previousReplyES = local.developerReplyES
            let previousReplyUpdatedAt = local.developerReplyUpdatedAtEpochMilliseconds

            local.status = status.status
            local.statusRevision = status.statusRevision
            local.issueNumber = status.issueNumber
            local.resolutionBuild = status.resolutionBuild
            local.developerReplyZH = status.developerReplyZH
            local.developerReplyEN = status.developerReplyEN
            local.developerReplyES = status.developerReplyES
            local.developerReplyUpdatedAtEpochMilliseconds = status.developerReplyUpdatedAtEpochMilliseconds
            values[status.feedbackID] = local

            let replyChanged = previousReplyZH != local.developerReplyZH
                || previousReplyEN != local.developerReplyEN
                || previousReplyES != local.developerReplyES
                || previousReplyUpdatedAt != local.developerReplyUpdatedAtEpochMilliseconds

            let visibleChanged = previousStatus != local.status
                || previousIssueNumber != local.issueNumber
                || previousResolutionBuild != local.resolutionBuild
                || replyChanged

            if visibleChanged {
                changes.append(
                    .init(
                        feedbackID: local.feedbackID,
                        previousStatus: previousStatus,
                        previousRevision: previousRevision,
                        current: local,
                        developerReplyChanged: replyChanged
                    )
                )
            }
        }

        try persist(values)
        cache = values
        return changes
    }

    public func removeAll() {
        cache = [:]
        try? fileManager.removeItem(at: fileURL)
    }

    private func load() throws -> [UUID: PTFeedbackLocalRecord] {
        if let cache { return cache }
        guard fileManager.fileExists(atPath: fileURL.path) else {
            cache = [:]
            return [:]
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let records = try JSONDecoder().decode([PTFeedbackLocalRecord].self, from: data)
            var values: [UUID: PTFeedbackLocalRecord] = [:]
            for record in records {
                if let old = values[record.feedbackID],
                   old.statusRevision >= record.statusRevision { continue }
                values[record.feedbackID] = record
            }
            cache = values
            return values
        } catch {
            throw PTFeedbackError.storageFailure(error.localizedDescription)
        }
    }

    private func persist(_ values: [UUID: PTFeedbackLocalRecord]) throws {
        do {
            try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let records = values.values.sorted { $0.createdAt < $1.createdAt }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(records)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw PTFeedbackError.storageFailure(error.localizedDescription)
        }
    }
}
