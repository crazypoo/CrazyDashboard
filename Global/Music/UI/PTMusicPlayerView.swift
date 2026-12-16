//
//  PTMusicPlayerView.swift
//  CrazyDashboard
//

import UIKit
import MusicKit

@MainActor
public final class PTMusicPlayerView: UIView {

    public var onPlayPause: (() -> Void)?
    public var onPrevious: (() -> Void)?
    public var onNext: (() -> Void)?
    public var onShuffle: (() -> Void)?
    public var onRepeat: (() -> Void)?
    public var onSeek: ((TimeInterval) -> Void)?

    private let artworkImageView = UIImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let albumLabel = UILabel()

    private let currentTimeLabel = UILabel()
    private let durationLabel = UILabel()
    private let progressSlider = UISlider()

    private let shuffleButton = UIButton(type: .system)
    private let previousButton = UIButton(type: .system)
    private let playPauseButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let repeatButton = UIButton(type: .system)

    private var artworkTask: Task<Void, Never>?
    private var representedTrackID: String?
    private var representedArtworkURL: URL?
    private var latestTrack: PTMusicTrack?
    private var artworkRequestID: UUID?
    private var latestPlaybackTime: TimeInterval = 0
    private var latestProgress: Float = 0
    private var seekTrackID: String?
    private var renderedRepeatSymbol: String?
    private var currentDuration: TimeInterval = 0
    private var isUserSeeking = false
    private var suppressSeekUntilTouchEnds = false

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    public func render(_ snapshot: PTMusicPlaybackSnapshot) {
        let track = snapshot.track

        let title = track?.title ?? NSLocalizedString("暂无播放", comment: "")
        if titleLabel.text != title { titleLabel.text = title }
        if artistLabel.text != track?.artist { artistLabel.text = track?.artist }
        if albumLabel.text != track?.albumTitle { albumLabel.text = track?.albumTitle }

        if isUserSeeking, seekTrackID != track?.id || !snapshot.duration.isFinite || snapshot.duration <= 0 {
            // The original finger gesture belongs to the old track. Its
            // remaining valueChanged events are not accessibility actions.
            suppressSeekUntilTouchEnds = true
            isUserSeeking = false
            seekTrackID = nil
        }
        latestTrack = track
        currentDuration = snapshot.duration.isFinite ? max(0, snapshot.duration) : 0
        latestPlaybackTime = snapshot.currentTime.isFinite ? max(0, snapshot.currentTime) : 0
        latestProgress = snapshot.progress.isFinite ? Float(min(1, max(0, snapshot.progress))) : 0
        progressSlider.isEnabled = track != nil && currentDuration > 0

        if !isUserSeeking {
            if progressSlider.value != latestProgress { progressSlider.value = latestProgress }
            let time = Self.timeString(latestPlaybackTime)
            if currentTimeLabel.text != time { currentTimeLabel.text = time }
        }

        let duration = Self.timeString(snapshot.duration)
        if durationLabel.text != duration { durationLabel.text = duration }

        if playPauseButton.isSelected != snapshot.isPlaying { playPauseButton.isSelected = snapshot.isPlaying }
        let playbackLabel = snapshot.isPlaying
            ? NSLocalizedString("暂停", comment: "")
            : NSLocalizedString("播放", comment: "")
        if playPauseButton.accessibilityLabel != playbackLabel { playPauseButton.accessibilityLabel = playbackLabel }

        let shuffleTint = snapshot.shuffleEnabled ? tintColor : UIColor.secondaryLabel
        if shuffleButton.tintColor != shuffleTint { shuffleButton.tintColor = shuffleTint }
        if snapshot.shuffleEnabled { shuffleButton.accessibilityTraits.insert(.selected) }
        else { shuffleButton.accessibilityTraits.remove(.selected) }

        let repeatSymbol: String
        switch snapshot.repeatMode {
        case .none:
            repeatSymbol = "repeat"
            repeatButton.tintColor = .secondaryLabel

        case .all:
            repeatSymbol = "repeat"
            repeatButton.tintColor = tintColor

        case .one:
            repeatSymbol = "repeat.1"
            repeatButton.tintColor = tintColor
        }

        if renderedRepeatSymbol != repeatSymbol {
            renderedRepeatSymbol = repeatSymbol
            repeatButton.setImage(UIImage(systemName: repeatSymbol), for: .normal)
        }
        if snapshot.repeatMode != .none { repeatButton.accessibilityTraits.insert(.selected) }
        else { repeatButton.accessibilityTraits.remove(.selected) }
        repeatButton.accessibilityValue = snapshot.repeatMode == .one
            ? NSLocalizedString("单曲循环", comment: "")
            : (snapshot.repeatMode == .all ? NSLocalizedString("列表循环", comment: "") : NSLocalizedString("关闭", comment: ""))

        updateArtwork(track)
    }

