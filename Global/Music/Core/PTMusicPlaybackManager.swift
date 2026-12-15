//
//  PTMusicPlaybackManager.swift
//  CrazyDashboard
//

import Foundation
import Combine
import MusicKit

public enum PTMusicPlaybackError: LocalizedError {
    case emptyQueue

    public var errorDescription: String? {
        switch self {
        case .emptyQueue:
            return "没有可播放的音乐。"
        }
    }
}

@MainActor
public final class PTMusicPlaybackManager: ObservableObject {

    public static let shared = PTMusicPlaybackManager()

    public let systemPlayer = SystemMusicPlayer.shared
    public let applicationPlayer = ApplicationMusicPlayer.shared

    @Published public private(set) var mode: PTMusicPlayerMode = .system
    @Published public private(set) var snapshot: PTMusicPlaybackSnapshot = .empty(mode: .system)
    @Published public private(set) var lastErrorDescription: String?

    private var cancellables = Set<AnyCancellable>()
    private var progressTimer: AnyCancellable?
    private var refreshTask: Task<Void, Never>?
    private var playbackGeneration: UInt64 = 0
    // Track only calls actually issued by this manager, not external
    // MusicKit playback or the PTT/navigation audio session.
    private var inFlightPlayCount: [PTMusicPlayerMode: Int] = [:]
    private var deferredPauseModes = Set<PTMusicPlayerMode>()

    private init() {
        bindPlayerObservers()
        refreshSnapshot()
    }

    public func setMode(_ newMode: PTMusicPlayerMode) {
        guard mode != newMode else { return }

        playbackGeneration &+= 1
        mode = newMode
        lastErrorDescription = nil
        refreshSnapshot()
    }

    public func refresh() {
        refreshSnapshot()
    }

    public func play() async throws {
        let generation = beginPlaybackOperation()
        let selectedMode = mode
        let player = activePlayer
        deferredPauseModes.remove(selectedMode)
        do {
            try Task.checkCancellation()
            try await issuePlay(player, mode: selectedMode)
            try requireCurrentPlayback(generation)
            lastErrorDescription = nil
            refreshSnapshot()
        } catch {
            try requireCurrentPlayback(generation)
            publishPlaybackError(error, generation: generation)
            throw error
        }
    }

    public func pause() {
        playbackGeneration &+= 1
        if inFlightPlayCount[mode, default: 0] > 0 {
            deferredPauseModes.insert(mode)
        }
        activePlayer.pause()
        refreshSnapshot()
    }

    public func togglePlayPause() async throws {
        if snapshot.isPlaying {
            pause()
        } else {
            try await play()
        }
    }

    public func next() async throws {
        let generation = beginPlaybackOperation()
        let player = activePlayer
        do {
            try Task.checkCancellation()
            try await player.skipToNextEntry()
            try requireCurrentPlayback(generation)
            lastErrorDescription = nil
            refreshSnapshot()
        } catch {
            try requireCurrentPlayback(generation)
            publishPlaybackError(error, generation: generation)
            throw error
        }
    }

    public func previous() async throws {
        let generation = beginPlaybackOperation()
        let player = activePlayer
        do {
            try Task.checkCancellation()
            try await player.skipToPreviousEntry()
            try requireCurrentPlayback(generation)
            lastErrorDescription = nil
            refreshSnapshot()
        } catch {
            try requireCurrentPlayback(generation)
            publishPlaybackError(error, generation: generation)
            throw error
        }
    }

    public func seek(to seconds: TimeInterval) {
        guard seconds.isFinite else { return }
        let upperBound = snapshot.duration > 0 ? snapshot.duration : seconds
        activePlayer.playbackTime = min(max(seconds, 0), max(upperBound, 0))
        refreshSnapshot()
    }

    public func setShuffleEnabled(_ enabled: Bool) {
        activePlayer.state.shuffleMode = enabled ? .songs : .off
        refreshSnapshot()
    }

    public func setRepeatMode(_ repeatMode: PTMusicRepeatMode) {
        switch repeatMode {
        case .none:
            activePlayer.state.repeatMode = MusicPlayer.RepeatMode.none
        case .one:
            activePlayer.state.repeatMode = .one
        case .all:
            activePlayer.state.repeatMode = .all
        }

        refreshSnapshot()
    }

