//
//  PTFeedbackAttachmentQueue.swift
//  CrazyDashboard
//

import Foundation

public actor PTFeedbackAttachmentQueue {
    public static let shared = PTFeedbackAttachmentQueue()

    private struct Stored: Codable, Sendable {
        let attachmentID: UUID
        let feedbackID: UUID
        let kind: PTFeedbackAttachmentKind
        let mimeType: String
        let cryptoVersion: Int
        let ephemeralPublicKey: Data
        let nonce: Data
        let tag: Data
        let payloadHash: String
        let payloadByteCount: Int
        let fileName: String
        let createdAt: Date
        var conflictBlocked: Bool? = nil
    }

    private let fm = FileManager.default
    private let directory: URL

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let fileManager = FileManager.default
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directory = base
                .appendingPathComponent("CrazyDashboard", isDirectory: true)
                .appendingPathComponent("Feedback", isDirectory: true)
                .appendingPathComponent("AttachmentQueue", isDirectory: true)
        }
    }

    public func enqueue(_ envelope: PTFeedbackAttachmentEnvelope) throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        recoverStagedEntries()
        let base = envelope.attachmentID.uuidString.lowercased()
        let fileName = base + ".bin"
        let target = directory.appendingPathComponent(fileName)
        let marker = directory.appendingPathComponent(base + ".json")
        if let data = try PTFeedbackQueueTransaction.metadataIfPresent(marker, fileManager: fm) {
            guard let existing = try? JSONDecoder().decode(Stored.self, from: data),
                  existing.attachmentID == envelope.attachmentID,
                  existing.feedbackID == envelope.feedbackID, existing.fileName == fileName,
                  PTFeedbackQueueTransaction.validPayload(target, bytes: existing.payloadByteCount,
                                                          hash: existing.payloadHash) else {
                throw PTFeedbackError.storageFailure("Existing encrypted attachment needs recovery.")
            }
            return
        }
        let staged = directory.appendingPathComponent(base + ".pending")
        let metadata = try PTFeedbackQueueTransaction.metadataIfPresent(staged, fileManager: fm)
        let pending = try metadata.map { try JSONDecoder().decode(Stored.self, from: $0) }
        if let pending, pending.attachmentID != envelope.attachmentID ||
            pending.feedbackID != envelope.feedbackID || pending.fileName != fileName {
            throw PTFeedbackError.storageFailure("Invalid staged attachment identity.")
        }
        try PTFeedbackQueueTransaction.requireReplaceableStage(
            base: base, directory: directory,
            expectedBytes: pending?.payloadByteCount, expectedHash: pending?.payloadHash, fileManager: fm
        )
        let stored = Stored(
            attachmentID: envelope.attachmentID,
            feedbackID: envelope.feedbackID,
            kind: envelope.kind,
            mimeType: envelope.mimeType,
            cryptoVersion: envelope.cryptoVersion,
            ephemeralPublicKey: envelope.ephemeralPublicKey,
            nonce: envelope.nonce,
            tag: envelope.tag,
            payloadHash: envelope.payloadHash,
            payloadByteCount: envelope.payloadByteCount,
            fileName: fileName,
            createdAt: Date()
        )
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try PTFeedbackQueueTransaction.commit(metadata: encoder.encode(stored), source: envelope.payloadFileURL,
                                              base: base, directory: directory, bytes: envelope.payloadByteCount,
                                              hash: envelope.payloadHash, fileManager: fm)
    }

    public func pending(limit: Int = 8) -> [PTFeedbackAttachmentEnvelope] {
        recoverStagedEntries()
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        let values = urls.filter { $0.pathExtension == "json" }
            .compactMap { url -> Stored? in
                guard let data = try? Data(contentsOf: url),
                      let item = try? decoder.decode(Stored.self, from: data) else { return nil }
                let base = item.attachmentID.uuidString.lowercased()
                guard url.lastPathComponent == base + ".json",
                      item.fileName == base + ".bin", item.conflictBlocked != true else { return nil }
                return item
            }
            .sorted { $0.createdAt < $1.createdAt }
        var result: [PTFeedbackAttachmentEnvelope] = []
        for item in values {
            let file = directory.appendingPathComponent(item.fileName)
            guard PTFeedbackQueueTransaction.validPayload(file, bytes: item.payloadByteCount,
                                                          hash: item.payloadHash) else { continue }
            result.append(.init(
                attachmentID: item.attachmentID,
                feedbackID: item.feedbackID,
                kind: item.kind,
                mimeType: item.mimeType,
                cryptoVersion: item.cryptoVersion,
                ephemeralPublicKey: item.ephemeralPublicKey,
                nonce: item.nonce,
                tag: item.tag,
                payloadHash: item.payloadHash,
                payloadByteCount: item.payloadByteCount,
                payloadFileURL: file
            ))
            if result.count >= max(1, limit) { break }
        }
        return result
    }

    public func remove(attachmentID: UUID, matchingHash: String? = nil) {
        let base = attachmentID.uuidString.lowercased()
        if let matchingHash {
            let marker = directory.appendingPathComponent(base + ".json")
            guard let data = try? Data(contentsOf: marker),
                  let stored = try? JSONDecoder().decode(Stored.self, from: data),
                  stored.attachmentID == attachmentID, stored.payloadHash == matchingHash else { return }
        }
        PTFeedbackQueueTransaction.removeCommitted(base: base, directory: directory, fileManager: fm)
    }

    func markConflict(attachmentID: UUID, matchingHash: String) {
        let marker = directory.appendingPathComponent(attachmentID.uuidString.lowercased() + ".json")
        guard let data = try? Data(contentsOf: marker),
              var item = try? JSONDecoder().decode(Stored.self, from: data),
              item.attachmentID == attachmentID, item.payloadHash == matchingHash else { return }
        item.conflictBlocked = true
        if let updated = try? JSONEncoder().encode(item) { try? updated.write(to: marker, options: .atomic) }
    }

    public func conflictCount() -> Int {
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return 0 }
        return urls.filter { url in
            guard url.pathExtension == "json", let data = try? Data(contentsOf: url),
                  let item = try? JSONDecoder().decode(Stored.self, from: data) else { return false }
            return item.conflictBlocked == true
        }.count
    }

    public func purgeAll() {
        try? purgeAllPersisted()
    }

    func purgeAllPersisted() throws {
        do { try fm.removeItem(at: directory) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return }
    }

    private func recoverStagedEntries() {
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "pending" {
            guard let data = try? PTFeedbackQueueTransaction.metadataIfPresent(url, fileManager: fm),
                  let item = try? JSONDecoder().decode(Stored.self, from: data) else { continue }
            let base = item.attachmentID.uuidString.lowercased()
            guard url.lastPathComponent == base + ".pending", item.fileName == base + ".bin" else { continue }
            PTFeedbackQueueTransaction.recover(base: base, directory: directory, bytes: item.payloadByteCount,
                                               hash: item.payloadHash, fileManager: fm)
        }
    }

    public func pendingCount() -> Int {
        recoverStagedEntries()
        return (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.count) ?? 0
    }
}
