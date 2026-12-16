//
//  PTRidePhotoGallery.swift
//  CrazyDashboard
//
//  EN: Privacy-friendly ride photos using PHPicker and app-private files.
//  ES: Fotos de ruta respetuosas con la privacidad mediante PHPicker y archivos privados de la app.
//  中文：使用 PHPicker 和 App 私有文件保存骑行照片，避免不必要的照片库权限。
//

import ImageIO
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import PooTools
import SnapKit

nonisolated public struct PTRidePhotoAttachment: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let tripID: String
    public let fileName: String
    public let localFileName: String
    public let byteCount: Int
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        tripID: String,
        fileName: String,
        localFileName: String,
        byteCount: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.tripID = tripID
        self.fileName = fileName
        self.localFileName = localFileName
        self.byteCount = byteCount
        self.createdAt = createdAt
    }
}

nonisolated public enum PTRidePhotoError: Error, LocalizedError, Equatable, Sendable {
    case emptyFile
    case fileTooLarge(maximumBytes: Int)
    case storageUnavailable
    case photoNotFound

    public var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "照片文件为空"
        case let .fileTooLarge(maximumBytes):
            return "照片超过大小限制（\(maximumBytes) bytes）"
        case .storageUnavailable:
            return "骑行照片目录不可用"
        case .photoNotFound:
            return "找不到骑行照片"
        }
    }
}

// EN: Photo files remain private to this device and are bounded to keep ride history responsive.
// ES: Las fotos permanecen privadas en este dispositivo y tienen un límite para mantener ágil el historial.
// 中文：照片只保存在本机私有目录，并设置大小和数量上限，避免拖慢行程历史。
@MainActor
public final class PTRidePhotoAttachmentStore {
    public static let shared = PTRidePhotoAttachmentStore()
    public nonisolated static let maximumFileSize = 15 * 1024 * 1024
    public static let maximumRecordCount = 1_000

    private static let metadataKey = "PTRidePhotoAttachmentStore.v1"
    private let userDefaults: UserDefaults
    private let fileManager: FileManager
    private let storageDirectory: URL
    public private(set) var attachments: [PTRidePhotoAttachment]
    public private(set) var metadataReadable = true
    private var stagingRecoveryTask: Task<Void, Never>?
    public var isRecoveringAttachments: Bool { stagingRecoveryTask != nil }

