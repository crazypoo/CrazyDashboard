//
//  PTLyricsViewController.swift
//  CrazyDashboard
//
//  EN: Presents read-only lyrics and automatically leaves the page when riding starts.
//  ES: Presenta letras de solo lectura y abandona la página cuando comienza la marcha.
//  中文：展示只读歌词，并在开始骑行时自动离开页面。
//

import UIKit
import MediaPlayer
import SnapKit
import PooTools

@MainActor
final class PTLyricsViewController: PTMotoBaseViewController {
    private let snapshot: PTNowPlayingTrackSnapshot
    private let document: PTLyricsDocument
    private let artwork: UIImage?
    private let musicPlayer = MPMusicPlayerController.systemMusicPlayer

    private let artworkImageView = UIImageView()
    private let scrollView = UIScrollView()
    private let lyricsStack = UIStackView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let sourceLabel = UILabel()
    private var lyricLabels: [UILabel] = []
    private var playbackTimer: Timer?
    private var activeLineIndex = -1
    private var playbackObserver: NSObjectProtocol?
    private var playbackObservationGeneration: UInt64 = 0
    private var hasStyledLyrics = false
    // Prefix maximum preserves the previous lastIndex(where:) rule even
    // for a decoded document with unsorted or equal timestamps.
    private lazy var timedLineIndex: [(time: TimeInterval, line: Int)] = {
        let entries: [(time: TimeInterval, line: Int)] = document.lines.enumerated().compactMap { index, lyric in
            guard let time = lyric.startTime, time.isFinite else { return nil }
            return (time, index)
        }
        var last = -1
        return entries.sorted {
            $0.time == $1.time ? $0.line < $1.line : $0.time < $1.time
        }.map { entry in
            last = max(last, entry.line)
            return (entry.time, last)
        }
    }()

    private func lineIndex(at time: TimeInterval) -> Int {
        guard time.isFinite else { return -1 }
        var low = 0
        var high = timedLineIndex.count
        while low < high {
            let mid = low + (high - low) / 2
            if timedLineIndex[mid].time <= time { low = mid + 1 }
            else { high = mid }
        }
        return low == 0 ? -1 : timedLineIndex[low - 1].line
    }

