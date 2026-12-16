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
    private var historyEpoch: UInt64 = 0
    private var journalEpoch: UInt64 = 0

    // Local history recovery journal. Contains only the same sanitized
    // title/preview already stored in status.json, never raw feedback,
    // diagnostics, attachments or encryption keys. The encrypted queue
    // continues to contain ciphertext and envelope metadata only.
    private struct PendingHistory: Codable, Sendable {
        let record: PTFeedbackLocalRecord
        let payloadHash: String
    }

    private var journalDirectory: URL {
        fileURL.deletingLastPathComponent()
            .appendingPathComponent(fileURL.lastPathComponent + ".pending-history", isDirectory: true)
    }

    private func journalURL(_ id: UUID) -> URL {
        journalDirectory.appendingPathComponent(id.uuidString.lowercased() + ".json")
    }

    struct MutationScope: Sendable {
        fileprivate let historyEpoch: UInt64
        fileprivate let journalEpoch: UInt64
    }

    func mutationScope() -> MutationScope {
        MutationScope(historyEpoch: historyEpoch, journalEpoch: journalEpoch)
    }

    private func validate(_ scope: MutationScope?) throws {
        guard let scope else { return }
        guard historyEpoch == scope.historyEpoch, journalEpoch == scope.journalEpoch else {
            throw CancellationError()
        }
    }

    func stageHistory(_ record: PTFeedbackLocalRecord, payloadHash: String, scope: MutationScope? = nil) throws {
        try validate(scope)
        guard try load()[record.feedbackID] == nil else { return }
        let url = journalURL(record.feedbackID)
        if let existing = try readIfPresent(at: url) {
            let old = try JSONDecoder().decode(PendingHistory.self, from: existing)
            guard old.record.feedbackID == record.feedbackID, old.payloadHash == payloadHash else {
                throw PTFeedbackError.storageFailure("Previous submission history requires reconciliation.")
            }
            return
        }
        try fileManager.createDirectory(at: journalDirectory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(PendingHistory(record: record, payloadHash: payloadHash))
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func reconcileHistory(feedbackID: UUID, payloadHash: String, scope: MutationScope? = nil) throws {
        try validate(scope)
        let url = journalURL(feedbackID)
        guard let pending = try readIfPresent(at: url) else { return }
        // If the status document already committed before process termination,
        // the journal is redundant even if removal failed the first time.
        if try load()[feedbackID] != nil {
            try fileManager.removeItem(at: url)
            return
        }
        let staged = try JSONDecoder().decode(PendingHistory.self, from: pending)
        guard staged.record.feedbackID == feedbackID, staged.payloadHash == payloadHash else {
            throw PTFeedbackError.storageFailure("Encrypted feedback history identity mismatch.")
        }
        try upsert(staged.record)
        try fileManager.removeItem(at: url)
    }

    func stagedHistoryIDs() throws -> [UUID] {
        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(at: journalDirectory, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return []
        }
        return urls.compactMap { url in
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  url.lastPathComponent == id.uuidString.lowercased() + ".json" else { return nil }
            return id
        }
    }

    struct RecoveryScope: Sendable {
        let ids: [UUID]
        let epoch: UInt64
    }

    func recoveryScope() throws -> RecoveryScope {
        RecoveryScope(ids: try stagedHistoryIDs(), epoch: journalEpoch)
    }

    // Capture only the single journal being recovered, not the whole
    // directory's contents. An old absence of ciphertext is never permission
    // to discard a replacement journal created under the same UUID.
    func recoveryIdentity(feedbackID: UUID, scope: RecoveryScope) throws -> Data? {
        guard journalEpoch == scope.epoch else { throw CancellationError() }
        return try readIfPresent(at: journalURL(feedbackID))
    }

    func recoverStagedHistory(feedbackID: UUID, payloadHash: String?, expectedJournal: Data, scope: RecoveryScope) throws {
        guard journalEpoch == scope.epoch,
              try readIfPresent(at: journalURL(feedbackID)) == expectedJournal else {
            throw CancellationError()
        }
        if let payloadHash {
            try reconcileHistory(feedbackID: feedbackID, payloadHash: payloadHash)
        } else {
            try discardStagedHistory(feedbackID: feedbackID)
        }
    }

    func discardStagedHistory(feedbackID: UUID, scope: MutationScope? = nil) throws {
        try validate(scope)
        let url = journalURL(feedbackID)
        try removeIfPresent(at: url)
    }

    func discardAllStagedHistory() throws {
        journalEpoch &+= 1
        try removeIfPresent(at: journalDirectory)
    }

    func contains(feedbackID: UUID) throws -> Bool {
        try load()[feedbackID] != nil
    }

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

    // Snapshot and validation live inside the storage actor, so a queued
    // commit cannot cross a local history deletion that already executed.
    struct RefreshScope: Sendable {
        let ids: [UUID]
        let epoch: UInt64
    }

    func refreshScope() throws -> RefreshScope {
        RefreshScope(ids: try feedbackIDs().sorted { $0.uuidString < $1.uuidString }, epoch: historyEpoch)
    }

    func apply(_ remote: [PTFeedbackRemoteStatus], scope: RefreshScope) throws -> [PTFeedbackStatusChange] {
        try Task.checkCancellation()
        guard historyEpoch == scope.epoch else { throw CancellationError() }
        let allowed = Set(scope.ids)
        return try applyAndCollectChanges(remote.filter { allowed.contains($0.feedbackID) })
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

        if values != cache {
            try persist(values)
            cache = values
        }
        return changes
    }

    public func removeAll() {
        // Keep the public API compatible, but never pretend the on-disk
        // history is empty if removing it fails.
        do { try removeAllPersisted() } catch { cache = nil }
    }

    func removeAllPersisted() throws {
        historyEpoch &+= 1
        // Invalidate cached state even if an intermediate deletion fails.
        cache = nil
        try discardAllStagedHistory()
        try removeIfPresent(at: fileURL)
        cache = [:]
    }

    private func load() throws -> [UUID: PTFeedbackLocalRecord] {
        if let cache { return cache }
        do {
            guard let data = try readIfPresent(at: fileURL) else {
                cache = [:]
                return [:]
            }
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

    // Only a genuine not-found result permits empty initialization or
    // successful idempotent removal. Protection and permission failures
    // must never turn an existing history into a new empty document.
    private func readIfPresent(at url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func removeIfPresent(at url: URL) throws {
        do { try fileManager.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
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
