//
//  PTFeedbackUploadQueue.swift
//  CrazyDashboard
//
//  Durable encrypted queue. Plaintext feedback is never written here.
//

import Foundation
import CryptoKit

public actor PTFeedbackUploadQueue {
    public static let shared = PTFeedbackUploadQueue()

    private struct StoredEnvelope: Codable, Sendable {
        let schemaVersion: Int
        let feedbackID: UUID
        let appBuild: String
        let cryptoVersion: Int
        let ephemeralPublicKey: Data
        let nonce: Data
        let tag: Data
        let payloadHash: String
        let payloadByteCount: Int
        let payloadFileName: String
        let createdAt: Date
        var retryCount: Int
        var lastError: String?
        var conflictBlocked: Bool? = nil
    }

    private let fileManager: FileManager
    private let directoryURL: URL

    public init(
        fileManager: FileManager = .default,
        directoryURL: URL? = nil
    ) {
        self.fileManager = fileManager

        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let base = fileManager.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? fileManager.temporaryDirectory

            self.directoryURL = base
                .appendingPathComponent(
                    "CrazyDashboard",
                    isDirectory: true
                )
                .appendingPathComponent(
                    "Feedback",
                    isDirectory: true
                )
                .appendingPathComponent(
                    "Queue",
                    isDirectory: true
                )
        }
    }

    @discardableResult
    public func enqueue(
        _ envelope: PTFeedbackEnvelope
    ) throws -> UUID {
        try ensureDirectory()
        recoverStagedEntries()

        let id = envelope.feedbackID
        let baseName = id.uuidString.lowercased()
        let payloadName = "\(baseName).bin"
        let metadataURL = directoryURL.appendingPathComponent(
            "\(baseName).json"
        )
        let queuePayloadURL = directoryURL.appendingPathComponent(
            payloadName
        )

        if let data = try PTFeedbackQueueTransaction.metadataIfPresent(metadataURL, fileManager: fileManager) {
            // A feedback UUID is an idempotency key. Keep the first committed
            // ciphertext even if the caller encrypted the same draft again.
            guard let existing = try? JSONDecoder().decode(StoredEnvelope.self, from: data),
                  existing.feedbackID == id, existing.payloadFileName == payloadName,
                  PTFeedbackQueueTransaction.validPayload(queuePayloadURL, bytes: existing.payloadByteCount,
                                                          hash: existing.payloadHash) else {
                throw PTFeedbackError.storageFailure("Existing encrypted feedback needs recovery.")
            }
            return id
        }

        try checkUncommittedState(feedbackID: id)
        let stored = StoredEnvelope(
            schemaVersion: envelope.schemaVersion,
            feedbackID: id,
            appBuild: envelope.appBuild,
            cryptoVersion: envelope.cryptoVersion,
            ephemeralPublicKey: envelope.ephemeralPublicKey,
            nonce: envelope.nonce,
            tag: envelope.tag,
            payloadHash: envelope.payloadHash,
            payloadByteCount: envelope.payloadByteCount,
            payloadFileName: payloadName,
            createdAt: Date(),
            retryCount: 0,
            lastError: nil
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(stored)
        try PTFeedbackQueueTransaction.commit(metadata: data, source: envelope.payloadFileURL,
                                              base: baseName, directory: directoryURL,
                                              bytes: envelope.payloadByteCount, hash: envelope.payloadHash,
                                              fileManager: fileManager)

        return id
    }

    // Read a single committed envelope identity for history recovery. A
    // malformed entry is not treated as absent, and never causes history to
    // be attached to a different ciphertext.
    func committedHash(feedbackID: UUID) throws -> String? {
        recoverStagedEntries()
        let base = feedbackID.uuidString.lowercased()
        let marker = directoryURL.appendingPathComponent(base + ".json")
        guard let metadata = try PTFeedbackQueueTransaction.metadataIfPresent(marker, fileManager: fileManager) else {
            // Only a truly absent or provably incomplete transaction may be
            // treated as uncommitted. An inaccessible file is not absence.
            try checkUncommittedState(feedbackID: feedbackID)
            return nil
        }
        let stored = try JSONDecoder().decode(StoredEnvelope.self, from: metadata)
        guard stored.feedbackID == feedbackID, stored.payloadFileName == base + ".bin",
              PTFeedbackQueueTransaction.validPayload(directoryURL.appendingPathComponent(stored.payloadFileName),
                                                      bytes: stored.payloadByteCount, hash: stored.payloadHash) else {
            throw PTFeedbackError.storageFailure("Invalid committed feedback entry.")
        }
        return stored.payloadHash
    }

    private func checkUncommittedState(feedbackID: UUID) throws {
        let base = feedbackID.uuidString.lowercased()
        let staged = directoryURL.appendingPathComponent(base + ".pending")
        let metadata = try PTFeedbackQueueTransaction.metadataIfPresent(staged, fileManager: fileManager)
        let item = try metadata.map { try JSONDecoder().decode(StoredEnvelope.self, from: $0) }
        if let item, item.feedbackID != feedbackID || item.payloadFileName != base + ".bin" {
            throw PTFeedbackError.storageFailure("Invalid staged feedback identity.")
        }
        try PTFeedbackQueueTransaction.requireReplaceableStage(
            base: base, directory: directoryURL,
            expectedBytes: item?.payloadByteCount, expectedHash: item?.payloadHash,
            fileManager: fileManager
        )
    }

    public func pending(
        limit: Int
    ) -> [PTFeedbackEnvelope] {
        recoverStagedEntries()
        guard let files = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }

        let decoder = JSONDecoder()

        let stored = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> StoredEnvelope? in
                guard let data = try? Data(contentsOf: url),
                      let item = try? decoder.decode(
                        StoredEnvelope.self,
                        from: data
                      ) else {
                    return nil
                }
                let base = item.feedbackID.uuidString.lowercased()
                guard url.lastPathComponent == base + ".json",
                      item.payloadFileName == base + ".bin",
                      item.conflictBlocked != true else { return nil }
                return item
            }
            .sorted { $0.createdAt < $1.createdAt }

        // A missing/corrupt old payload must not consume the entire upload batch.
        // Keep its metadata for diagnosis; do not delete evidence or upload a partial file.
        var result: [PTFeedbackEnvelope] = []
        for item in stored {
            let payloadURL = directoryURL.appendingPathComponent(
                item.payloadFileName
            )

            guard PTFeedbackQueueTransaction.validPayload(payloadURL, bytes: item.payloadByteCount,
                                                          hash: item.payloadHash) else { continue }

            result.append(PTFeedbackEnvelope(
                schemaVersion: item.schemaVersion,
                feedbackID: item.feedbackID,
                appBuild: item.appBuild,
                cryptoVersion: item.cryptoVersion,
                ephemeralPublicKey: item.ephemeralPublicKey,
                nonce: item.nonce,
                tag: item.tag,
                payloadHash: item.payloadHash,
                payloadByteCount: item.payloadByteCount,
                payloadFileURL: payloadURL
            ))
            if result.count >= max(1, limit) { break }
        }
        return result
    }

    public func markUploaded(
        feedbackID: UUID, matchingHash: String? = nil
    ) {
        guard matchesCurrentEntry(feedbackID, hash: matchingHash) else { return }
        let baseName = feedbackID.uuidString.lowercased()
        PTFeedbackQueueTransaction.removeCommitted(
            base: baseName, directory: directoryURL, fileManager: fileManager
        )
    }

    public func markFailed(
        feedbackID: UUID,
        error: Error,
        matchingHash: String? = nil
    ) {
        guard matchesCurrentEntry(feedbackID, hash: matchingHash) else { return }
        let baseName = feedbackID.uuidString.lowercased()
        let metadataURL = directoryURL.appendingPathComponent(
            "\(baseName).json"
        )

        guard let data = try? Data(contentsOf: metadataURL),
              var stored = try? JSONDecoder().decode(
                StoredEnvelope.self,
                from: data
              ) else {
            return
        }

        if stored.retryCount < Int.max { stored.retryCount += 1 }
        // Persist only a bounded error classification, not arbitrary server
        // descriptions that may contain identifiers or request details.
        stored.lastError = String(reflecting: type(of: error)).prefix(120).description
        if case .cloudDuplicateConflict? = error as? PTFeedbackError {
            stored.conflictBlocked = true
        }

        guard let updated = try? JSONEncoder().encode(stored) else {
            return
        }

        try? updated.write(
            to: metadataURL,
            options: .atomic
        )
    }

    public func pendingCount() -> Int {
        recoverStagedEntries()
        guard let files = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else {
            return 0
        }

        return files.filter {
            $0.pathExtension == "json"
        }.count
    }

    public func conflictCount() -> Int {
        guard let files = try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else { return 0 }
        return files.filter { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let item = try? JSONDecoder().decode(StoredEnvelope.self, from: data) else { return false }
            return item.conflictBlocked == true
        }.count
    }

    public func purgeAll() {
        try? purgeAllPersisted()
    }

    func purgeAllPersisted() throws {
        // A protected/inaccessible queue is not an empty queue.
        do { try fileManager.removeItem(at: directoryURL) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return }
    }

    private func matchesCurrentEntry(_ id: UUID, hash: String?) -> Bool {
        guard let hash else { return true }
        let url = directoryURL.appendingPathComponent(id.uuidString.lowercased() + ".json")
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(StoredEnvelope.self, from: data) else { return false }
        return stored.feedbackID == id && stored.payloadHash == hash
    }

    private func recoverStagedEntries() {
        guard let files = try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "pending" {
            guard let data = try? PTFeedbackQueueTransaction.metadataIfPresent(url, fileManager: fileManager),
                  let item = try? JSONDecoder().decode(StoredEnvelope.self, from: data) else { continue }
            let base = item.feedbackID.uuidString.lowercased()
            guard url.lastPathComponent == base + ".pending", item.payloadFileName == base + ".bin" else { continue }
            PTFeedbackQueueTransaction.recover(base: base, directory: directoryURL, bytes: item.payloadByteCount,
                                               hash: item.payloadHash, fileManager: fileManager)
        }
    }

    private func ensureDirectory() throws {
        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
        } catch {
            throw PTFeedbackError.storageFailure(
                error.localizedDescription
            )
        }
    }
}


