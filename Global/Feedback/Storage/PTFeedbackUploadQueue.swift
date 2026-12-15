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

        if fileManager.fileExists(atPath: metadataURL.path) {
            // A feedback UUID is an idempotency key. Keep the first committed
            // ciphertext even if the caller encrypted the same draft again.
            guard let data = try? Data(contentsOf: metadataURL),
                  let existing = try? JSONDecoder().decode(StoredEnvelope.self, from: data),
                  existing.feedbackID == id, existing.payloadFileName == payloadName,
                  PTFeedbackQueueTransaction.validPayload(queuePayloadURL, bytes: existing.payloadByteCount,
                                                          hash: existing.payloadHash) else {
                throw PTFeedbackError.storageFailure("Existing encrypted feedback needs recovery.")
            }
            return id
        }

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
        guard fileManager.fileExists(atPath: marker.path) else {
            // A complete staged ciphertext whose commit marker could not be
            // moved is recoverable, not absent. Keep its local history journal.
            let staged = directoryURL.appendingPathComponent(base + ".pending")
            if let data = try? Data(contentsOf: staged),
               let item = try? JSONDecoder().decode(StoredEnvelope.self, from: data),
               item.feedbackID == feedbackID, item.payloadFileName == base + ".bin",
               [base + ".bin", base + ".staging"].contains(where: {
                   PTFeedbackQueueTransaction.validPayload(directoryURL.appendingPathComponent($0),
                                                           bytes: item.payloadByteCount, hash: item.payloadHash)
               }) {
                throw PTFeedbackError.storageFailure("Committed feedback marker requires recovery.")
            }
            return nil
        }
        let stored = try JSONDecoder().decode(StoredEnvelope.self, from: Data(contentsOf: marker))
        guard stored.feedbackID == feedbackID, stored.payloadFileName == base + ".bin",
              PTFeedbackQueueTransaction.validPayload(directoryURL.appendingPathComponent(stored.payloadFileName),
                                                      bytes: stored.payloadByteCount, hash: stored.payloadHash) else {
            throw PTFeedbackError.storageFailure("Invalid committed feedback entry.")
        }
        return stored.payloadHash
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
        try? fileManager.removeItem(
            at: directoryURL.appendingPathComponent("\(baseName).json")
        )
        try? fileManager.removeItem(
            at: directoryURL.appendingPathComponent("\(baseName).bin")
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
            guard let data = try? Data(contentsOf: url),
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
    static func validPayload(_ url: URL, bytes: Int, hash: String) -> Bool {
        guard bytes >= 0,
              let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              attributes.fileSize == bytes,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        do {
            var digest = SHA256()
            var count = 0
            while let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty {
                guard data.count <= bytes - count else { return false }
                count += data.count
                digest.update(data: data)
            }
            let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
            return count == bytes && actual == hash.lowercased()
        } catch { return false }
    }

    static func commit(metadata: Data, source: URL, base: String, directory: URL,
                       bytes: Int, hash: String, fileManager: FileManager) throws {
        let marker = directory.appendingPathComponent(base + ".json")
        let payload = directory.appendingPathComponent(base + ".bin")
        let stagedMarker = directory.appendingPathComponent(base + ".pending")
        let stagedPayload = directory.appendingPathComponent(base + ".staging")
        guard !fileManager.fileExists(atPath: marker.path) else {
            throw PTFeedbackError.storageFailure("Existing feedback entry must not be overwritten.")
        }
        // A valid staged entry is recovered before commit by the caller.
        // Any remaining files here belong to an uncommitted attempt.
        for url in [stagedMarker, stagedPayload, payload] where fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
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
        guard !fileManager.fileExists(atPath: marker.path) else { return }
        let payload = directory.appendingPathComponent(base + ".bin")
        let stagedMarker = directory.appendingPathComponent(base + ".pending")
        let stagedPayload = directory.appendingPathComponent(base + ".staging")
        do {
            if !validPayload(payload, bytes: bytes, hash: hash) {
                guard !fileManager.fileExists(atPath: payload.path),
                      validPayload(stagedPayload, bytes: bytes, hash: hash) else { return }
                try fileManager.moveItem(at: stagedPayload, to: payload)
            }
            try fileManager.moveItem(at: stagedMarker, to: marker)
        } catch {
            // Leave the staged files available for the next recovery attempt.
        }
    }
}