    public init(
        userDefaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        storageDirectory: URL? = nil
    ) {
        self.userDefaults = userDefaults
        self.fileManager = fileManager
        self.storageDirectory = storageDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PTRidePhotos", isDirectory: true)
        self.attachments = []
        load()
        try? fileManager.createDirectory(at: self.storageDirectory, withIntermediateDirectories: true)
        let directory = self.storageDirectory
        let readable = metadataReadable
        let persistedIDs = Set(attachments.map(\.id))
        stagingRecoveryTask = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .utility) {
                PTLocalAttachmentStaging.recoverExpired(in: directory, kind: .ridePhoto)
                guard readable, !Task.isCancelled else { return [] as [PTRidePhotoAttachment] }
                return PTLocalAttachmentStaging.readJournals(in: directory, kind: .ridePhoto, as: PTRidePhotoAttachment.self)
            }
            let entries = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self else { return }
            if self.metadataReadable { self.recoverImports(entries, persistedIDs: persistedIDs) }
            self.stagingRecoveryTask = nil
            // Even an empty recovery scan is a terminal loading state.
            NotificationCenter.default.post(name: PTLocalAttachmentStaging.didRecover, object: self)
        }
    }

    deinit { stagingRecoveryTask?.cancel() }

    public func attachments(for tripID: String) -> [PTRidePhotoAttachment] {
        attachments
            .filter { $0.tripID == tripID }
            .sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func add(
        data: Data,
        fileName: String,
        tripID: String
    ) throws -> PTRidePhotoAttachment {
        guard metadataReadable else { throw PTRidePhotoError.storageUnavailable }
        guard !data.isEmpty else { throw PTRidePhotoError.emptyFile }
        guard data.count <= Self.maximumFileSize else {
            throw PTRidePhotoError.fileTooLarge(maximumBytes: Self.maximumFileSize)
        }
        guard !tripID.isEmpty else { throw PTRidePhotoError.storageUnavailable }
        try ensureStorageDirectory()

        let id = UUID()
        let cleanedName = Self.sanitizedFileName(fileName)
        let localFileName = "\(id.uuidString)-\(cleanedName)"
        let fileURL = storageDirectory.appendingPathComponent(localFileName)
        let attachment = PTRidePhotoAttachment(
            id: id,
            tripID: tripID,
            fileName: cleanedName,
            localFileName: localFileName,
            byteCount: data.count
        )
        let staging = PTLocalAttachmentStaging.url(in: storageDirectory, id: id, kind: .ridePhoto)
        var ownsStaging = false
        var ownsJournal = false
        var ownsFinal = false
        defer { if ownsStaging { try? fileManager.removeItem(at: staging) } }
        do {
            try data.write(to: staging, options: .withoutOverwriting)
            ownsStaging = true
            guard try !PTLocalAttachmentStaging.regularFileExists(at: fileURL, manager: fileManager) else {
                throw PTRidePhotoError.storageUnavailable
            }
            try PTLocalAttachmentStaging.writeJournal(attachment, id: id, in: storageDirectory, kind: .ridePhoto)
            ownsJournal = true
            try fileManager.moveItem(at: staging, to: fileURL)
            ownsStaging = false
            ownsFinal = true
            try commitNewAttachment(attachment)
        } catch {
            discardUnpublished(attachment, ownsJournal: ownsJournal, ownsFinal: ownsFinal)
            throw PTRidePhotoError.storageUnavailable
        }
        return attachment
    }

    // The file is committed first; only publish metadata after a successful
    // write and after the importing owner has not been cancelled.
    @discardableResult
    public func addSelectedJPEG(data: Data, fileName: String, tripID: String) async throws -> PTRidePhotoAttachment {
        try Task.checkCancellation()
        guard metadataReadable else { throw PTRidePhotoError.storageUnavailable }
        guard !data.isEmpty else { throw PTRidePhotoError.emptyFile }
        guard data.count <= Self.maximumFileSize else {
            throw PTRidePhotoError.fileTooLarge(maximumBytes: Self.maximumFileSize)
        }
        guard !tripID.isEmpty else { throw PTRidePhotoError.storageUnavailable }
        let id = UUID()
        let cleanedName = Self.sanitizedFileName(fileName)
        let localFileName = "\(id.uuidString)-\(cleanedName)"
        let directory = storageDirectory
        let url = directory.appendingPathComponent(localFileName)
        let staging = PTLocalAttachmentStaging.url(in: directory, id: id, kind: .ridePhoto)
        let attachment = PTRidePhotoAttachment(id: id, tripID: tripID, fileName: cleanedName,
                                               localFileName: localFileName, byteCount: data.count)
        var ownsStaging = false
        var ownsJournal = false
        var ownsFinal = false
        defer { if ownsStaging { try? fileManager.removeItem(at: staging) } }
        do {
            try await PTOrdinaryAttachmentIO.shared.perform {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: staging, options: .withoutOverwriting)
            }
            ownsStaging = true
            try Task.checkCancellation()
            guard try !PTLocalAttachmentStaging.regularFileExists(at: url, manager: fileManager) else {
                throw PTRidePhotoError.storageUnavailable
            }
            // The journal precedes the final rename; keep it until a later
            // startup sees the metadata persisted, not merely set in memory.
            try PTLocalAttachmentStaging.writeJournal(attachment, id: id, in: directory, kind: .ridePhoto)
            ownsJournal = true
            try fileManager.moveItem(at: staging, to: url)
            ownsStaging = false
            ownsFinal = true
            try commitNewAttachment(attachment)
        } catch {
            // Only remove files this request successfully created. An
            // unsuccessful exclusive write may belong to another request.
            discardUnpublished(attachment, ownsJournal: ownsJournal, ownsFinal: ownsFinal)
            throw error
        }
        return attachment
    }

    // A thumbnail request snapshots only the logical store identity here.
    // Path resolution and filesystem validation belong to the IO actor.
    func thumbnailDirectory(for attachment: PTRidePhotoAttachment) -> URL? {
        guard attachments.first(where: { $0.id == attachment.id && $0.tripID == attachment.tripID }) == attachment,
              attachments.lazy.filter({ $0.id == attachment.id }).prefix(2).count == 1 else { return nil }
        return storageDirectory
    }

    public func fileURL(for attachment: PTRidePhotoAttachment) -> URL? {
        guard let current = attachments.first(where: { $0.id == attachment.id && $0.tripID == attachment.tripID }),
              current == attachment,
              attachments.lazy.filter({ $0.id == attachment.id }).prefix(2).count == 1,
              let url = safeFileURL(for: current) else { return nil }
        guard let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink == false,
              attributes.fileSize == current.byteCount else { return nil }
        return url
    }

    public func delete(_ attachment: PTRidePhotoAttachment) throws {
        guard metadataReadable else { throw PTRidePhotoError.storageUnavailable }
        guard let index = attachments.firstIndex(where: { $0.id == attachment.id && $0.tripID == attachment.tripID }),
              let url = safeFileURL(for: attachments[index]) else {
            throw PTRidePhotoError.photoNotFound
        }
        let stored = attachments[index]
        guard stored == attachment,
              !attachments.indices.contains(where: { $0 != index && attachments[$0].id == stored.id }) else {
            throw PTRidePhotoError.storageUnavailable
        }
        let sharedFile = attachments.indices.contains { $0 != index && attachments[$0].localFileName == stored.localFileName }
        // Do not interpret permission/protection errors as file absence.
        let exists = try PTLocalAttachmentStaging.regularFileExists(at: url, manager: fileManager)
        try PTLocalAttachmentStaging.removeJournal(id: stored.id, in: storageDirectory, kind: .ridePhoto)
        if !sharedFile, exists {
            try fileManager.removeItem(at: url)
        }
        attachments.remove(at: index)
        persist()
    }
}

private extension PTRidePhotoAttachmentStore {
    func safeFileURL(for attachment: PTRidePhotoAttachment) -> URL? {
        let name = attachment.localFileName
        guard !name.contains("/"), !name.contains("\\"),
              name.lowercased().hasPrefix(attachment.id.uuidString.lowercased() + "-") else { return nil }
        let root = storageDirectory.resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(name)
        guard url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == root.path,
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
        return url
    }

    func load() {
        guard let stored = userDefaults.object(forKey: Self.metadataKey) else { return }
        guard let data = stored as? Data,
              let values = try? JSONDecoder().decode([PTRidePhotoAttachment].self, from: data) else {
            // Do not overwrite unreadable legacy metadata with an empty list.
            metadataReadable = false
            return
        }
        // Preserve records even if their file is temporarily inaccessible.
        // fileURL(for:) checks availability at the point of use.
        attachments = values
    }

