//
//  PTDataPersistenceActor.swift
//  CrazyDashboard
//
//  EN: Serial, off-main persistence for local documents and iCloud files.
//  ES: Persistencia serial fuera del hilo principal para documentos locales y archivos de iCloud.
//  中文：为本地文档和 iCloud 文件提供串行、非主线程持久化。
//

import Foundation

nonisolated public enum PTDataPersistenceError: Error, Equatable, LocalizedError, Sendable {
    case invalidFileName
    case fileNotFound(String)
    case localReadFailed(String)
    case localWriteFailed(String)
    case localDeleteFailed(String)
    case iCloudUnavailable
    case iCloudDownloadTimedOut(String)
    case iCloudReadFailed(String)
    case iCloudWriteFailed(String)
    case iCloudDeleteFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidFileName:
            return "文件名无效"
        case .fileNotFound(let fileName):
            return "文件不存在：\(fileName)"
        case .localReadFailed(let message):
            return "本地文件读取失败：\(message)"
        case .localWriteFailed(let message):
            return "本地文件写入失败：\(message)"
        case .localDeleteFailed(let message):
            return "本地文件删除失败：\(message)"
        case .iCloudUnavailable:
            return "iCloud 当前不可用"
        case .iCloudDownloadTimedOut(let fileName):
            return "iCloud 文件下载超时：\(fileName)"
        case .iCloudReadFailed(let message):
            return "iCloud 文件读取失败：\(message)"
        case .iCloudWriteFailed(let message):
            return "iCloud 文件写入失败：\(message)"
        case .iCloudDeleteFailed(let message):
            return "iCloud 文件删除失败：\(message)"
        case .cancelled:
            return "文件操作已取消"
        }
    }
}

nonisolated public struct PTDataPersistenceWriteResult: Equatable, Sendable {
    public let fileName: String
    public let localURL: URL
    public let didWriteLocal: Bool
    public let didWriteCloud: Bool
    public let didSkipStaleWrite: Bool
    public let cloudErrorDescription: String?

    nonisolated public init(fileName: String,
                            localURL: URL,
                            didWriteLocal: Bool,
                            didWriteCloud: Bool,
                            didSkipStaleWrite: Bool = false,
                            cloudErrorDescription: String? = nil) {
        self.fileName = fileName
        self.localURL = localURL
        self.didWriteLocal = didWriteLocal
        self.didWriteCloud = didWriteCloud
        self.didSkipStaleWrite = didSkipStaleWrite
        self.cloudErrorDescription = cloudErrorDescription
    }
}

nonisolated public struct PTDataPersistenceDeleteResult: Equatable, Sendable {
    public let fileName: String
    public let didDeleteLocal: Bool
    public let didDeleteCloud: Bool
    public let cloudErrorDescription: String?

    nonisolated public init(fileName: String,
                            didDeleteLocal: Bool,
                            didDeleteCloud: Bool,
                            cloudErrorDescription: String? = nil) {
        self.fileName = fileName
        self.didDeleteLocal = didDeleteLocal
        self.didDeleteCloud = didDeleteCloud
        self.cloudErrorDescription = cloudErrorDescription
    }
}

