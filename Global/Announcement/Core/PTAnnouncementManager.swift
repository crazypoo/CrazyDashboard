//
//  PTAnnouncementManager.swift
//  CrazyDashboard
//

import Foundation

extension Notification.Name {
    static let ptAnnouncementsDidChange = Notification.Name(
        "CrazyDashboard.PTAnnouncementsDidChange"
    )
}

public actor PTAnnouncementManager {
    public static let shared = PTAnnouncementManager()

    private let repository: PTAnnouncementRepository
    private let revisionStore: PTAnnouncementRevisionStore
    private var cache: [PTAnnouncement] = []
    private var configured: PTCloudKitConfiguration?
    private var configurationGeneration: UInt64 = 0
    private var refreshTail: Task<[PTAnnouncement], Error>?
    private var refreshID: UUID?
    private let maximumAdmittedRefreshes = 8
    private let maximumQueueWait: TimeInterval = 30
    private var admittedRefreshes = 0
    private var configuring = false

    public init(
        repository: PTAnnouncementRepository = .shared,
        revisionStore: PTAnnouncementRevisionStore = .shared
    ) {
        self.repository = repository
        self.revisionStore = revisionStore
    }

    public func configure(_ configuration: PTCloudKitConfiguration) async {
        guard configuring || configured != configuration else { return }
        configurationGeneration &+= 1
        let generation = configurationGeneration
        configuring = true
        // Finish admitted revision operations before switching repositories.
        let previous = refreshTail
        _ = try? await previous?.value
        guard generation == configurationGeneration else { return }
        await repository.configure(configuration)
        guard generation == configurationGeneration else { return }
        configured = configuration
        cache = []
        configuring = false
    }

    public func announcements() -> [PTAnnouncement] { cache }

    @discardableResult
    public func refresh(includeUnknownAsChange: Bool) async throws -> [PTAnnouncement] {
        try Task.checkCancellation()
        guard !configuring else { throw CancellationError() }
        guard admittedRefreshes < maximumAdmittedRefreshes else {
            throw URLError(.resourceUnavailable)
        }
        admittedRefreshes += 1
        defer { admittedRefreshes -= 1 }
        let deadline = ProcessInfo.processInfo.systemUptime + maximumQueueWait
        let generation = configurationGeneration
        let previous = refreshTail
        let id = UUID()
        // Preserve each caller's includeUnknown semantics and invocation
        // order; do not let a later remote response seed revisions first.
        let task = Task { [weak self] () throws -> [PTAnnouncement] in
            _ = try? await previous?.value
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime <= deadline else { throw URLError(.timedOut) }
            guard let self else { throw CancellationError() }
            return try await self.performRefresh(includeUnknownAsChange: includeUnknownAsChange, generation: generation)
        }
        refreshTail = task
        refreshID = id
        defer {
            if refreshID == id { refreshTail = nil; refreshID = nil }
        }
        // A cancelled list refresh may skip its queued read. Push work is
        // not cancelled merely because its awaiting UI has disappeared.
        if includeUnknownAsChange { return try await task.value }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private func performRefresh(includeUnknownAsChange: Bool, generation: UInt64) async throws -> [PTAnnouncement] {
        guard generation == configurationGeneration else { throw CancellationError() }
        let remote = try await repository.fetchActive()
        try Task.checkCancellation()
        guard generation == configurationGeneration else { throw CancellationError() }
        let currentBuild = Int(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        ) ?? 0
        let now = Int64(Date().timeIntervalSince1970 * 1000)

        let filtered = remote.filter { item in
            if let min = item.minimumBuild, currentBuild < min { return false }
            if let max = item.maximumBuild, currentBuild > max { return false }
            if let expires = item.expiresAtEpochMilliseconds, expires <= now { return false }
            return true
        }.sorted {
            $0.publishedAtEpochMilliseconds > $1.publishedAtEpochMilliseconds
        }

        let changedCache = cache != filtered
        cache = filtered
        let changes = await revisionStore.changedAnnouncements(
            from: filtered,
            includeUnknown: includeUnknownAsChange
        )
        if changedCache {
            await MainActor.run {
                NotificationCenter.default.post(
                    name: .ptAnnouncementsDidChange,
                    object: nil
                )
            }
        }
        return changes
    }
}