    func persist() {
        guard metadataReadable, let data = try? JSONEncoder().encode(attachments) else { return }
        userDefaults.set(data, forKey: Self.metadataKey)
    }

    func commitNewAttachment(_ attachment: PTRidePhotoAttachment) throws {
        // Retain the existing oldest-first count cap, but do not silently
        // discard a record when the filesystem refuses to remove its file.
        // If already at capacity, reject the new item on failure.
        // A legacy over-cap store requires deliberate user cleanup; one
        // import must not partially evict several historical photos.
        guard attachments.count <= Self.maximumRecordCount else {
            throw PTRidePhotoError.storageUnavailable
        }
        if attachments.count == Self.maximumRecordCount {
            guard let oldest = attachments.indices.min(by: {
                attachments[$0].createdAt < attachments[$1].createdAt
            }), let url = safeFileURL(for: attachments[oldest]) else {
                throw PTRidePhotoError.storageUnavailable
            }
            // A duplicate legacy reference must not delete another record's file.
            guard !attachments.indices.contains(where: {
                $0 != oldest && (attachments[$0].localFileName == attachments[oldest].localFileName || attachments[$0].id == attachments[oldest].id)
            }) else {
                throw PTRidePhotoError.storageUnavailable
            }
            do {
                guard try PTLocalAttachmentStaging.regularFileExists(at: url, manager: fileManager) else {
                    throw PTRidePhotoError.photoNotFound
                }
                try PTLocalAttachmentStaging.removeJournal(id: attachments[oldest].id, in: storageDirectory, kind: .ridePhoto)
                try fileManager.removeItem(at: url)
            } catch {
                throw PTRidePhotoError.storageUnavailable
            }
            attachments.remove(at: oldest)
            persist()
        }
        attachments.append(attachment)
        persist()
    }

    func discardUnpublished(_ attachment: PTRidePhotoAttachment, ownsJournal: Bool, ownsFinal: Bool) {
        if ownsJournal {
            try? PTLocalAttachmentStaging.removeJournal(id: attachment.id, in: storageDirectory, kind: .ridePhoto)
        }
        guard ownsFinal, !attachments.contains(where: { $0.localFileName == attachment.localFileName }),
              let url = safeFileURL(for: attachment) else { return }
        if (try? PTLocalAttachmentStaging.regularFileExists(at: url, manager: fileManager)) == true {
            try? fileManager.removeItem(at: url)
        }
    }

    func recoverImports(_ entries: [PTRidePhotoAttachment], persistedIDs: Set<UUID>) {
        var didRecover = false
        for entry in entries {
            guard PTLocalAttachmentStaging.hasJournal(id: entry.id, in: storageDirectory, kind: .ridePhoto),
                  entry.localFileName.hasPrefix(entry.id.uuidString + "-"),
                  !entry.tripID.isEmpty, entry.byteCount > 0, entry.byteCount <= Self.maximumFileSize,
                  let url = safeFileURL(for: entry) else { continue }
            if let existing = attachments.first(where: { $0.id == entry.id }) {
                if existing == entry, persistedIDs.contains(entry.id) {
                    try? PTLocalAttachmentStaging.removeJournal(id: entry.id, in: storageDirectory, kind: .ridePhoto)
                }
                continue
            }
            guard attachments.count < Self.maximumRecordCount,
                  !attachments.contains(where: { $0.localFileName == entry.localFileName }),
                  PTLocalAttachmentStaging.matchesFile(url, byteCount: entry.byteCount) else { continue }
            // Never evict existing photos during recovery. A full store leaves
            // the marked file intact for a later recovery attempt.
            attachments.append(entry)
            didRecover = true
        }
        if didRecover {
            persist()
        }
    }

    func ensureStorageDirectory() throws {
        do {
            try fileManager.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        } catch {
            throw PTRidePhotoError.storageUnavailable
        }
    }

    static func sanitizedFileName(_ value: String) -> String {
        let name = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        let fallback = "ride-photo.jpg"
        return String((name.isEmpty ? fallback : name).prefix(120))
    }
}