    private func updateArtwork(_ track: PTMusicTrack?) {
        guard window != nil else { return }
        let url = track?.artwork?.url(width: 600, height: 600)
        guard representedTrackID != track?.id || representedArtworkURL != url else { return }

        representedTrackID = track?.id
        representedArtworkURL = url
        artworkTask?.cancel()
        artworkTask = nil
        artworkRequestID = nil
        artworkImageView.image = UIImage(systemName: "music.note")

        guard let track, url != nil else { return }
        let requestID = UUID()
        artworkRequestID = requestID
        artworkTask = Task { @MainActor [weak self] in
            let image = await PTMusicArtworkCache.shared.image(
                for: track.artwork,
                targetSize: CGSize(width: 600, height: 600)
            )
            guard !Task.isCancelled, let self,
                  self.window != nil,
                  self.artworkRequestID == requestID,
                  self.representedTrackID == track.id,
                  self.representedArtworkURL == url else { return }
            self.artworkTask = nil
            self.artworkImageView.image = image ?? UIImage(systemName: "music.note")
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            artworkTask?.cancel()
            artworkTask = nil
            artworkRequestID = nil
            representedTrackID = nil
            representedArtworkURL = nil
            if isUserSeeking || progressSlider.isTracking { suppressSeekUntilTouchEnds = true }
            isUserSeeking = false
            seekTrackID = nil
        } else {
            // A detached gesture cannot carry into a newly attached view.
            suppressSeekUntilTouchEnds = false
            updateArtwork(latestTrack)
        }
    }

    @MainActor deinit { artworkTask?.cancel() }