// Shared local transaction mechanics for the two encrypted feedback queues.
// The final .json is the commit marker; staging metadata allows roll-forward
// after termination. No plaintext or new cloud fields are introduced.
nonisolated enum PTFeedbackQueueTransaction {
    // A missing entry is distinguished from protection, permission, IO and
    // unexpected file-type errors. No metadata symlinks are followed.
    static func regularFileSizeIfPresent(_ url: URL, fileManager: FileManager) throws -> Int? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try fileManager.attributesOfItem(atPath: url.path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue, size >= 0 else {
            throw PTFeedbackError.storageFailure("Unexpected encrypted queue file type.")
        }
        return size
    }

    static func metadataIfPresent(_ url: URL, fileManager: FileManager) throws -> Data? {
        guard try regularFileSizeIfPresent(url, fileManager: fileManager) != nil else { return nil }
        return try Data(contentsOf: url)
    }

    static func validPayload(_ url: URL, bytes: Int, hash: String) -> Bool {
        (try? validatePayload(url, bytes: bytes, hash: hash, fileManager: .default)) == true
    }

    // A known mismatch is false; unreadable bytes throw. For retry
    // decisions a protected file must never be classified as corrupt.
    static func validatePayload(_ url: URL, bytes: Int, hash: String, fileManager: FileManager) throws -> Bool {
        guard bytes >= 0, let size = try regularFileSizeIfPresent(url, fileManager: fileManager) else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard size == bytes else { return false }
        var digest = SHA256()
        var count = 0
        while let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            guard data.count <= bytes - count else { return false }
            count += data.count
            digest.update(data: data)
        }
        let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
        return count == bytes && actual == hash.lowercased()
    }

    static func requireReplaceableStage(base: String, directory: URL,
                                        expectedBytes: Int?, expectedHash: String?,
                                        fileManager: FileManager) throws {
        let payload = directory.appendingPathComponent(base + ".bin")
        let staging = directory.appendingPathComponent(base + ".staging")
        // A published ciphertext without its marker can represent a failed
        // rename or deletion. Preserve it for explicit recovery/purge.
        guard try regularFileSizeIfPresent(payload, fileManager: fileManager) == nil else {
            throw PTFeedbackError.storageFailure("Encrypted feedback payload requires recovery.")
        }
        guard try regularFileSizeIfPresent(staging, fileManager: fileManager) != nil else { return }
        guard let expectedBytes, expectedBytes >= 0, let expectedHash,
              !expectedHash.isEmpty else {
            throw PTFeedbackError.storageFailure("Encrypted feedback staging identity requires recovery.")
        }
        // A readable, incomplete staging file may be retried. A complete
        // staged ciphertext must retain the original idempotency identity.
        guard try !validatePayload(staging, bytes: expectedBytes, hash: expectedHash, fileManager: fileManager) else {
            throw PTFeedbackError.storageFailure("Complete staged feedback requires recovery.")
        }
    }

    static func removeCommitted(base: String, directory: URL, fileManager: FileManager) {
        let marker = directory.appendingPathComponent(base + ".json")
        do {
            // Do not delete ciphertext if removal of its commit marker fails.
            if try regularFileSizeIfPresent(marker, fileManager: fileManager) != nil {
                try fileManager.removeItem(at: marker)
            }
            let payload = directory.appendingPathComponent(base + ".bin")
            if try regularFileSizeIfPresent(payload, fileManager: fileManager) != nil {
                try fileManager.removeItem(at: payload)
            }
        } catch {
            // Keep any remaining transaction bytes for retry or explicit purge.
        }
    }

    static func commit(metadata: Data, source: URL, base: String, directory: URL,
                       bytes: Int, hash: String, fileManager: FileManager) throws {
        let marker = directory.appendingPathComponent(base + ".json")
        let payload = directory.appendingPathComponent(base + ".bin")
        let stagedMarker = directory.appendingPathComponent(base + ".pending")
        let stagedPayload = directory.appendingPathComponent(base + ".staging")
        guard try regularFileSizeIfPresent(marker, fileManager: fileManager) == nil,
              try regularFileSizeIfPresent(payload, fileManager: fileManager) == nil else {
            throw PTFeedbackError.storageFailure("Existing feedback entry must not be overwritten.")
        }
        // Caller has verified that the staging identity is incomplete.
        // Never remove a published payload to retry a failed commit.
        for url in [stagedMarker, stagedPayload] {
            if try regularFileSizeIfPresent(url, fileManager: fileManager) != nil {
                try fileManager.removeItem(at: url)
            }
        }
        try metadata.write(to: stagedMarker, options: .atomic)
        try fileManager.copyItem(at: source, to: stagedPayload)
        guard validPayload(stagedPayload, bytes: bytes, hash: hash) else {
            throw PTFeedbackError.storageFailure("Invalid encrypted feedback payload.")
        }
        try fileManager.moveItem(at: stagedPayload, to: payload)
        try fileManager.moveItem(at: stagedMarker, to: marker)
    }

    static func recover(base: String, directory: URL, bytes: Int, hash: String, fileManager: FileManager) {
        let marker = directory.appendingPathComponent(base + ".json")
        let payload = directory.appendingPathComponent(base + ".bin")
        let stagedMarker = directory.appendingPathComponent(base + ".pending")
        let stagedPayload = directory.appendingPathComponent(base + ".staging")
        do {
            guard try regularFileSizeIfPresent(marker, fileManager: fileManager) == nil,
                  try regularFileSizeIfPresent(stagedMarker, fileManager: fileManager) != nil else { return }
            if try !validatePayload(payload, bytes: bytes, hash: hash, fileManager: fileManager) {
                guard try regularFileSizeIfPresent(payload, fileManager: fileManager) == nil,
                      try validatePayload(stagedPayload, bytes: bytes, hash: hash, fileManager: fileManager) else { return }
                try fileManager.moveItem(at: stagedPayload, to: payload)
            }
            try fileManager.moveItem(at: stagedMarker, to: marker)
        } catch {
            // Leave the staged files available for the next recovery attempt.
        }
    }
}