// Shared by local garage documents and ride-photo imports. Only an explicit,
// app-owned, unpublished staging filename is eligible for recovery. Final
// attachment files and unknown legacy files are never removed by this pass.
nonisolated enum PTLocalAttachmentStaging {
    static let didRecover = Notification.Name("CrazyDashboard.LocalAttachmentDidRecover")
    enum Kind: String, Sendable {
        case ridePhoto = ".ridephoto"
        case garageDocument = ".garagedoc"
    }

    static func url(in directory: URL, id: UUID, kind: Kind) -> URL {
        directory.appendingPathComponent(".pending-" + id.uuidString + kind.rawValue)
    }

    private static func journalURL(in directory: URL, id: UUID, kind: Kind) -> URL {
        directory.appendingPathComponent(".commit-" + id.uuidString + kind.rawValue + ".json")
    }

    static func writeJournal<T: Encodable>(_ record: T, id: UUID, in directory: URL, kind: Kind) throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= 64 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        // Publish a complete marker by exclusive rename, never overwrite
        // an existing marker. An interrupted temporary write is not a marker.
        let temporary = url(in: directory, id: UUID(), kind: kind)
        try data.write(to: temporary, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.moveItem(at: temporary, to: journalURL(in: directory, id: id, kind: kind))
    }

    static func hasJournal(id: UUID, in directory: URL, kind: Kind) -> Bool {
        let url = journalURL(in: directory, id: id, kind: kind)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink == false
    }

    static func removeJournal(id: UUID, in directory: URL, kind: Kind) throws {
        let url = journalURL(in: directory, id: id, kind: kind)
        let manager = FileManager.default
        guard try regularFileExists(at: url, manager: manager) else { return }
        try manager.removeItem(at: url)
    }

    // A missing file is different from a temporarily inaccessible file.
    // Verify the parent exists and reject directories/symlinks before a
    // caller removes anything. Never use fileExists as a deletion gate.
    static func regularFileExists(at url: URL, manager: FileManager) throws -> Bool {
        let parent = try manager.attributesOfItem(atPath: url.deletingLastPathComponent().path)
        guard parent[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileReadCorruptFile)
        }
        do {
            let attributes = try manager.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
    }

    static func matchesFile(_ url: URL, byteCount: Int) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink == false && values.fileSize == byteCount
    }

    static func readJournals<T: Decodable & Identifiable & Sendable>(
        in directory: URL, kind: Kind, as type: T.Type
    ) -> [T] where T.ID == UUID {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants, .skipsPackageDescendants]) else { return [] }
        var result: [T] = []
        for case let url as URL in entries {
            guard !Task.isCancelled else { return [] }
            let name = url.lastPathComponent
            let suffix = kind.rawValue + ".json"
            guard name.hasPrefix(".commit-"), name.hasSuffix(suffix),
                  name.count == 8 + 36 + suffix.count,
                  let id = UUID(uuidString: String(name.dropFirst(8).dropLast(suffix.count))),
                  url.deletingLastPathComponent().standardizedFileURL.path == root.path,
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let count = values.fileSize, count > 0, count <= 64 * 1024,
                  let handle = try? FileHandle(forReadingFrom: url) else { continue }
            let data = try? handle.read(upToCount: 64 * 1024 + 1)
            try? handle.close()
            guard let data, data.count == count,
                  let record = try? JSONDecoder().decode(type, from: data), record.id == id else { continue }
            result.append(record)
            if result.count >= 2_000 { break }
        }
        return result
    }

    static func recoverExpired(in directory: URL, kind: Kind) {
        let manager = FileManager.default
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = manager.enumerator(at: root, includingPropertiesForKeys: keys,
                                               options: [.skipsSubdirectoryDescendants, .skipsPackageDescendants]) else { return }
        let prefix = ".pending-"
        let suffix = kind.rawValue
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for case let entry as URL in entries {
            guard !Task.isCancelled else { return }
            let name = entry.lastPathComponent
            guard name.count == prefix.count + 36 + suffix.count,
                  name.hasPrefix(prefix), name.hasSuffix(suffix),
                  UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(suffix.count))) != nil,
                  entry.deletingLastPathComponent().standardizedFileURL.path == root.path,
                  let values = try? entry.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let modified = values.contentModificationDate, modified < cutoff else { continue }
            try? manager.removeItem(at: entry)
        }
    }
}

// Bounded physical IO for user-selected ordinary attachments. A cancelled
// queued operation is removed immediately; an admitted operation retains the
// physical slot until Foundation returns. A successful exclusive staging
// write must still report success to its caller for ownership/cleanup.
// Selected attachments and read-only reports have independent lanes.
// Never use this executor for vehicle recording or a provider-scoped URL.
nonisolated enum PTOrdinaryAttachmentIOError: LocalizedError, Sendable {
    case busy

    var errorDescription: String? {
        NSLocalizedString("Operation is busy. Please try again.", comment: "Ordinary IO admission")
    }
}

actor PTOrdinaryAttachmentIO {
    static let shared = PTOrdinaryAttachmentIO()
    static let reports = PTOrdinaryAttachmentIO()
    // Decorative palette work never queues behind durable report exports.
    static let decoration = PTOrdinaryAttachmentIO()

    private struct Job: Sendable {
        let id: UUID
        let run: @Sendable () -> Void
        let cancel: @Sendable () -> Void
    }

    private let maximumPending = 8
    private var pending: [Job] = []
    private var activeID: UUID?
    private var activeTask: Task<Void, Never>?

    func perform<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard pending.count < maximumPending else {
                    continuation.resume(throwing: PTOrdinaryAttachmentIOError.busy)
                    return
                }
                pending.append(Job(id: id, run: {
                    let result = Result<Value, Error> {
                        try Task.checkCancellation()
                        return try operation()
                    }
                    // Do not discard a successful write after cancellation:
                    // its caller must acquire staging ownership and clean up.
                    continuation.resume(with: result)
                }, cancel: {
                    continuation.resume(throwing: CancellationError())
                }))
                drain()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func drain() {
        guard activeID == nil, !pending.isEmpty else { return }
        let job = pending.removeFirst()
        activeID = job.id
        activeTask = Task.detached(priority: .utility) {
            job.run()
            await self.finish(job.id)
        }
    }

    private func cancel(_ id: UUID) {
        if let index = pending.firstIndex(where: { $0.id == id }) {
            let job = pending.remove(at: index)
            job.cancel()
            return
        }
        if activeID == id { activeTask?.cancel() }
    }

    private func finish(_ id: UUID) {
        guard activeID == id else { return }
        activeID = nil
        activeTask = nil
        drain()
    }
}

// Ordinary-media file identity is read on one independent IO actor.
// Only Sendable scalars leave it; a cancelled caller never publishes a result.
nonisolated struct PTOrdinaryFileVersion: Equatable, Sendable {
    let fileSize: Int?
    let contentModificationDate: Date?

    var isComplete: Bool { fileSize != nil && contentModificationDate != nil }
}