    public func cycleRepeatMode() {
        switch snapshot.repeatMode {
        case .none:
            setRepeatMode(.all)
        case .all:
            setRepeatMode(.one)
        case .one:
            setRepeatMode(.none)
        }
    }

    // MARK: - Play concrete music

    public func play(
        song: Song,
        mode preferredMode: PTMusicPlayerMode? = nil
    ) async throws {
        try await play(
            songs: [song],
            startingAt: song,
            mode: preferredMode
        )
    }

    public func play(
        songs: [Song],
        startingAt: Song? = nil,
        mode preferredMode: PTMusicPlayerMode? = nil
    ) async throws {
        guard !songs.isEmpty else {
            throw PTMusicPlaybackError.emptyQueue
        }

        if let preferredMode {
            setMode(preferredMode)
        }

        let startingSong = startingAt ?? songs.first
        let generation = beginPlaybackOperation()
        deferredPauseModes.remove(mode)

        do {
            try requireCurrentPlayback(generation)
            switch mode {
            case .system:
                systemPlayer.queue = MusicPlayer.Queue(
                    for: songs,
                    startingAt: startingSong
                )
                try await systemPlayer.prepareToPlay()
                try requireCurrentPlayback(generation)
                try await issuePlay(systemPlayer, mode: .system)

            case .application:
                applicationPlayer.queue = ApplicationMusicPlayer.Queue(
                    for: songs,
                    startingAt: startingSong
                )
                try await applicationPlayer.prepareToPlay()
                try requireCurrentPlayback(generation)
                try await issuePlay(applicationPlayer, mode: .application)
            }

            try requireCurrentPlayback(generation)
            lastErrorDescription = nil
            refreshSnapshot()
        } catch {
            try requireCurrentPlayback(generation)
            publishPlaybackError(error, generation: generation)
            throw error
        }
    }


public func play(
    track: Track,
    mode preferredMode: PTMusicPlayerMode? = nil
) async throws {
    try await play(
        tracks: [track],
        startingAt: track,
        mode: preferredMode
    )
}

public func play(
    tracks: [Track],
    startingAt: Track? = nil,
    mode preferredMode: PTMusicPlayerMode? = nil
) async throws {
    guard !tracks.isEmpty else {
        throw PTMusicPlaybackError.emptyQueue
    }

    if let preferredMode {
        setMode(preferredMode)
    }

    let startingTrack = startingAt ?? tracks.first
    let generation = beginPlaybackOperation()
    deferredPauseModes.remove(mode)

    do {
        try requireCurrentPlayback(generation)
        switch mode {
        case .system:
            systemPlayer.queue = MusicPlayer.Queue(
                for: tracks,
                startingAt: startingTrack
            )
            try await systemPlayer.prepareToPlay()
            try requireCurrentPlayback(generation)
            try await issuePlay(systemPlayer, mode: .system)

        case .application:
            applicationPlayer.queue = ApplicationMusicPlayer.Queue(
                for: tracks,
                startingAt: startingTrack
            )
            try await applicationPlayer.prepareToPlay()
            try requireCurrentPlayback(generation)
            try await issuePlay(applicationPlayer, mode: .application)
        }

        try requireCurrentPlayback(generation)
        lastErrorDescription = nil
        refreshSnapshot()
    } catch {
        try requireCurrentPlayback(generation)
        publishPlaybackError(error, generation: generation)
        throw error
    }
}

    /// Appends a song to CrazyDashboard's independent Riding Queue.
    /// This intentionally does not mutate the SystemMusicPlayer queue.
    public func appendToRidingQueue(_ song: Song) async throws {
        let generation = playbackGeneration
        do {
            try Task.checkCancellation()
            try await applicationPlayer.queue.insert(song, position: .tail)
            guard playbackGeneration == generation, !Task.isCancelled else { return }
            lastErrorDescription = nil

            if mode == .application {
                refreshSnapshot()
            }
        } catch {
            try requireCurrentPlayback(generation)
            publishPlaybackError(error, generation: generation)
            throw error
        }
    }

    public func playNextInRidingQueue(_ song: Song) async throws {
        let generation = playbackGeneration
        do {
            try Task.checkCancellation()
            try await applicationPlayer.queue.insert(song, position: .afterCurrentEntry)
            guard playbackGeneration == generation, !Task.isCancelled else { return }
            lastErrorDescription = nil

            if mode == .application {
                refreshSnapshot()
            }
        } catch {
            try requireCurrentPlayback(generation)
            publishPlaybackError(error, generation: generation)
            throw error
        }
    }