    private func lyricFont(active: Bool) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: active ? 21 : 18, weight: active ? .bold : .regular),
            compatibleWith: traitCollection
        )
    }

    var isFullLyricsAllowed: (() -> Bool)?

    init(snapshot: PTNowPlayingTrackSnapshot, document: PTLyricsDocument, artwork: UIImage?) {
        self.snapshot = snapshot
        self.document = document
        self.artwork = artwork
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        populateLyrics()
    }

    private func beginPlaybackObservation() {
        guard playbackObserver == nil else { return }
        playbackObservationGeneration &+= 1
        let generation = playbackObservationGeneration
        playbackObserver = NotificationCenter.default.addObserver(
            forName: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: musicPlayer,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.playbackObserver != nil,
                      self.playbackObservationGeneration == generation else { return }
                self.nowPlayingItemDidChange()
            }
        }
        musicPlayer.beginGeneratingPlaybackNotifications()
    }

    private func endPlaybackObservation() {
        guard let observer = playbackObserver else { return }
        playbackObservationGeneration &+= 1
        playbackObserver = nil
        NotificationCenter.default.removeObserver(observer)
        musicPlayer.endGeneratingPlaybackNotifications()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard canDisplayDocument else {
            dismiss(animated: true)
            return
        }
        beginPlaybackObservation()
        startPlaybackTimer()
        updateActiveLine()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopPlaybackTimer()
        endPlaybackObservation()
    }

    @MainActor deinit {
        stopPlaybackTimer()
        endPlaybackObservation()
    }

    private func setupUI() {
        view.backgroundColor = .black

        artworkImageView.image = artwork
        artworkImageView.contentMode = .scaleAspectFill
        artworkImageView.clipsToBounds = true
        artworkImageView.alpha = 0.18

        let blurView = UIVisualEffectView(effect: UIAccessibility.isReduceTransparencyEnabled
                                          ? nil : UIBlurEffect(style: .systemChromeMaterialDark))
        blurView.isUserInteractionEnabled = false

        let overlayView = UIView()
        overlayView.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        overlayView.isUserInteractionEnabled = false

        let closeButton = UIButton(type: .system)
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.tintColor = .white
        closeButton.accessibilityLabel = PTDashboardConfig.languageFunc(text: "button_cancel")
        closeButton.addAction(UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        }, for: .touchUpInside)

        titleLabel.text = snapshot.title
        titleLabel.textColor = .white
        titleLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2

        artistLabel.text = snapshot.artist
        artistLabel.textColor = .lightGray
        artistLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .medium))
        artistLabel.adjustsFontForContentSizeCategory = true
        artistLabel.textAlignment = .center
        artistLabel.numberOfLines = 1

        sourceLabel.text = document.source == .lrclib
            ? PTDashboardConfig.languageFunc(text: "lyrics_source_lrclib")
            : PTDashboardConfig.languageFunc(text: "lyrics_source_embedded")
        sourceLabel.textColor = UIColor.white.withAlphaComponent(0.5)
        sourceLabel.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .regular))
        sourceLabel.adjustsFontForContentSizeCategory = true
        sourceLabel.numberOfLines = 0
        sourceLabel.textAlignment = .center

        lyricsStack.axis = .vertical
        lyricsStack.alignment = .fill
        lyricsStack.spacing = 14
        lyricsStack.layoutMargins = UIEdgeInsets(top: 18, left: 20, bottom: 36, right: 20)
        lyricsStack.isLayoutMarginsRelativeArrangement = true

        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false

        view.addSubview(artworkImageView)
        view.addSubview(blurView)
        view.addSubview(overlayView)
        view.addSubview(closeButton)
        view.addSubview(titleLabel)
        view.addSubview(artistLabel)
        view.addSubview(sourceLabel)
        view.addSubview(scrollView)
        scrollView.addSubview(lyricsStack)

        artworkImageView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        blurView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        overlayView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        closeButton.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide).offset(12)
            make.trailing.equalToSuperview().inset(18)
            make.size.equalTo(44)
        }
        titleLabel.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide).offset(18)
            make.leading.trailing.equalToSuperview().inset(58)
        }
        artistLabel.snp.makeConstraints { make in
            make.top.equalTo(titleLabel.snp.bottom).offset(4)
            make.leading.trailing.equalToSuperview().inset(36)
        }
        sourceLabel.snp.makeConstraints { make in
            make.top.equalTo(artistLabel.snp.bottom).offset(3)
            make.leading.trailing.equalToSuperview().inset(36)
        }
        scrollView.snp.makeConstraints { make in
            make.top.equalTo(sourceLabel.snp.bottom).offset(12)
            make.leading.trailing.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom)
        }
        lyricsStack.snp.makeConstraints { make in
            make.edges.equalTo(scrollView.contentLayoutGuide)
            make.width.equalTo(scrollView.frameLayoutGuide)
        }
    }

    private func populateLyrics() {
        if document.isInstrumental {
            let label = makeLyricLabel(text: PTDashboardConfig.languageFunc(text: "lyrics_instrumental"))
            label.textColor = PTDashboardConfig.shared.appMainColor
            lyricsStack.addArrangedSubview(label)
            lyricLabels = [label]
            return
        }

        lyricLabels = document.lines.map { line in
            makeLyricLabel(text: line.text)
        }
        for label in lyricLabels {
            lyricsStack.addArrangedSubview(label)
        }
    }

    private func makeLyricLabel(text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = UIColor.white.withAlphaComponent(0.72)
        label.font = lyricFont(active: false)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.isAccessibilityElement = true
        return label
    }

    private func startPlaybackTimer() {
        stopPlaybackTimer()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.playbackTimerFired(timer)
            }
        }
        playbackTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // EN: UIKit invokes the timer callback on the main run loop, preserving view isolation.
    // ES: UIKit invoca el temporizador en el bucle principal y conserva el aislamiento de la vista.
    // 中文：UIKit 会在主运行循环中调用定时器，保持页面状态的主线程隔离。
    @objc private func playbackTimerFired(_ timer: Timer) {
        guard playbackTimer === timer else { timer.invalidate(); return }
        guard canDisplayDocument else {
            stopPlaybackTimer()
            endPlaybackObservation()
            dismiss(animated: true)
            return
        }
        updateActiveLine()
    }

    private var canDisplayDocument: Bool {
        (isFullLyricsAllowed?() ?? false)
            && (document.source != .lrclib || PTLyricsSettings.onlineLookupEnabled)
    }

    private func stopPlaybackTimer() {
        playbackTimer?.invalidate()
        playbackTimer = nil
    }

    private func updateActiveLine() {
        guard !timedLineIndex.isEmpty, viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
        let currentTime = musicPlayer.currentPlaybackTime
        guard currentTime.isFinite else { return }
        let newIndex = lineIndex(at: max(0, currentTime))
        guard !hasStyledLyrics || newIndex != activeLineIndex else { return }
        let previousIndex = activeLineIndex
        activeLineIndex = newIndex
        let indices = hasStyledLyrics ? Array(Set([previousIndex, newIndex])) : Array(lyricLabels.indices)
        hasStyledLyrics = true

        UIView.performWithoutAnimation {
            for index in indices where lyricLabels.indices.contains(index) {
                let label = lyricLabels[index]
                let isActive = index == newIndex
                label.textColor = isActive ? PTDashboardConfig.shared.appMainColor : UIColor.white.withAlphaComponent(0.62)
                label.font = lyricFont(active: isActive)
                label.alpha = isActive ? 1 : 0.82
            }
        }

        guard newIndex >= 0, newIndex < lyricLabels.count else { return }
        let label = lyricLabels[newIndex]
        let rect = label.convert(label.bounds, to: scrollView)
        let targetY = max(0, rect.midY - scrollView.bounds.height / 2)
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        scrollView.setContentOffset(CGPoint(x: 0, y: min(targetY, maxY)), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func nowPlayingItemDidChange() {
        // EN: A full lyric page must never remain attached to a song that is no longer playing.
        // ES: La página completa nunca debe permanecer vinculada a una canción que ya no se reproduce.
        // 中文：完整歌词页不能继续显示已经切换掉的歌曲。
        dismiss(animated: true)
    }
}