nonisolated struct PTOrdinaryAttachmentFile: Equatable, Sendable {
    let url: URL
    let version: PTOrdinaryFileVersion
}

actor PTOrdinaryFileVersionReader {
    static let shared = PTOrdinaryFileVersionReader()

    func version(at url: URL) -> PTOrdinaryFileVersion? {
        guard !Task.isCancelled,
              let values = try? URL(fileURLWithPath: url.path).resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey]
              ), !Task.isCancelled else { return nil }
        return PTOrdinaryFileVersion(fileSize: values.fileSize,
                                     contentModificationDate: values.contentModificationDate)
    }

    func attachment(in directory: URL, id: UUID, name: String,
                    expectedSize: Int) -> PTOrdinaryAttachmentFile? {
        guard !Task.isCancelled, !name.contains("/"), !name.contains("\\"),
              name.lowercased().hasPrefix(id.uuidString.lowercased() + "-") else { return nil }
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(name)
        guard url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == root.path,
              let values = try? URL(fileURLWithPath: url.path).resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
              ), values.isRegularFile == true, values.isSymbolicLink == false,
              values.fileSize == expectedSize, let modified = values.contentModificationDate,
              !Task.isCancelled else { return nil }
        return PTOrdinaryAttachmentFile(url: url,
                                        version: .init(fileSize: expectedSize, contentModificationDate: modified))
    }
}

// Shared ordinary-media decode admission. Never release a physical slot
// until ImageIO returns, even when its UI owner has already cancelled.
// No vehicle producer, provider callback-scoped URL or original recording
// work enters this queue.
@MainActor
final class PTOrdinaryBitmapExecutor {
    static let shared = PTOrdinaryBitmapExecutor()

    private struct Job {
        let id: UUID
        let decode: @Sendable () -> CGImage?
    }

    private let maximumActive = 2
    private let maximumPending = 64
    private var pending: [Job] = []
    private var waiters: [UUID: CheckedContinuation<CGImage?, Never>] = [:]
    private var active: [UUID: Task<Void, Never>] = [:]

    private init() {}

    func bitmap(at url: URL, targetSize: CGSize) async -> CGImage? {
        await decode {
            PTImageDownsampler.decode(url: url, targetSize: targetSize, scale: 1)?.cgImage
        }
    }

    func decode(_ operation: @escaping @Sendable () -> CGImage?) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let id = UUID()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
                guard !Task.isCancelled, pending.count < maximumPending else {
                    continuation.resume(returning: nil)
                    return
                }
                waiters[id] = continuation
                pending.append(Job(id: id, decode: operation))
                drain()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
        return Task.isCancelled ? nil : result
    }

    private func drain() {
        while active.count < maximumActive, !pending.isEmpty {
            let job = pending.removeFirst()
            guard waiters[job.id] != nil else { continue }
            let id = job.id
            let decode = job.decode
            active[id] = Task.detached(priority: .utility) { [weak self] in
                let result = Task.isCancelled ? nil : decode()
                await self?.finish(id, bitmap: Task.isCancelled ? nil : result)
            }
        }
    }

    private func cancel(_ id: UUID) {
        pending.removeAll { $0.id == id }
        active[id]?.cancel()
        waiters.removeValue(forKey: id)?.resume(returning: nil)
        drain()
    }

    private func finish(_ id: UUID, bitmap: CGImage?) {
        active.removeValue(forKey: id)
        waiters.removeValue(forKey: id)?.resume(returning: bitmap)
        drain()
    }
}

// EN: Downsample selected images before writing them to avoid preserving multi-megapixel originals.
// ES: Reduce las imágenes seleccionadas antes de guardarlas para no conservar originales enormes.
// 中文：写入前先缩小照片，避免保存过大的多像素原图。
nonisolated private enum PTRidePhotoCodec {
    static let maximumSourceBytes = 64 * 1024 * 1024

    static func normalizedJPEG(fromFile url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let count = values.fileSize, count > 0 else {
            throw PTRidePhotoError.emptyFile
        }
        guard count <= maximumSourceBytes else {
            throw PTRidePhotoError.fileTooLarge(maximumBytes: maximumSourceBytes)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else { throw PTRidePhotoError.storageUnavailable }
        return try encode(source)
    }

    static func normalizedJPEG(data: Data) throws -> Data {
        guard !data.isEmpty else { throw PTRidePhotoError.emptyFile }
        guard data.count <= maximumSourceBytes else {
            throw PTRidePhotoError.fileTooLarge(maximumBytes: maximumSourceBytes)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw PTRidePhotoError.storageUnavailable
        }
        return try encode(source)
    }

    private static func encode(_ source: CGImageSource) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2_048,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PTRidePhotoError.storageUnavailable
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PTRidePhotoError.storageUnavailable
        }
        // Never fall back to writing the unprocessed source with a JPEG suffix.
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PTRidePhotoError.storageUnavailable }
        guard output.length <= PTRidePhotoAttachmentStore.maximumFileSize else {
            throw PTRidePhotoError.fileTooLarge(maximumBytes: PTRidePhotoAttachmentStore.maximumFileSize)
        }
        return output as Data
    }
}