    private func setupUI() {
        backgroundColor = .black

        artworkImageView.translatesAutoresizingMaskIntoConstraints = false
        artworkImageView.contentMode = .scaleAspectFill
        artworkImageView.clipsToBounds = true
        artworkImageView.layer.cornerRadius = 18
        artworkImageView.backgroundColor = .secondarySystemBackground
        artworkImageView.image = UIImage(systemName: "music.note")

        titleLabel.font = .preferredFont(forTextStyle: .title2)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.textColor = .white

        artistLabel.font = .preferredFont(forTextStyle: .body)
        artistLabel.adjustsFontForContentSizeCategory = true
        artistLabel.textColor = .grayCA
        artistLabel.textAlignment = .center

        albumLabel.font = .preferredFont(forTextStyle: .caption1)
        albumLabel.adjustsFontForContentSizeCategory = true
        albumLabel.textColor = .grayCA
        albumLabel.textAlignment = .center
        albumLabel.numberOfLines = 1

        let metadataStack = UIStackView(arrangedSubviews: [
            titleLabel,
            artistLabel,
            albumLabel
        ])
        metadataStack.translatesAutoresizingMaskIntoConstraints = false
        metadataStack.axis = .vertical
        metadataStack.spacing = 5

        currentTimeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        currentTimeLabel.textColor = .grayCA
        currentTimeLabel.text = "0:00"

        durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        durationLabel.textColor = .grayCA
        durationLabel.textAlignment = .right
        durationLabel.text = "0:00"

        progressSlider.translatesAutoresizingMaskIntoConstraints = false
        progressSlider.minimumValue = 0
        progressSlider.maximumValue = 1
        progressSlider.addTarget(self, action: #selector(sliderTouchDown), for: .touchDown)
        progressSlider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        progressSlider.addTarget(
            self,
            action: #selector(sliderTouchEnded),
            for: [.touchUpInside, .touchUpOutside]
        )
        progressSlider.addTarget(self, action: #selector(sliderTouchCancelled), for: .touchCancel)
        progressSlider.accessibilityLabel = NSLocalizedString("播放进度", comment: "")

        let progressStack = UIStackView(arrangedSubviews: [
            currentTimeLabel,
            progressSlider,
            durationLabel
        ])
        progressStack.translatesAutoresizingMaskIntoConstraints = false
        progressStack.axis = .horizontal
        progressStack.alignment = .center
        progressStack.spacing = 8

        currentTimeLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true
        durationLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true

        configureButton(shuffleButton, symbol: "shuffle", action: #selector(shuffleTapped))
        configureButton(previousButton, symbol: "backward.fill", action: #selector(previousTapped))
        configureButton(playPauseButton, symbol: "play.fill", action: #selector(playPauseTapped))
        configureButton(nextButton, symbol: "forward.fill", action: #selector(nextTapped))
        configureButton(repeatButton, symbol: "repeat", action: #selector(repeatTapped))
        playPauseButton.setImage(UIImage(systemName: "pause.fill"), for: .selected)
        playPauseButton.accessibilityLabel = NSLocalizedString("播放", comment: "")
        previousButton.accessibilityLabel = NSLocalizedString("上一首", comment: "")
        nextButton.accessibilityLabel = NSLocalizedString("下一首", comment: "")
        shuffleButton.accessibilityLabel = NSLocalizedString("随机播放", comment: "")
        repeatButton.accessibilityLabel = NSLocalizedString("循环播放", comment: "")
        artworkImageView.isAccessibilityElement = false

//        playPauseButton.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
//            pointSize: 34,
//            weight: .semibold
//        )

        let controlsStack = UIStackView(arrangedSubviews: [
            shuffleButton,
            previousButton,
            playPauseButton,
            nextButton,
            repeatButton
        ])
        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.axis = .horizontal
        controlsStack.distribution = .equalSpacing
        controlsStack.alignment = .center

        addSubview(artworkImageView)
        addSubview(metadataStack)
        addSubview(progressStack)
        addSubview(controlsStack)

        NSLayoutConstraint.activate([
            artworkImageView.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            artworkImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            artworkImageView.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.72),
            artworkImageView.heightAnchor.constraint(equalTo: artworkImageView.widthAnchor),
            artworkImageView.widthAnchor.constraint(lessThanOrEqualToConstant: 360),

            metadataStack.topAnchor.constraint(equalTo: artworkImageView.bottomAnchor, constant: 20),
            metadataStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            metadataStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),

            progressStack.topAnchor.constraint(equalTo: metadataStack.bottomAnchor, constant: 18),
            progressStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            progressStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            controlsStack.topAnchor.constraint(equalTo: progressStack.bottomAnchor, constant: 16),
            controlsStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            controlsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            controlsStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),

            playPauseButton.widthAnchor.constraint(equalToConstant: 58),
            playPauseButton.heightAnchor.constraint(equalToConstant: 58)
        ])
    }

    private func configureButton(
        _ button: UIButton,
        symbol: String,
        action: Selector
    ) {
        button.setImage(UIImage(systemName: symbol), for: .normal)
//        button.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
//            pointSize: 22,
//            weight: .medium
//        )
        button.addTarget(self, action: action, for: .touchUpInside)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    @objc private func playPauseTapped() {
        // Shared MusicKit state is authoritative; no optimistic play state.
        onPlayPause?()
    }

    @objc private func previousTapped() {
        onPrevious?()
    }

    @objc private func nextTapped() {
        onNext?()
    }

    @objc private func shuffleTapped() {
        onShuffle?()
    }

    @objc private func repeatTapped() {
        onRepeat?()
    }

    @objc private func sliderTouchDown() {
        guard progressSlider.isEnabled, latestTrack != nil else { return }
        suppressSeekUntilTouchEnds = false
        isUserSeeking = true
        seekTrackID = latestTrack?.id
    }

    @objc private func sliderChanged() {
        guard window != nil, progressSlider.isEnabled, !suppressSeekUntilTouchEnds else { return }
        if progressSlider.isTracking && !isUserSeeking { return }
        let proposedTime = TimeInterval(progressSlider.value) * currentDuration
        guard proposedTime.isFinite else { return }
        currentTimeLabel.text = Self.timeString(proposedTime)
        // VoiceOver/keyboard adjustments can emit valueChanged without
        // touchDown or touchUp; deliver those explicit adjustments too.
        if !isUserSeeking { onSeek?(proposedTime) }
    }

    @objc private func sliderTouchEnded() {
        guard window != nil, progressSlider.isEnabled, !suppressSeekUntilTouchEnds,
              isUserSeeking, seekTrackID == latestTrack?.id else {
            sliderTouchCancelled()
            return
        }
        let proposedTime = TimeInterval(progressSlider.value) * currentDuration
        isUserSeeking = false
        seekTrackID = nil
        if proposedTime.isFinite { onSeek?(proposedTime) }
    }

    @objc private func sliderTouchCancelled() {
        suppressSeekUntilTouchEnds = false
        isUserSeeking = false
        seekTrackID = nil
        progressSlider.value = latestProgress
        currentTimeLabel.text = Self.timeString(latestPlaybackTime)
    }

    private static func timeString(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0,
              let total = Int(exactly: seconds.rounded(.down)) else { return "0:00" }
        let minutes = total / 60
        let remainder = total % 60

        return "\(minutes):\(String(format: "%02d", remainder))"
    }
}