/// EN: The actor is the single writer for trip, GPX, snapshot and widget files.
/// ES: El actor es el único escritor de archivos de viajes, GPX, instantáneas y widgets.
/// 中文：该 actor 是 Trip、GPX、快照和 Widget 文件的唯一写入协调者。
public actor PTDataPersistenceActor {
    public static let shared = PTDataPersistenceActor()

    private let fileManager: FileManager
    private let localDirectoryURL: URL
    private let cloudDirectoryOverride: URL?
    private var latestRevisionByFileName: [String: Int64] = [:]
    private var localMutationGeneration: [String: UInt64] = [:]
    private var committedRevisionByFileName: [String: Int64] = [:]

    /// EN: Release retains Documents; development profiles use a separate Application Support scope.
    /// ES: Release conserva Documents; los perfiles de desarrollo usan un ámbito separado de Application Support.
    /// 中文：Release 保留 Documents；所有开发配置使用独立的 Application Support 目录。
    public init(localDirectoryURL: URL? = nil,
                cloudDirectoryURL: URL? = nil,
                fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.localDirectoryURL = localDirectoryURL ?? Self.defaultLocalDirectoryURL(fileManager: fileManager)
        self.cloudDirectoryOverride = cloudDirectoryURL
    }

    private nonisolated static func defaultLocalDirectoryURL(fileManager: FileManager) -> URL {
        let scope = CDLocalDataScope.current
        guard scope == .production else {
            if let scopedDirectory = try? scope.storageDirectory(fileManager: fileManager) {
                return scopedDirectory
            }
            let applicationSupport = fileManager.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? fileManager.temporaryDirectory
            return applicationSupport
                .appendingPathComponent("CrazyDashboard", isDirectory: true)
                .appendingPathComponent(scope.rawValue, isDirectory: true)
        }
        return fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
    }

    /// EN: Removes only orphaned local atomic-write files left by a terminated process.
    /// ES: Elimina solo archivos locales de escritura atómica huérfanos tras terminar el proceso.
    /// 中文：只清理进程异常终止后遗留的本地原子写入临时文件。
    @discardableResult
    public func recoverOrphanedTemporaryFiles() throws -> Int {
        guard fileManager.fileExists(atPath: localDirectoryURL.path) else { return 0 }
        let entries = try fileManager.contentsOfDirectory(
            at: localDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        )
        var removedCount = 0
        for entry in entries {
            let name = entry.lastPathComponent
            // Only the exact ".<destination>.<UUID>.tmp" format created
            // by atomicReplacement belongs to this recovery routine.
            guard name.hasPrefix("."), name.hasSuffix(".tmp") else { continue }
            let stem = String(name.dropFirst().dropLast(4))
            guard let separator = stem.lastIndex(of: "."),
                  separator != stem.startIndex,
                  UUID(uuidString: String(stem[stem.index(after: separator)...])) != nil else { continue }
            let destination = String(stem[..<separator])
            guard (try? validatedFileName(destination)) == destination else { continue }
            let values = try entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            do {
                try fileManager.removeItem(at: entry)
                removedCount += 1
            } catch {
                throw PTDataPersistenceError.localDeleteFailed(error.localizedDescription)
            }
        }
        return removedCount
    }

    public func writeData(_ data: Data,
                          fileName: String,
                          revision: Int64? = nil,
                          syncToICloud: Bool = true) throws -> PTDataPersistenceWriteResult {
        let validFileName = try validatedFileName(fileName)
        let localURL = localDirectoryURL.appendingPathComponent(validFileName, isDirectory: false)

        if let revision,
           let latestRevision = latestRevisionByFileName[validFileName],
           revision < latestRevision {
            return PTDataPersistenceWriteResult(
                fileName: validFileName,
                localURL: localURL,
                didWriteLocal: false,
                didWriteCloud: false,
                didSkipStaleWrite: true
            )
        }

        do {
            try ensureDirectoryExists(at: localDirectoryURL)
            try replaceAtomically(data: data, at: localURL, directory: localDirectoryURL)
            localMutationGeneration[validFileName, default: 0] &+= 1
            committedRevisionByFileName[validFileName] = revision
            if let revision {
                latestRevisionByFileName[validFileName] = revision
            }
        } catch is CancellationError {
            throw PTDataPersistenceError.cancelled
        } catch {
            throw PTDataPersistenceError.localWriteFailed(error.localizedDescription)
        }

        guard syncToICloud,
              CDCapabilityPolicy.isAvailable(.iCloudDocuments) else {
            return PTDataPersistenceWriteResult(
                fileName: validFileName,
                localURL: localURL,
                didWriteLocal: true,
                didWriteCloud: false
            )
        }

        return writeCloudCopy(data, fileName: validFileName, localURL: localURL)
    }

    // Read/transform/write stays on this actor without a suspension point.
    // Used by cold-start history mutations to preserve the older local snapshot
    // while the app's initial local/cloud history load is still in progress.
    public func mergeAndWriteLocalData(fileName: String,
                                       revision: Int64,
                                       preserveCorruptInput: Bool = false,
                                       merge: @Sendable (Data?) throws -> Data) throws -> PTDataPersistenceWriteResult {
        let name = try validatedFileName(fileName)
        let url = localDirectoryURL.appendingPathComponent(name, isDirectory: false)
        if let latest = latestRevisionByFileName[name], revision < latest {
            return PTDataPersistenceWriteResult(fileName: name, localURL: url,
                                                didWriteLocal: false, didWriteCloud: false,
                                                didSkipStaleWrite: true)
        }
        try Task.checkCancellation()
        let existing: Data?
        do {
            existing = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            existing = nil
        } catch {
            // FileManager.fileExists may also return false for an
            // inaccessible path. Never merge it as an empty history.
            throw PTDataPersistenceError.localReadFailed(error.localizedDescription)
        }
        // Only an explicit caller may recover malformed local input, and
        // only after preserving the original bytes successfully.
        let data: Data
        do {
            data = try merge(existing)
        } catch is DecodingError where preserveCorruptInput && existing != nil {
            _ = try preserveCorruptData(existing!, fileName: name)
            data = try merge(nil)
        }
        return try writeData(data, fileName: name, revision: revision, syncToICloud: false)
    }

    // History-specific reconciliation: download/read remote before replacing
    // it, merge with the still-current committed local revision, then publish.
    // The transform runs in the same actor turn as the local/cloud writes.
    // Other clients (GPX, Widget, etc.) retain their existing write policy.
    public func reconcileCloudRevision(
        fileName: String, revision: Int64,
        merge: @Sendable (Data, Data?) throws -> Data
    ) async throws -> (result: PTDataPersistenceWriteResult, mergedData: Data?) {
        let name = try validatedFileName(fileName)
        let localURL = localDirectoryURL.appendingPathComponent(name, isDirectory: false)
        func stale() -> PTDataPersistenceWriteResult {
            .init(fileName: name, localURL: localURL, didWriteLocal: false,
                  didWriteCloud: false, didSkipStaleWrite: true)
        }
        guard committedRevisionByFileName[name] == revision else { return (stale(), nil) }
        let generation = localMutationGeneration[name, default: 0]
        let cloudDirectory: URL
        do {
            guard let directory = try cloudDirectoryURL(createIfNeeded: true) else {
                throw PTDataPersistenceError.iCloudUnavailable
            }
            cloudDirectory = directory
            let cloudURL = directory.appendingPathComponent(name, isDirectory: false)
            // Await download before taking the file-coordination lock. Re-read
            // the actual coordinated URL after the suspension, not this snapshot.
            if fileManager.fileExists(atPath: cloudURL.path) {
                try await waitUntilCloudFileIsDownloaded(at: cloudURL, fileName: name, timeout: 8)
            }
        } catch {
            guard committedRevisionByFileName[name] == revision,
                  localMutationGeneration[name, default: 0] == generation else { return (stale(), nil) }
            return (.init(fileName: name, localURL: localURL, didWriteLocal: true,
                          didWriteCloud: false, cloudErrorDescription: error.localizedDescription),
                    try? Data(contentsOf: localURL))
        }
        try Task.checkCancellation()
        guard committedRevisionByFileName[name] == revision,
              localMutationGeneration[name, default: 0] == generation else { return (stale(), nil) }
        let local = try Data(contentsOf: localURL)
        // No suspension while coordinating and merging. This is file-version
        // reconciliation, not a distributed compare-and-swap guarantee.
        let outcome = try Self.coordinateHistoryCloud(
            local: local, localURL: localURL,
            cloudURL: cloudDirectory.appendingPathComponent(name, isDirectory: false),
            fileManager: fileManager, merge: merge
        )
        if outcome.data != local {
            localMutationGeneration[name, default: 0] &+= 1
        }
        return (.init(fileName: name, localURL: localURL, didWriteLocal: true,
                      didWriteCloud: outcome.cloudError == nil,
                      cloudErrorDescription: outcome.cloudError), outcome.data)
    }

    private nonisolated struct HistoryCloudOutcome {
        let data: Data
        let cloudError: String?
    }

    private nonisolated static func coordinateHistoryCloud(
        local: Data, localURL: URL, cloudURL: URL, fileManager: FileManager,
        merge: (Data, Data?) throws -> Data
    ) throws -> HistoryCloudOutcome {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var outcome: Result<HistoryCloudOutcome, Error>?
        coordinator.coordinate(writingItemAt: cloudURL, options: .forReplacing,
                               error: &coordinationError) { coordinatedURL in
            var combined = local
            let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: coordinatedURL) ?? []
            do {
                try Task.checkCancellation()
                let current: Data?
                do {
                    current = try readDownloadedHistory(at: coordinatedURL)
                } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                    current = nil
                }
                combined = try merge(combined, current)
                // Read every unresolved version before writing or resolving any
                // of them. A malformed/unavailable version aborts publication.
                for version in conflicts {
                    try Task.checkCancellation()
                    combined = try merge(combined, readDownloadedHistory(at: version.url))
                }
                try Task.checkCancellation()
                if combined != local {
                    do {
                        try atomicReplacement(data: combined, at: localURL,
                                              directory: localURL.deletingLastPathComponent(), fileManager: fileManager)
                    } catch {
                        outcome = .failure(PTDataPersistenceError.localWriteFailed(error.localizedDescription))
                        return
                    }
                }
                do {
                    if combined != current || !conflicts.isEmpty {
                        try atomicReplacement(data: combined, at: coordinatedURL,
                                              directory: coordinatedURL.deletingLastPathComponent(), fileManager: fileManager)
                    }
                    // Resolve only the versions actually read and merged, and
                    // only after both the local and coordinated cloud writes.
                    for version in conflicts {
                        version.isResolved = true
                        try? version.remove()
                    }
                    outcome = .success(.init(data: combined, cloudError: nil))
                } catch {
                    outcome = .success(.init(data: combined, cloudError: error.localizedDescription))
                }
            } catch {
                outcome = .success(.init(data: local, cloudError: error.localizedDescription))
            }
        }
        if let outcome { return try outcome.get() }
        return .init(data: local, cloudError: coordinationError?.localizedDescription
                     ?? "Cloud history coordination did not run.")
    }

    private nonisolated static func readDownloadedHistory(at url: URL) throws -> Data {
        let freshURL = URL(fileURLWithPath: url.path)
        let values = try freshURL.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus != .current,
           values.ubiquitousItemDownloadingStatus != .downloaded {
            // Request materialization for a future retry; never treat a
            // placeholder as an empty history or resolve an unread version.
            try FileManager.default.startDownloadingUbiquitousItem(at: freshURL)
            throw PTDataPersistenceError.iCloudDownloadTimedOut(freshURL.lastPathComponent)
        }
        return try Data(contentsOf: freshURL)
    }

    // Retry the already committed local revision only. Never rewrite local data
    // or upload an obsolete snapshot after a newer local mutation or deletion.
    public func retryCloudWrite(fileName: String, revision: Int64) throws -> PTDataPersistenceWriteResult {
        guard CDCapabilityPolicy.isAvailable(.iCloudDocuments) else {
            let name = try validatedFileName(fileName)
            return PTDataPersistenceWriteResult(
                fileName: name,
                localURL: localDirectoryURL.appendingPathComponent(name, isDirectory: false),
                didWriteLocal: false,
                didWriteCloud: false,
                cloudErrorDescription: PTDataPersistenceError.iCloudUnavailable.localizedDescription
            )
        }
        let name = try validatedFileName(fileName)
        let localURL = localDirectoryURL.appendingPathComponent(name, isDirectory: false)
        guard committedRevisionByFileName[name] == revision,
              fileManager.fileExists(atPath: localURL.path) else {
            return PTDataPersistenceWriteResult(fileName: name, localURL: localURL,
                                                didWriteLocal: false, didWriteCloud: false,
                                                didSkipStaleWrite: true)
        }
        try Task.checkCancellation()
        let data: Data
        do { data = try Data(contentsOf: localURL) }
        catch { throw PTDataPersistenceError.localReadFailed(error.localizedDescription) }
        return writeCloudCopy(data, fileName: name, localURL: localURL)
    }

    private func writeCloudCopy(_ data: Data, fileName validFileName: String, localURL: URL) -> PTDataPersistenceWriteResult {
        do {
            guard let cloudDirectoryURL = try cloudDirectoryURL(createIfNeeded: true) else {
                throw PTDataPersistenceError.iCloudUnavailable
            }
            let cloudURL = cloudDirectoryURL.appendingPathComponent(validFileName, isDirectory: false)
            try replaceAtomically(data: data, at: cloudURL, directory: cloudDirectoryURL)
            return PTDataPersistenceWriteResult(
                fileName: validFileName,
                localURL: localURL,
                didWriteLocal: true,
                didWriteCloud: true
            )
        } catch let error as PTDataPersistenceError {
            return PTDataPersistenceWriteResult(
                fileName: validFileName,
                localURL: localURL,
                didWriteLocal: true,
                didWriteCloud: false,
                cloudErrorDescription: error.localizedDescription
            )
        } catch {
            return PTDataPersistenceWriteResult(
                fileName: validFileName,
                localURL: localURL,
                didWriteLocal: true,
                didWriteCloud: false,
                cloudErrorDescription: PTDataPersistenceError.iCloudWriteFailed(error.localizedDescription).localizedDescription
            )
        }
    }

    public func readData(fileName: String,
                         restoreFromICloud: Bool = true,
                         downloadTimeout: TimeInterval = 8) async throws -> Data {
        let validFileName = try validatedFileName(fileName)
        let localURL = localDirectoryURL.appendingPathComponent(validFileName, isDirectory: false)

        if fileManager.fileExists(atPath: localURL.path) {
            do {
                return try Data(contentsOf: localURL)
            } catch {
                throw PTDataPersistenceError.localReadFailed(error.localizedDescription)
            }
        }

        guard restoreFromICloud else {
            throw PTDataPersistenceError.fileNotFound(validFileName)
        }
        guard let cloudDirectoryURL = try cloudDirectoryURL(createIfNeeded: false) else {
            throw PTDataPersistenceError.iCloudUnavailable
        }

        let cloudURL = cloudDirectoryURL.appendingPathComponent(validFileName, isDirectory: false)
        guard fileManager.fileExists(atPath: cloudURL.path) else {
            throw PTDataPersistenceError.fileNotFound(validFileName)
        }

        let generation = localMutationGeneration[validFileName, default: 0]
        try await waitUntilCloudFileIsDownloaded(at: cloudURL,
                                                 fileName: validFileName,
                                                 timeout: downloadTimeout)
        try Task.checkCancellation()
        // Actor reentrancy: another writer/deleter can finish while iCloud is downloading.
        if localMutationGeneration[validFileName, default: 0] != generation {
            guard fileManager.fileExists(atPath: localURL.path) else {
                throw PTDataPersistenceError.fileNotFound(validFileName)
            }
            do { return try Data(contentsOf: localURL) }
            catch { throw PTDataPersistenceError.localReadFailed(error.localizedDescription) }
        }
        do {
            let data = try Data(contentsOf: cloudURL)
            try ensureDirectoryExists(at: localDirectoryURL)
            try replaceAtomically(data: data, at: localURL, directory: localDirectoryURL)
            localMutationGeneration[validFileName, default: 0] &+= 1
            committedRevisionByFileName.removeValue(forKey: validFileName)
            return data
        } catch let error as PTDataPersistenceError {
            throw error
        } catch {
            throw PTDataPersistenceError.iCloudReadFailed(error.localizedDescription)
        }
    }

    // EN: Read only the cloud copy so conflict-aware clients can compare local and cloud snapshots.
    // ES: Lee solo la copia en la nube para que los clientes puedan comparar instantáneas locales y remotas.
    // 中文：只读取云端副本，供需要处理冲突的模块比较本地与云端快照。
    public func readCloudData(fileName: String,
                             downloadTimeout: TimeInterval = 8) async throws -> Data {
        let validFileName = try validatedFileName(fileName)
        guard let cloudDirectoryURL = try cloudDirectoryURL(createIfNeeded: false) else {
            throw PTDataPersistenceError.iCloudUnavailable
        }
        let cloudURL = cloudDirectoryURL.appendingPathComponent(validFileName, isDirectory: false)
        guard fileManager.fileExists(atPath: cloudURL.path) else {
            throw PTDataPersistenceError.fileNotFound(validFileName)
        }
        try await waitUntilCloudFileIsDownloaded(
            at: cloudURL,
            fileName: validFileName,
            timeout: downloadTimeout
        )
        do {
            return try Data(contentsOf: cloudURL)
        } catch {
            throw PTDataPersistenceError.iCloudReadFailed(error.localizedDescription)
        }
    }

    public func ensureLocalFileURL(fileName: String,
                                   downloadTimeout: TimeInterval = 8) async throws -> URL {
        let validFileName = try validatedFileName(fileName)
        let localURL = localDirectoryURL.appendingPathComponent(validFileName, isDirectory: false)
        if fileManager.fileExists(atPath: localURL.path) {
            return localURL
        }

        _ = try await readData(fileName: validFileName,
                               restoreFromICloud: true,
                               downloadTimeout: downloadTimeout)
        return localURL
    }

    public func preserveCorruptData(_ data: Data,
                                    fileName: String,
                                    date: Date = Date()) throws -> URL {
        let validFileName = try validatedFileName(fileName)
        try ensureDirectoryExists(at: localDirectoryURL)
        let baseName = URL(fileURLWithPath: validFileName).deletingPathExtension().lastPathComponent
        let extensionName = URL(fileURLWithPath: validFileName).pathExtension
        let timestamp = Int(date.timeIntervalSince1970)
        let suffix = extensionName.isEmpty ? "" : ".\(extensionName)"
        let backupName = "\(baseName).corrupt-\(timestamp)-\(UUID().uuidString)\(suffix)"
        let backupURL = localDirectoryURL.appendingPathComponent(backupName, isDirectory: false)
        do {
            try data.write(to: backupURL, options: .withoutOverwriting)
            return backupURL
        } catch {
            throw PTDataPersistenceError.localWriteFailed(error.localizedDescription)
        }
    }

    // Read and conditionally delete a local-only file in one actor turn.
    // A replacement cannot slip between the predicate and the actual delete.
    @discardableResult
    public func deleteLocalDataIfMatching(
        fileName: String, matches: @Sendable (Data) throws -> Bool
    ) throws -> Bool {
        let name = try validatedFileName(fileName)
        let url = localDirectoryURL.appendingPathComponent(name, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else { return false }
        try Task.checkCancellation()
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch { throw PTDataPersistenceError.localReadFailed(error.localizedDescription) }
        guard try matches(data) else { return false }
        return try delete(fileName: name, deleteFromICloud: false).didDeleteLocal
    }

    public func delete(fileName: String,
                       deleteFromICloud: Bool = true) throws -> PTDataPersistenceDeleteResult {
        let validFileName = try validatedFileName(fileName)
        let localURL = localDirectoryURL.appendingPathComponent(validFileName, isDirectory: false)
        var didDeleteLocal = false

        if fileManager.fileExists(atPath: localURL.path) {
            do {
                try fileManager.removeItem(at: localURL)
                didDeleteLocal = true
            } catch {
                throw PTDataPersistenceError.localDeleteFailed(error.localizedDescription)
            }
        }

        localMutationGeneration[validFileName, default: 0] &+= 1
        committedRevisionByFileName.removeValue(forKey: validFileName)
        // Invalidate retry of a deleted revision without lowering the write high-water mark.
        guard deleteFromICloud else {
            return PTDataPersistenceDeleteResult(fileName: validFileName,
                                                 didDeleteLocal: didDeleteLocal,
                                                 didDeleteCloud: false)
        }

        do {
            guard let cloudDirectoryURL = try cloudDirectoryURL(createIfNeeded: false) else {
                throw PTDataPersistenceError.iCloudUnavailable
            }
            let cloudURL = cloudDirectoryURL.appendingPathComponent(validFileName, isDirectory: false)
            if fileManager.fileExists(atPath: cloudURL.path) {
                try fileManager.removeItem(at: cloudURL)
                return PTDataPersistenceDeleteResult(fileName: validFileName,
                                                     didDeleteLocal: didDeleteLocal,
                                                     didDeleteCloud: true)
            }
            return PTDataPersistenceDeleteResult(fileName: validFileName,
                                                 didDeleteLocal: didDeleteLocal,
                                                 didDeleteCloud: false)
        } catch let error as PTDataPersistenceError {
            return PTDataPersistenceDeleteResult(fileName: validFileName,
                                                 didDeleteLocal: didDeleteLocal,
                                                 didDeleteCloud: false,
                                                 cloudErrorDescription: error.localizedDescription)
        } catch {
            return PTDataPersistenceDeleteResult(fileName: validFileName,
                                                 didDeleteLocal: didDeleteLocal,
                                                 didDeleteCloud: false,
                                                 cloudErrorDescription: PTDataPersistenceError.iCloudDeleteFailed(error.localizedDescription).localizedDescription)
        }
    }

    public func deleteCloudFileOnly(fileName: String) throws -> PTDataPersistenceDeleteResult {
        let validFileName = try validatedFileName(fileName)
        do {
            guard let cloudDirectoryURL = try cloudDirectoryURL(createIfNeeded: false) else {
                throw PTDataPersistenceError.iCloudUnavailable
            }
            let cloudURL = cloudDirectoryURL.appendingPathComponent(validFileName, isDirectory: false)
            guard fileManager.fileExists(atPath: cloudURL.path) else {
                return PTDataPersistenceDeleteResult(fileName: validFileName,
                                                     didDeleteLocal: false,
                                                     didDeleteCloud: false)
            }
            try fileManager.removeItem(at: cloudURL)
            return PTDataPersistenceDeleteResult(fileName: validFileName,
                                                 didDeleteLocal: false,
                                                 didDeleteCloud: true)
        } catch let error as PTDataPersistenceError {
            return PTDataPersistenceDeleteResult(fileName: validFileName,
                                                 didDeleteLocal: false,
                                                 didDeleteCloud: false,
                                                 cloudErrorDescription: error.localizedDescription)
        } catch {
            return PTDataPersistenceDeleteResult(fileName: validFileName,
                                                 didDeleteLocal: false,
                                                 didDeleteCloud: false,
                                                 cloudErrorDescription: PTDataPersistenceError.iCloudDeleteFailed(error.localizedDescription).localizedDescription)
        }
    }

    private func validatedFileName(_ fileName: String) throws -> String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("..") else {
            throw PTDataPersistenceError.invalidFileName
        }
        return trimmed
    }

    private func ensureDirectoryExists(at url: URL) throws {
        if !fileManager.fileExists(atPath: url.path) {
            try fileManager.createDirectory(at: url,
                                            withIntermediateDirectories: true,
                                            attributes: nil)
        }
    }

    /// EN: Write beside the destination, then replace it, so an interrupted write keeps the previous valid file.
    /// ES: Escribe junto al destino y después lo reemplaza para conservar el archivo válido anterior si se interrumpe.
    /// 中文：先在目标目录写临时文件，再替换目标，写入中断时保留上一份有效文件。
    private func replaceAtomically(data: Data, at destinationURL: URL, directory: URL) throws {
        try Self.atomicReplacement(data: data, at: destinationURL, directory: directory, fileManager: fileManager)
    }

    private nonisolated static func atomicReplacement(data: Data, at destinationURL: URL,
                                                       directory: URL, fileManager: FileManager) throws {
        try Task.checkCancellation()
        let temporaryURL = directory.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        do {
            // EN: The unique temporary file is written directly so recovery can identify every orphan left by a crash.
            // ES: El archivo temporal único se escribe directamente para que la recuperación identifique cualquier huérfano tras un cierre inesperado.
            // 中文：直接写入唯一临时文件，确保崩溃后的每个残留文件都能被恢复逻辑识别。
            try data.write(to: temporaryURL, options: .withoutOverwriting)
            if fileManager.fileExists(atPath: destinationURL.path) {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: temporaryURL)
            } else {
                try fileManager.moveItem(at: temporaryURL, to: destinationURL)
            }
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
    }

    private func cloudDirectoryURL(createIfNeeded: Bool) throws -> URL? {
        if let cloudDirectoryOverride {
            if createIfNeeded {
                try ensureDirectoryExists(at: cloudDirectoryOverride)
            }
            return cloudDirectoryOverride
        }

        guard CDCapabilityPolicy.isAvailable(.iCloudDocuments),
              fileManager.ubiquityIdentityToken != nil,
              let containerURL = fileManager.url(forUbiquityContainerIdentifier: nil) else {
            return nil
        }
        let documentsURL = containerURL.appendingPathComponent("Documents", isDirectory: true)
        if createIfNeeded {
            try ensureDirectoryExists(at: documentsURL)
        }
        return documentsURL
    }

    /// EN: Never read a ubiquitous placeholder; wait until iCloud reports a downloaded item.
    /// ES: Nunca leemos un marcador ubicuo; esperamos a que iCloud informe que el elemento está descargado.
    /// 中文：绝不读取 iCloud 占位文件，必须等待系统报告文件已下载。
    private func waitUntilCloudFileIsDownloaded(at url: URL,
                                                fileName: String,
                                                timeout: TimeInterval) async throws {
        let initialValues = try url.resourceValues(forKeys: [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ])

        guard initialValues.isUbiquitousItem == true else { return }
        if initialValues.ubiquitousItemDownloadingStatus == .downloaded
            || initialValues.ubiquitousItemDownloadingStatus == .current {
            return
        }

        do {
            try fileManager.startDownloadingUbiquitousItem(at: url)
        } catch {
            throw PTDataPersistenceError.iCloudReadFailed(error.localizedDescription)
        }

        let deadline = ProcessInfo.processInfo.systemUptime + (timeout.isFinite ? max(timeout, 0) : 0)
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            // Reconstruct the URL so previously cached resource values
            // cannot obscure a completed iCloud download.
            let refreshedURL = URL(fileURLWithPath: url.path)
            let values = try refreshedURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if values.ubiquitousItemDownloadingStatus == .downloaded
                || values.ubiquitousItemDownloadingStatus == .current {
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        throw PTDataPersistenceError.iCloudDownloadTimedOut(fileName)
    }
}