// A provider URL is valid only within its callback. Keep its Progress and
// continuation on the UI owner, return an immutable Sendable value, and
// resolve exactly once even when cancellation races a late callback.
@MainActor
final class PTSelectedImageTransfer<Value: Sendable> {
    private var progress: Progress?
    private var continuation: CheckedContinuation<Value, Error>?
    private var cancelled = false
    private var didStart = false
    var isPending: Bool { continuation != nil && !cancelled }

    func load(start: (@escaping @Sendable (Result<Value, Error>) -> Void) -> Progress) async throws -> Value {
        try Task.checkCancellation()
        guard !didStart else { throw PTRidePhotoError.storageUnavailable }
        didStart = true
        let value: Value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !cancelled, !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                self.progress = start { [weak self] result in
                    Task { @MainActor in self?.finish(result) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
        try Task.checkCancellation()
        return value
    }

    private func finish(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        progress = nil
        continuation.resume(with: result)
    }

    private func cancel() {
        cancelled = true
        let pending = progress
        finish(.failure(CancellationError()))
        pending?.cancel()
    }
}

// EN: The gallery uses PHPicker so the user grants access only to selected photos.
// ES: La galería usa PHPicker para que el usuario conceda acceso solo a las fotos seleccionadas.
// 中文：相册使用 PHPicker，用户只授权所选照片，不申请全部照片权限。
@MainActor
final class PTRidePhotoGalleryViewController: PTMotoBaseViewController,
                                              PHPickerViewControllerDelegate,
                                              UITableViewDelegate {
    private let tripID: String
    private let store: PTRidePhotoAttachmentStore
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let emptyStateView = PTOrdinaryContentStateView(plainAction: true)
    private var displayed: [PTRidePhotoAttachment] = []
    private var displayedByID: [UUID: PTRidePhotoAttachment] = [:]
    private var pageVisible = false
    private var thumbnailTasks: [ObjectIdentifier: (UUID, Task<Void, Never>)] = [:]
    private var importTask: Task<Void, Never>?
    private var importID: UUID?
    private var acceptsPickerResults = false
    private weak var activePhotoPicker: PHPickerViewController?
    private var pendingImportError: String?
    private var navigationTopConstraint: Constraint?
    private var lastNavigationTopInset: CGFloat?
    private static let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()
    private static let memoryWarningRegistration = PTMemoryWarningCoordinator.shared.register {
        thumbnailCache.removeAllObjects()
    }
    private lazy var dataSource = UITableViewDiffableDataSource<Int, UUID>(tableView: tableView) { [weak self] table, indexPath, id in
        guard let self, let attachment = self.displayedByID[id] else { return UITableViewCell() }
        return self.makeCell(table, indexPath: indexPath, attachment: attachment)
    }

    lazy var addAction:PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.setImage(UIImage(.plus.circleFill), for: .normal)
        view.addActionHandlers { [weak self] _ in
            self?.addPhotos()
        }
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.accessibilityLabel = PTDashboardConfig.languageFunc(text: "ride_photo_add")
        return view
    }()
    
    init(tripID: String, store: PTRidePhotoAttachmentStore? = nil) {
        self.tripID = tripID
        self.store = store ?? PTRidePhotoAttachmentStore.shared
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        nil
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        _ = Self.memoryWarningRegistration
        pt_Title = PTDashboardConfig.languageFunc(text: "ride_replay_photos")
        PTOrdinaryPageTheme.apply(to: view)
        tableView.backgroundColor = .clear
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 76
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PTRidePhotoCell")
        emptyStateView.accessibilityIdentifier = "ridePhotos.emptyState"
        tableView.backgroundView = emptyStateView
        _ = dataSource
        var initial = NSDiffableDataSourceSnapshot<Int, UUID>()
        initial.appendSections([0])
        dataSource.apply(initial, animatingDifferences: false)
        view.addSubview(tableView)
        tableView.snp.makeConstraints { make in
            make.left.right.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom)
            navigationTopConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
        }
        NotificationCenter.default.addObserver(self, selector: #selector(attachmentsRecovered(_:)),
            name: PTLocalAttachmentStaging.didRecover, object: nil)
        updateEmptyState()
    }