    private func issuePlay(_ player: MusicPlayer, mode selectedMode: PTMusicPlayerMode) async throws {
        try Task.checkCancellation()
        inFlightPlayCount[selectedMode, default: 0] += 1
        defer {
            // MusicKit may finish a previously issued play after a local
            // pause. Reapply only that explicit pause, unless superseded by
            // a newer play on the same player. Never pause the other mode.
            if deferredPauseModes.contains(selectedMode) {
                player.pause()
                if mode == selectedMode { refreshSnapshot() }
            }
            let remaining = max(0, inFlightPlayCount[selectedMode, default: 1] - 1)
            if remaining == 0 {
                inFlightPlayCount[selectedMode] = nil
                deferredPauseModes.remove(selectedMode)
            } else {
                inFlightPlayCount[selectedMode] = remaining
            }
        }
        try await player.play()
    }

    private func beginPlaybackOperation() -> UInt64 {
        playbackGeneration &+= 1
        return playbackGeneration
    }

    private func requireCurrentPlayback(_ generation: UInt64) throws {
        try Task.checkCancellation()
        guard playbackGeneration == generation else { throw CancellationError() }
    }

    private func publishPlaybackError(_ error: Error, generation: UInt64) {
        guard playbackGeneration == generation, !Task.isCancelled,
              !(error is CancellationError) else { return }
        lastErrorDescription = error.localizedDescription
        refreshSnapshot()
    }

    // MARK: - Snapshot

    private var activePlayer: MusicPlayer {
        switch mode {
        case .system:
            return systemPlayer
        case .application:
            return applicationPlayer
        }
    }

    private var activeEntry: MusicPlayer.Queue.Entry? {
        switch mode {
        case .system:
            return systemPlayer.queue.currentEntry
        case .application:
            return applicationPlayer.queue.currentEntry
        }
    }

    private func refreshSnapshot() {
        let player = activePlayer
        let state = player.state

        let track = activeEntry.map {
            PTMusicTrack(
                entry: $0,
                source: mode == .system ? .systemPlayer : .applicationPlayer
            )
        }

        let repeatMode: PTMusicRepeatMode
        switch state.repeatMode ?? .none {
        case .one:
            repeatMode = .one
        case .all:
            repeatMode = .all
        case .none:
            repeatMode = .none
        @unknown default:
            repeatMode = .none
        }

        let playbackTime = player.playbackTime
        let nextSnapshot = PTMusicPlaybackSnapshot(
            mode: mode,
            track: track,
            currentTime: playbackTime.isFinite ? max(0, playbackTime) : 0,
            status: PTMusicPlaybackStatus(state.playbackStatus),
            shuffleEnabled: state.shuffleMode == .songs,
            repeatMode: repeatMode
        )

        if snapshot != nextSnapshot { snapshot = nextSnapshot }
        updateProgressTimerIfNeeded()
    }

    // MARK: - Observation

    private func bindPlayerObservers() {
        systemPlayer.state.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleSnapshotRefresh()
            }
            .store(in: &cancellables)

        systemPlayer.queue.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleSnapshotRefresh()
            }
            .store(in: &cancellables)

        applicationPlayer.state.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleSnapshotRefresh()
            }
            .store(in: &cancellables)

        applicationPlayer.queue.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleSnapshotRefresh()
            }
            .store(in: &cancellables)
    }

    private func scheduleSnapshotRefresh() {
        /*
         objectWillChange is delivered before the observable value mutates.
         Yield once so we read the post-change MusicKit state.
        */
        guard refreshTask == nil else { return }
        refreshTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.refreshTask = nil
            guard !Task.isCancelled else { return }
            self.refreshSnapshot()
        }
    }

    private func updateProgressTimerIfNeeded() {
        if snapshot.isPlaying {
            guard progressTimer == nil else { return }

            progressTimer = Timer.publish(
                every: 0.5,
                on: .main,
                in: .common
            )
            .autoconnect()
            .sink { [weak self] _ in
                self?.refreshSnapshot()
            }
        } else {
            progressTimer?.cancel()
            progressTimer = nil
        }
    }
}