    @objc private func attachmentsRecovered(_ notification: Notification) {
        guard notification.object as AnyObject? === store, pageVisible else { return }
        renderAttachments()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PTOrdinaryPageTheme.apply(to: view)
        pageVisible = true
        acceptsPickerResults = true
        renderAttachments()
        // Cancelled thumbnail bindings must restart even if the list did not change.
        for cell in tableView.visibleCells {
            guard let path = tableView.indexPath(for: cell), let id = dataSource.itemIdentifier(for: path),
                  let attachment = displayedByID[id] else { continue }
            bindThumbnail(to: cell, attachment: attachment)
        }
        setCustomRightButtons(buttons: [addAction])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showPendingImportError()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              lastNavigationTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastNavigationTopInset = inset
        navigationTopConstraint?.update(inset: inset)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pageVisible = false
        for entry in thumbnailTasks.values { entry.1.cancel() }
        thumbnailTasks.removeAll()
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            acceptsPickerResults = false
            activePhotoPicker = nil
            pendingImportError = nil
            importID = nil
            importTask?.cancel()
            importTask = nil
        }
    }

    @MainActor deinit {
        importTask?.cancel()
        for entry in thumbnailTasks.values { entry.1.cancel() }
    }

    private var ownsVisiblePresentation: Bool {
        pageVisible && navigationController?.topViewController === self &&
        viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive &&
        presentedViewController == nil
    }

    private func renderAttachments() {
        // Keep one coherent sorted snapshot for all cell and action callbacks.
        var seen = Set<UUID>()
        let next = store.attachments(for: tripID).filter { seen.insert($0.id).inserted }
        if next != displayed {
            let previous = displayedByID
            displayed = next
            displayedByID = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0) })
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            snapshot.appendItems(next.map(\.id), toSection: 0)
            snapshot.reconfigureItems(next.filter { previous[$0.id] != nil && previous[$0.id] != $0 }.map(\.id))
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        updateEmptyState()
    }

    private func makeCell(_ tableView: UITableView, indexPath: IndexPath,
                          attachment: PTRidePhotoAttachment) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "PTRidePhotoCell", for: indexPath)
        cell.accessibilityIdentifier = attachment.id.uuidString
        var content = cell.defaultContentConfiguration()
        content.text = attachment.fileName
        content.secondaryText = Self.byteText(attachment.byteCount)
        content.textProperties.color = PTOrdinaryPageTheme.primaryText
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.color = PTOrdinaryPageTheme.secondaryText
        content.secondaryTextProperties.numberOfLines = 0
        content.image = UIImage(.photo.fill)
        content.imageProperties.tintColor = PTDashboardConfig.shared.appMainColor
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        bindThumbnail(to: cell, attachment: attachment)
        return cell
    }

    private func bindThumbnail(to cell: UITableViewCell, attachment: PTRidePhotoAttachment) {
        let key = ObjectIdentifier(cell)
        thumbnailTasks.removeValue(forKey: key)?.1.cancel()
        guard pageVisible, let directory = store.thumbnailDirectory(for: attachment) else { return }
        let token = UUID()
        let task = Task { @MainActor [weak self, weak cell] in
            defer {
                if self?.thumbnailTasks[key]?.0 == token { self?.thumbnailTasks.removeValue(forKey: key) }
            }
            guard let file = await PTOrdinaryFileVersionReader.shared.attachment(
                in: directory, id: attachment.id, name: attachment.localFileName, expectedSize: attachment.byteCount
            ), !Task.isCancelled else { return }
            let url = file.url
            let version = file.version
            let cacheKey = "\(attachment.id.uuidString)|112|\(version.fileSize ?? -1)|\(version.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)" as NSString
            // Keep the cell and controller strong only for the immediate
            // cache lookup/UI write, not while the decoder is queued.
            do {
                guard !Task.isCancelled, let self, self.pageVisible,
                      self.thumbnailTasks[key]?.0 == token, let cell,
                      cell.accessibilityIdentifier == attachment.id.uuidString,
                      self.displayedByID[attachment.id] == attachment,
                      self.store.thumbnailDirectory(for: attachment) == directory else { return }
                if let cached = Self.thumbnailCache.object(forKey: cacheKey),
                   var content = cell.contentConfiguration as? UIListContentConfiguration {
                    content.image = cached
                    cell.contentConfiguration = content
                    return
                }
            }
            let bitmap = await PTOrdinaryBitmapExecutor.shared.bitmap(
                at: url, targetSize: CGSize(width: 112, height: 112)
            )
            guard !Task.isCancelled, let bitmap else { return }
            let currentFile = await PTOrdinaryFileVersionReader.shared.attachment(
                in: directory, id: attachment.id, name: attachment.localFileName, expectedSize: attachment.byteCount
            )
            guard !Task.isCancelled, let self, self.pageVisible,
                  self.thumbnailTasks[key]?.0 == token, let cell,
                  cell.accessibilityIdentifier == attachment.id.uuidString,
                  self.displayedByID[attachment.id] == attachment,
                  self.store.thumbnailDirectory(for: attachment) == directory,
                  currentFile == file,
                  var updated = cell.contentConfiguration as? UIListContentConfiguration else { return }
            let image = UIImage(cgImage: bitmap, scale: 2, orientation: .up)
            let (cost, overflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
            if !overflow { Self.thumbnailCache.setObject(image, forKey: cacheKey, cost: cost) }
            updated.image = image
            cell.contentConfiguration = updated
        }
        thumbnailTasks[key] = (token, task)
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        let key = ObjectIdentifier(cell)
        guard pageVisible, thumbnailTasks[key] == nil,
              let id = dataSource.itemIdentifier(for: indexPath),
              cell.accessibilityIdentifier == id.uuidString,
              let attachment = displayedByID[id] else { return }
        bindThumbnail(to: cell, attachment: attachment)
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        // A diffable move/reconfiguration can deliver an old end-display
        // callback after a cell has already been rebound to a visible row.
        guard !tableView.visibleCells.contains(where: { $0 === cell }) else { return }
        thumbnailTasks.removeValue(forKey: ObjectIdentifier(cell))?.1.cancel()
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard ownsVisiblePresentation, let id = dataSource.itemIdentifier(for: indexPath),
              let attachment = displayedByID[id] else { return }
        guard let url = store.fileURL(for: attachment) else {
            showMessage(PTRidePhotoError.photoNotFound.localizedDescription)
            return
        }
        navigationController?.pushViewController(
            PTRidePhotoPreviewViewController(title: attachment.fileName, fileURL: url),
            animated: true
        )
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath), let attachment = displayedByID[id] else { return nil }
        let action = UIContextualAction(
            style: .destructive,
            title: PTDashboardConfig.languageFunc(text: "garage_document_delete")
        ) { [weak self] _, _, completion in
            guard let self, self.ownsVisiblePresentation, self.displayedByID[id] == attachment else {
                completion(false)
                return
            }
            do {
                try self.store.delete(attachment)
                self.renderAttachments()
                completion(true)
            } catch {
                self.showMessage(error.localizedDescription)
                completion(false)
            }
        }
        return UISwipeActionsConfiguration(actions: [action])
    }

    @objc private func addPhotos() {
        guard ownsVisiblePresentation, importTask == nil, activePhotoPicker == nil else { return }
        guard store.metadataReadable else {
            showMessage(PTRidePhotoError.storageUnavailable.localizedDescription)
            return
        }
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 20
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        activePhotoPicker = picker
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard activePhotoPicker === picker else { return }
        activePhotoPicker = nil
        picker.dismiss(animated: true)
        guard !results.isEmpty, acceptsPickerResults, importTask == nil,
              !isMovingFromParent, !isBeingDismissed else { return }
        let token = UUID()
        importID = token
        let store = self.store
        let tripID = self.tripID
        importTask = Task { @MainActor [weak self] in
            let metrics = PTOrdinaryPerformanceMetrics.shared
            let measurement = metrics.begin(.ridePhotoImport)
            defer { metrics.end(measurement) }
            defer {
                if self?.importID == token {
                    self?.importID = nil
                    self?.importTask = nil
                    self?.renderAttachments()
                }
            }
            for result in results.prefix(20) {
                guard !Task.isCancelled, self?.importID == token else { return }
                do {
                    let normalizedData = try await Self.loadJPEG(from: result.itemProvider)
                    guard !Task.isCancelled, self?.importID == token else { return }
                    _ = try await store.addSelectedJPEG(
                        data: normalizedData,
                        fileName: "Ride-\(UUID().uuidString.prefix(8)).jpg",
                        tripID: tripID
                    )
                } catch {
                    guard !Task.isCancelled, self?.importID == token else { return }
                    self?.pendingImportError = error.localizedDescription
                    self?.showPendingImportError()
                    break
                }
            }
        }
    }
}

private extension PTRidePhotoGalleryViewController {
    static func loadJPEG(from provider: NSItemProvider) async throws -> Data {
        let transfer = PTSelectedImageTransfer<Data>()
        if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
            return try await transfer.load { finish in
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    do {
                        if let error { throw error }
                        guard let url else { throw PTRidePhotoError.emptyFile }
                        finish(.success(try PTRidePhotoCodec.normalizedJPEG(fromFile: url)))
                    } catch { finish(.failure(error)) }
                }
            }
        }
        let data = try await transfer.load { finish in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                if let error { finish(.failure(error)) }
                else if let data { finish(.success(data)) }
                else { finish(.failure(PTRidePhotoError.emptyFile)) }
            }
        }
        let normalized = try await PTOrdinaryAttachmentIO.shared.perform {
            try Task.checkCancellation()
            return try PTRidePhotoCodec.normalizedJPEG(data: data)
        }
        try Task.checkCancellation()
        return normalized
    }

    static func byteText(_ value: Int) -> String {
        if value >= 1_048_576 { return String(format: "%.1f MB", Double(value) / 1_048_576) }
        return String(format: "%.1f KB", Double(value) / 1_024)
    }

    func showPendingImportError() {
        guard ownsVisiblePresentation, let message = pendingImportError else { return }
        pendingImportError = nil
        showMessage(message)
    }

    func showMessage(_ message: String) {
        guard ownsVisiblePresentation else { return }
        let alert = UIAlertController(
            title: PTDashboardConfig.languageFunc(text: "alert_title"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "button_confirm"),
            style: .default
        ))
        present(alert, animated: true)
    }

    // EN: Keep the empty state outside the data source so photo cells remain real files only.
    // ES: Mantiene el estado vacío fuera del origen de datos para que las celdas representen solo archivos reales.
    // 中文：将空状态放在数据源之外，确保照片单元格只代表真实文件。
    func updateEmptyState() {
        if !displayed.isEmpty {
            emptyStateView.render(message: nil, showsRetry: false, showsLoading: false)
        } else if !store.metadataReadable {
            emptyStateView.render(message: PTRidePhotoError.storageUnavailable.localizedDescription,
                                  showsRetry: false, showsLoading: false)
        } else if store.isRecoveringAttachments {
            emptyStateView.render(message: PTDashboardConfig.languageFunc(text: "alert_loading"),
                                  showsRetry: false, showsLoading: true, showsSkeleton: true)
        } else {
            emptyStateView.render(message: PTDashboardConfig.languageFunc(text: "ride_photo_empty"),
                                  showsRetry: false, showsLoading: false)
        }
    }
}

@MainActor
private final class PTRidePhotoPreviewViewController: PTMotoBaseViewController {
    private let fileURL: URL
    private let imageView = UIImageView()
    private var imageTask: Task<Void, Never>?

    init(title: String, fileURL: URL) {
        self.fileURL = fileURL
        super.init(nibName: nil, bundle: nil)
        pt_Title = title
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        view.addSubview(imageView)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            imageView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            imageView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            imageView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard imageView.image == nil else { return }
        imageTask?.cancel()
        let url = fileURL
        imageTask = Task { @MainActor [weak self] in
            let bitmap = await PTOrdinaryBitmapExecutor.shared.bitmap(
                at: url, targetSize: CGSize(width: 2048, height: 2048)
            )
            guard !Task.isCancelled, let self, let bitmap else { return }
            self.imageView.image = UIImage(cgImage: bitmap)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        imageTask?.cancel()
        imageTask = nil
    }

    @MainActor deinit { imageTask?.cancel() }
}
