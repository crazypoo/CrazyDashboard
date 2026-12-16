//
//  PTNowPlayingView.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 7/6/2026.
//

import UIKit
import MediaPlayer
import SnapKit 
import PooTools

@objcMembers
public class PTMarqueeLabel: UIView {

    private let label = UILabel()

    // 🌟 核心修复 1：状态锁缓存，避免重复渲染
    private var lastText: String?
    private var lastSize: CGSize = .zero
    private var presentationActive = true

    public var text: String? {
        didSet {
            // 只有当文本真正发生改变时，才重置动画
            guard text != lastText else { return }
            lastText = text
            label.text = text
            triggerMarquee()
        }
    }

    public var textColor: UIColor = .white {
        didSet { label.textColor = textColor }
    }

    public var font: UIFont = UIFont.systemFont(ofSize: 14) {
        didSet {
            if oldValue != font { label.font = font; triggerMarquee() }
        }
    }

    public var textAlignment: NSTextAlignment = .center {
        didSet { if oldValue != textAlignment { triggerMarquee() } }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        self.clipsToBounds = true
        addSubview(label)
        NotificationCenter.default.addObserver(self, selector: #selector(motionPreferenceChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // 🌟 核心修复 2：只有当 AutoLayout 计算出的真实宽度发生变化时，才触发动画
        if bounds.size != lastSize {
            lastSize = bounds.size
            triggerMarquee()
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        triggerMarquee()
    }

    func setPresentationActive(_ active: Bool) {
        guard presentationActive != active else { return }
        presentationActive = active
        triggerMarquee()
    }

    @objc private func motionPreferenceChanged() { triggerMarquee() }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func triggerMarquee() {
        label.layer.removeAllAnimations()
        label.transform = .identity

        label.sizeToFit()
        let textWidth = label.bounds.width
        let viewWidth = self.bounds.width

        guard viewWidth > 0, let text = text, !text.isEmpty else { return }

        guard presentationActive, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            label.frame = bounds
            label.textAlignment = textAlignment
            return
        }

        if textWidth > viewWidth {
            label.frame = CGRect(x: 0, y: 0, width: textWidth, height: self.bounds.height)
            label.textAlignment = .left

            let overstep = textWidth - viewWidth + 20
            let duration = TimeInterval(overstep) / 25.0

            UIView.animate(withDuration: duration,
                           delay: 1.5,
                           options: [.autoreverse, .repeat, .curveEaseInOut],
                           animations: {
                self.label.transform = CGAffineTransform(translationX: -overstep, y: 0)
            }, completion: nil)

        } else {
            label.frame = self.bounds
            label.textAlignment = self.textAlignment
        }
    }
}

@objcMembers
public class PTNowPlayingView: UIView {
    
    private let artworkImageView = UIImageView()
    private let titleLabel = PTMarqueeLabel()
    private let artistLabel = PTMarqueeLabel()
    private let lyricLabel = UILabel()
    private let timeLabel = UILabel()
    private let musicPlayer = MPMusicPlayerController.systemMusicPlayer
    private var progressTimer: Timer?
    private var lyricsTask: Task<Void, Never>?
    private var lyricsGeneration: UInt64 = 0
    private var loadedLyricsOnlinePreference: Bool?
    private var isObservingPlayback = false
    private var ordinaryPresentationActive = false
    // EN: Artwork is refreshed only when the represented track changes.
    // ES: La portada solo se actualiza cuando cambia la pista representada.
    // 中文：只有当前展示的歌曲发生变化时才重新加载封面。
    private var renderedArtworkTrackIdentifier: String?
    private var artworkRequestGeneration = 0
    private var pendingEmptyStateWorkItem: DispatchWorkItem?
    private var emptyStateGeneration: UInt64 = 0
    private var artworkRetryWorkItem: DispatchWorkItem?
    private var attemptedArtworkWasMissing = false
    private var renderedBatteryState: UIDevice.BatteryState?
    private var renderedBatteryText: String?
    private var renderedBatteryLow = false
    private var renderedRingSize: CGSize?
    private let trackLayer = CAShapeLayer()
    private let progressLayer = CAShapeLayer()

    // EN: These callbacks keep presentation and safety policy in the dashboard controller.
    // ES: Estos callbacks mantienen la presentación y la política de seguridad en el controlador del tablero.
    // 中文：这些回调让页面展示和安全策略继续由 Dashboard 控制器负责。
    public var onLyricsTap: (() -> Void)?
    public var onOnlineLyricsConsentRequired: (() -> Void)?
    private(set) var currentTrackSnapshot: PTNowPlayingTrackSnapshot?
    private(set) var currentLyricsDocument: PTLyricsDocument?
    private(set) var lyricsState: PTLyricsDisplayState = .idle
    var currentArtwork: UIImage? { artworkImageView.image }

    // EN: Only decorative music-card surfaces consume artwork theme tokens.
    // ES: Solo las superficies decorativas de la tarjeta musical consumen los tokens de portada.
    // 中文：只有音乐卡片的装饰表面使用封面主题令牌。
    @MainActor
    func applyDashboardTheme(_ tokens: PTDashboardThemeTokens) {
        // EN: Keep media-card opacity independent from vehicle-context transitions.
        // ES: Mantén la opacidad de la tarjeta independiente de las transiciones del contexto del vehículo.
        // 中文：音乐卡片透明度与车辆上下文切换解耦，避免连接状态变化导致闪烁。
        let opacity: CGFloat = 0.92
        backgroundColor = tokens.cardStartColor.withAlphaComponent(0.62 * opacity)
        trackLayer.strokeColor = tokens.ambientColor.withAlphaComponent(0.32 * opacity).cgColor
        progressLayer.strokeColor = tokens.glowColor.withAlphaComponent(max(0.18, opacity)).cgColor
        titleLabel.textColor = tokens.primaryTextColor
        artistLabel.textColor = tokens.secondaryTextColor
        lyricLabel.textColor = tokens.glowColor
        timeLabel.textColor = tokens.secondaryTextColor
    }

    private lazy var batteryLevel = {
        let view = PTActionLayoutButton()
        view.layoutStyle = .upImageDownTitle
        view.imageSize = .init(width: 24, height: 24)
        view.midSpacing = 0
        view.setTitleColor(.white, state: .normal)
        view.setTitleFont(.appfont(size: 14,bold:true), state: .normal)
        view.setImage(UIImage(.bolt.circle).withTintColor(.white, renderingMode: .alwaysOriginal), state: .normal)
        view.isUserInteractionEnabled = false
        return view
    }()
    
    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        setupNotifications()
        setupGestures() // 🌟 新增：初始化手势控制
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @MainActor deinit {
        deactivatePlaybackObservers()
        NotificationCenter.default.removeObserver(self)
        lyricsTask?.cancel()
        pendingEmptyStateWorkItem?.cancel()
        artworkRetryWorkItem?.cancel()
        stopTimer()
    }
    
    private func setupGestures() {
        // 🚨 必须开启用户交互，否则手势无效
        self.isUserInteractionEnabled = true
        artworkImageView.isUserInteractionEnabled = true
        
        // 1. 单击封面：播放/暂停
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handlePlayPauseTap))
        artworkImageView.addGestureRecognizer(tapGesture)
        
        // 2. 左滑：下一首 (Next Track)
        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeLeft))
        swipeLeft.direction = .left
        self.addGestureRecognizer(swipeLeft)
        
        // 3. 右滑：上一首 (Previous Track)
        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeRight))
        swipeRight.direction = .right
        self.addGestureRecognizer(swipeRight)

        let lyricsTap = UITapGestureRecognizer(target: self, action: #selector(handleLyricsTap))
        lyricLabel.isUserInteractionEnabled = true
        lyricLabel.addGestureRecognizer(lyricsTap)
        artworkImageView.isAccessibilityElement = true
        artworkImageView.accessibilityTraits = .button
        lyricLabel.isAccessibilityElement = true
        lyricLabel.accessibilityTraits.insert(.button)
        lyricLabel.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: PTDashboardConfig.languageFunc(text: "lyrics_title"),
                                        target: self, selector: #selector(accessibilityOpenLyrics))
        ]
        updatePlaybackAccessibility()
    }

    private func updatePlaybackAccessibility() {
        let playing = musicPlayer.playbackState == .playing
        let label = playing ? NSLocalizedString("暂停", comment: "") : NSLocalizedString("播放", comment: "")
        guard artworkImageView.accessibilityLabel != label || artworkImageView.accessibilityCustomActions == nil else { return }
        artworkImageView.accessibilityLabel = label
        artworkImageView.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: label, target: self, selector: #selector(accessibilityTogglePlayback)),
            UIAccessibilityCustomAction(name: NSLocalizedString("上一首", comment: ""),
                                        target: self, selector: #selector(accessibilityPreviousTrack)),
            UIAccessibilityCustomAction(name: NSLocalizedString("下一首", comment: ""),
                                        target: self, selector: #selector(accessibilityNextTrack))
        ]
    }

    @objc private func accessibilityTogglePlayback() -> Bool {
        guard ordinaryPresentationActive, window != nil else { return false }
        handlePlayPauseTap()
        return true
    }

    @objc private func accessibilityPreviousTrack() -> Bool {
        guard ordinaryPresentationActive, window != nil else { return false }
        handleSwipeRight()
        return true
    }

    @objc private func accessibilityNextTrack() -> Bool {
        guard ordinaryPresentationActive, window != nil else { return false }
        handleSwipeLeft()
        return true
    }

    @objc private func accessibilityOpenLyrics() -> Bool {
        guard ordinaryPresentationActive, window != nil, currentTrackSnapshot != nil else { return false }
        handleLyricsTap()
        return true
    }
    
    // MARK: - 音乐控制逻辑
    @objc private func handlePlayPauseTap() {
        if musicPlayer.playbackState == .playing {
            musicPlayer.pause()
        } else {
            // 系统播放器如果没有队列可能会播放失败，保险起见调用 play
            musicPlayer.play()
        }
        provideVisualFeedback()
    }
    
    @objc private func handleSwipeLeft() {
        musicPlayer.skipToNextItem()
        provideVisualFeedback()
    }
    
    @objc private func handleSwipeRight() {
        // 如果当前歌曲播放超过 3 秒，调用上一首通常是回到本首开头；
        // 如果想强制回上一首，可以调用两次，但这里我们使用系统默认行为
        musicPlayer.skipToPreviousItem()
        provideVisualFeedback()
    }
    
    private func provideVisualFeedback() {
        guard ordinaryPresentationActive, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            artworkImageView.layer.removeAllAnimations()
            artworkImageView.alpha = 1
            artworkImageView.transform = .identity
            return
        }
        // 让封面瞬间变暗再恢复，模拟实体按键被按下的顿挫感
        UIView.animate(withDuration: 0.1, delay: 0, options: .curveEaseOut, animations: {
            self.artworkImageView.alpha = 0.4
            self.artworkImageView.transform = CGAffineTransform(scaleX: 0.95, y: 0.95) // 极其轻微的缩放
        }) { [weak self] _ in
            guard let self else { return }
            guard self.ordinaryPresentationActive, self.window != nil,
                  !UIAccessibility.isReduceMotionEnabled else {
                self.artworkImageView.layer.removeAllAnimations()
                self.artworkImageView.alpha = 1
                self.artworkImageView.transform = .identity
                return
            }
            UIView.animate(withDuration: 0.15, delay: 0, options: .curveEaseIn, animations: {
                self.artworkImageView.alpha = 1.0
                self.artworkImageView.transform = .identity
            }, completion: nil)
        }
    }

    // MARK: - 生命周期绘图 (当视图大小确定时绘制圆弧)
    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 8, bounds.height > 0, renderedRingSize != bounds.size else { return }
        renderedRingSize = bounds.size
        let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        let radius = bounds.width / 2 - 4
        let startAngle = CGFloat.pi * 3 / 4
        let endAngle = -CGFloat.pi * 3 / 4
        let path = UIBezierPath(arcCenter: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        trackLayer.path = path.cgPath
        progressLayer.path = path.cgPath
    }

    private func setupUI() {
        self.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        
        trackLayer.fillColor = UIColor.clear.cgColor
        trackLayer.strokeColor = UIColor.darkGray.withAlphaComponent(0.5).cgColor
        trackLayer.lineWidth = 10
        trackLayer.lineCap = .round
        layer.addSublayer(trackLayer)

        progressLayer.fillColor = UIColor.clear.cgColor
        progressLayer.strokeColor = PTDashboardConfig.shared.appMainColor.cgColor
        progressLayer.lineWidth = 10
        progressLayer.lineCap = .round
        progressLayer.strokeEnd = 0
        layer.addSublayer(progressLayer)

        artworkImageView.layer.cornerRadius = 10
        artworkImageView.clipsToBounds = true
        artworkImageView.contentMode = .scaleAspectFill
        artworkImageView.backgroundColor = .darkGray

        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.font = .appfont(size: 18, bold: true)
        titleLabel.text = PTDashboardConfig.languageFunc(text: "music_not_play")

        artistLabel.textColor = .lightGray
        artistLabel.textAlignment = .center
        artistLabel.font = .appfont(size: 14)
        artistLabel.text = "--"

        lyricLabel.textColor = PTDashboardConfig.shared.appMainColor
        lyricLabel.textAlignment = .center
        lyricLabel.font = .appfont(size: 11, bold: true)
        lyricLabel.numberOfLines = 2
        lyricLabel.adjustsFontForContentSizeCategory = true
        lyricLabel.isHidden = true

        timeLabel.textColor = .lightGray
        timeLabel.textAlignment = .center
        timeLabel.font = .appfont(size: 12, bold: true) // 稍微加粗，与电池字体形成呼应
        timeLabel.text = "-00:00"

        addSubviews([artworkImageView, titleLabel, artistLabel, lyricLabel, timeLabel, batteryLevel])

        // 🌟 核心排版优化：完美的中心十字布局

        // 1. 专辑封面：绝对居中，占据 40% 的宽度，让四周有充裕的呼吸感
        artworkImageView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.height.equalToSuperview().multipliedBy(0.40)
        }

        // 2. 歌名：紧贴封面顶部，左右预留防裁切边距
        titleLabel.snp.makeConstraints { make in
            make.bottom.equalTo(artworkImageView.snp.top).offset(-10)
            make.left.right.equalToSuperview().inset(30)
            make.height.equalTo(24)
        }

        // 3. 歌手：紧贴封面底部，与歌名保持绝对对称
        artistLabel.snp.makeConstraints { make in
            make.top.equalTo(artworkImageView.snp.bottom).offset(10)
            make.left.right.equalToSuperview().inset(30)
            make.height.equalTo(18)
        }

        lyricLabel.snp.makeConstraints { make in
            make.top.equalTo(artistLabel.snp.bottom).offset(3)
            make.left.right.equalToSuperview().inset(28)
            make.bottom.lessThanOrEqualToSuperview().inset(8)
        }

        // 4. 电量与时间：分居封面左右两侧，垂直居中
        batteryLevel.snp.makeConstraints { make in
            make.centerY.equalToSuperview()
            make.right.equalTo(artworkImageView.snp.left).offset(-4)
            make.width.equalTo(44)
            make.height.equalTo(44)
        }

        timeLabel.snp.makeConstraints { make in
            make.centerY.equalToSuperview()
            make.left.equalTo(artworkImageView.snp.right).offset(4)
            make.right.equalToSuperview().inset(12)
        }

    }
    
    private func setupNotifications() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        // 监听电量百分比变化 (通常是每掉 1% 触发一次)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(updateBatteryInfo),
                                               name: UIDevice.batteryLevelDidChangeNotification,
                                               object: nil)
        
        // 监听充电状态变化 (插拔充电线时触发)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(updateBatteryInfo),
                                               name: UIDevice.batteryStateDidChangeNotification,
                                               object: nil)
        updateBatteryInfo() // 🌟 初始化时获取一次电池状态
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            deactivatePlaybackObservers()
            stopTimer()
            invalidateLyricsRequest()
            cancelPendingEmptyState()
            if artworkRetryWorkItem != nil {
                artworkRequestGeneration &+= 1
                artworkRetryWorkItem?.cancel()
                artworkRetryWorkItem = nil
                renderedArtworkTrackIdentifier = nil
            }
            titleLabel.setPresentationActive(false)
            artistLabel.setPresentationActive(false)
        } else {
            titleLabel.setPresentationActive(ordinaryPresentationActive)
            artistLabel.setPresentationActive(ordinaryPresentationActive)
            activatePlaybackObservers()
            updateNowPlayingInfo()
            playbackStateDidChange()
        }
    }

    func setOrdinaryPresentationActive(_ active: Bool) {
        guard ordinaryPresentationActive != active else { return }
        ordinaryPresentationActive = active
        titleLabel.setPresentationActive(active && window != nil)
        artistLabel.setPresentationActive(active && window != nil)
        if active, window != nil {
            updateNowPlayingInfo()
            playbackStateDidChange()
        } else {
            stopTimer()
            invalidateLyricsRequest()
        }
        // Keep playback observers for decorative theme artwork; do not stop
        // MusicKit playback or shared theme extraction on visibility changes.
    }

    private func activatePlaybackObservers() {
        guard !isObservingPlayback else { return }
        isObservingPlayback = true
        musicPlayer.beginGeneratingPlaybackNotifications()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateNowPlayingInfo),
            name: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: musicPlayer
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(playbackStateDidChange),
            name: .MPMusicPlayerControllerPlaybackStateDidChange,
            object: musicPlayer
        )
    }

    private func deactivatePlaybackObservers() {
        guard isObservingPlayback else { return }
        isObservingPlayback = false
        NotificationCenter.default.removeObserver(
            self,
            name: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: musicPlayer
        )
        NotificationCenter.default.removeObserver(
            self,
            name: .MPMusicPlayerControllerPlaybackStateDidChange,
            object: musicPlayer
        )
        musicPlayer.endGeneratingPlaybackNotifications()
    }
    
    @objc private func updateBatteryInfo() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.updateBatteryInfo() }
            return
        }
        // 为了避免 DeviceKit 的版本差异，直接用原生 UIDevice 获取更稳妥
        let state = UIDevice.current.batteryState
        let level = UIDevice.current.batteryLevel
        
        // level 是 0.0 到 1.0 的浮点数，转换为 0 到 100 的整数
        // 如果模拟器获取不到电量，level 会是 -1.0
        let percentage = level >= 0 ? Int(level * 100) : 0
        let levelText = level >= 0 ? "\(percentage)%" : "--%"
        
        if renderedBatteryText != levelText {
            renderedBatteryText = levelText
            batteryLevel.setTitle(levelText, state: .normal)
        }
        let low = percentage <= 20
        guard renderedBatteryState != state || renderedBatteryLow != low else { return }
        renderedBatteryState = state
        renderedBatteryLow = low
        
        // 根据状态智能切换图标和颜色
        switch state {
        case .charging, .full:
            // 正在充电或充满：显示实心闪电，系统绿色
            let chargingImage = UIImage(.bolt.circle).withTintColor(.systemGreen, renderingMode: .alwaysOriginal)
            batteryLevel.setImage(chargingImage, state: .normal)
            batteryLevel.setTitleColor(.systemGreen, state: .normal)
            
        case .unplugged:
            // 未插电：检查是否低电量 (< 20%)
            let isLowPower = percentage <= 20
            let color: UIColor = isLowPower ? .systemRed : .white
            
            // 未插电用空心图标，低电量时变红
            let unpluggedImage = UIImage(.bolt.circle).withTintColor(color, renderingMode: .alwaysOriginal)
            batteryLevel.setImage(unpluggedImage, state: .normal)
            batteryLevel.setTitleColor(color, state: .normal)
            
        case .unknown:
            // 模拟器或无法获取状态
            let unknownImage = UIImage(.bolt.circle).withTintColor(.lightGray, renderingMode: .alwaysOriginal)
            batteryLevel.setImage(unknownImage, state: .normal)
            batteryLevel.setTitleColor(.lightGray, state: .normal)
            
        @unknown default:
            break
        }
    }

    @objc private func updateNowPlayingInfo() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.updateNowPlayingInfo()
            }
            return
        }

        guard window != nil else { return }
        guard let item = musicPlayer.nowPlayingItem else {
            scheduleEmptyNowPlayingState()
            return
        }

        cancelPendingEmptyState()

        let title = item.title ?? PTDashboardConfig.languageFunc(text: "music_unknow_music")
        let artist = item.artist ?? PTDashboardConfig.languageFunc(text: "music_unknow_artist")
        let album = item.albumTitle ?? ""
        let trackIdentifier = makeTrackIdentifier(
            for: item,
            title: title,
            artist: artist,
            album: album
        )
        let snapshot = PTNowPlayingTrackSnapshot(
            id: trackIdentifier,
            title: title,
            artist: artist,
            album: album,
            duration: item.playbackDuration.isFinite ? max(0, item.playbackDuration) : 0,
            embeddedLyrics: item.lyrics
        )
        let trackChanged = currentTrackSnapshot != snapshot
        currentTrackSnapshot = snapshot
        if titleLabel.text != title { titleLabel.text = title }
        if artistLabel.text != artist { artistLabel.text = artist }
        if lyricLabel.isHidden { lyricLabel.isHidden = false }
        if renderedArtworkTrackIdentifier != snapshot.id ||
            (attemptedArtworkWasMissing && item.artwork != nil) {
            fetchArtwork(for: item, trackIdentifier: snapshot.id)
        }
        updateProgress()
        if ordinaryPresentationActive,
           trackChanged || lyricsState == .idle || loadedLyricsOnlinePreference != PTLyricsSettings.onlineLookupEnabled {
            loadLyrics(for: snapshot)
        }
    }

    // EN: Duration and late metadata are presentation details, not track identity.
    // ES: La duración y los metadatos tardíos son detalles de presentación, no la identidad de la pista.
    // 中文：播放时长和延迟到达的元数据属于展示信息，不应改变歌曲身份。
    private func makeTrackIdentifier(
        for item: MPMediaItem,
        title: String,
        artist: String,
        album: String
    ) -> String {
        if item.persistentID != 0 {
            return "media-\(item.persistentID)"
        }
        return "metadata-\(title)|\(artist)|\(album)"
    }

    // EN: Route changes can briefly report an empty item; clear the card only after the state remains empty.
    // ES: Los cambios de ruta pueden informar brevemente de una pista vacía; limpia la tarjeta solo si el estado persiste.
    // 中文：音频路由变化可能短暂返回空歌曲，只有空状态持续后才清空音乐卡片。
    private func cancelPendingEmptyState() {
        emptyStateGeneration &+= 1
        pendingEmptyStateWorkItem?.cancel()
        pendingEmptyStateWorkItem = nil
    }

    private func scheduleEmptyNowPlayingState() {
        guard window != nil, pendingEmptyStateWorkItem == nil else { return }
        emptyStateGeneration &+= 1
        let generation = emptyStateGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.emptyStateGeneration == generation else { return }
            self.pendingEmptyStateWorkItem = nil
            guard self.window != nil, self.musicPlayer.nowPlayingItem == nil else { return }

            let hadTrack = self.currentTrackSnapshot != nil || self.renderedArtworkTrackIdentifier != nil
            self.invalidateLyricsRequest()
            self.currentTrackSnapshot = nil
            self.currentLyricsDocument = nil
            self.lyricsState = .idle
            self.titleLabel.text = PTDashboardConfig.languageFunc(text: "music_not_play")
            self.artistLabel.text = "--"
            self.lyricLabel.text = nil
            self.lyricLabel.isHidden = true
            self.progressLayer.strokeEnd = 0
            self.timeLabel.text = "-00:00"
            if hadTrack {
                self.artworkRequestGeneration &+= 1
                self.artworkRetryWorkItem?.cancel()
                self.artworkRetryWorkItem = nil
                self.renderedArtworkTrackIdentifier = nil
                self.artworkImageView.image = nil
                PTDashboardThemeEngine.shared.updateArtwork(nil, trackIdentifier: "")
            }
        }
        pendingEmptyStateWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    }

    private func invalidateLyricsRequest() {
        lyricsGeneration &+= 1
        lyricsTask?.cancel()
        lyricsTask = nil
        loadedLyricsOnlinePreference = nil
        currentLyricsDocument = nil
        lyricsState = .idle
    }

    private func loadLyrics(for snapshot: PTNowPlayingTrackSnapshot) {
        guard ordinaryPresentationActive, window != nil, currentTrackSnapshot == snapshot else { return }
        invalidateLyricsRequest()
        let generation = lyricsGeneration
        currentLyricsDocument = nil
        lyricsState = .loading
        lyricLabel.text = PTDashboardConfig.languageFunc(text: "lyrics_loading")

        let allowOnlineLookup = PTLyricsSettings.onlineLookupEnabled
        loadedLyricsOnlinePreference = allowOnlineLookup
        lyricsTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.lyricsGeneration == generation { self.lyricsTask = nil }
            }
            do {
                let document = try await PTLyricsService.shared.lyrics(
                    for: snapshot,
                    allowOnlineLookup: allowOnlineLookup
                )
                guard let self, !Task.isCancelled, self.window != nil,
                      self.lyricsGeneration == generation, self.currentTrackSnapshot == snapshot,
                      PTLyricsSettings.onlineLookupEnabled == allowOnlineLookup else { return }
                self.currentLyricsDocument = document
                if let document {
                    self.lyricsState = document.isInstrumental ? .instrumental : .available
                    self.updateLyricsLine()
                } else {
                    self.lyricsState = allowOnlineLookup ? .noMatch : .onlineLookupDisabled
                    self.lyricLabel.text = PTDashboardConfig.languageFunc(
                        text: allowOnlineLookup ? "lyrics_not_found" : "lyrics_online_disabled"
                    )
                }
            } catch {
                guard let self, !Task.isCancelled, self.window != nil,
                      self.lyricsGeneration == generation, self.currentTrackSnapshot == snapshot,
                      PTLyricsSettings.onlineLookupEnabled == allowOnlineLookup else { return }
                self.lyricsState = .failed
                self.lyricLabel.text = PTDashboardConfig.languageFunc(text: "lyrics_unavailable")
            }
        }
    }

    public func reloadLyrics() {
        guard window != nil, let snapshot = currentTrackSnapshot else { return }
        invalidateLyricsRequest()
        let generation = lyricsGeneration

        switch MPMediaLibrary.authorizationStatus() {
        case .notDetermined:
            MPMediaLibrary.requestAuthorization { [weak self] status in
                Task { @MainActor [weak self] in
                    guard let self, self.window != nil,
                          self.lyricsGeneration == generation, self.currentTrackSnapshot == snapshot else { return }
                    guard status == .authorized else {
                        self.lyricsState = .permissionDenied
                        self.lyricLabel.text = PTDashboardConfig.languageFunc(text: "lyrics_permission_denied")
                        return
                    }
                    self.loadLyrics(for: snapshot)
                }
            }
        case .authorized:
            loadLyrics(for: snapshot)
        default:
            lyricsState = .permissionDenied
            lyricLabel.text = PTDashboardConfig.languageFunc(text: "lyrics_permission_denied")
        }
    }

    @objc private func handleLyricsTap() {
        guard let snapshot = currentTrackSnapshot else { return }
        if loadedLyricsOnlinePreference != PTLyricsSettings.onlineLookupEnabled {
            loadLyrics(for: snapshot)
        }
        if currentLyricsDocument == nil && !PTLyricsSettings.onlineLookupEnabled {
            onOnlineLyricsConsentRequired?()
            return
        }
        if currentLyricsDocument == nil && lyricsState == .onlineLookupDisabled {
            reloadLyrics()
            return
        }
        onLyricsTap?()
    }

    private func updateLyricsLine() {
        guard let document = currentLyricsDocument else { return }
        if document.source == .lrclib, !PTLyricsSettings.onlineLookupEnabled {
            if let snapshot = currentTrackSnapshot { loadLyrics(for: snapshot) }
            return
        }
        if document.isInstrumental {
            let text = PTDashboardConfig.languageFunc(text: "lyrics_instrumental")
            if lyricLabel.text != text { lyricLabel.text = text }
            return
        }
        guard document.isSynced else {
            let text = PTDashboardConfig.languageFunc(text: "lyrics_available_parked")
            if lyricLabel.text != text { lyricLabel.text = text }
            return
        }
        let currentTime = max(0, musicPlayer.currentPlaybackTime)
        let line = document.lines.last {
            guard let startTime = $0.startTime else { return false }
            return startTime <= currentTime
        }?.text ?? PTDashboardConfig.languageFunc(text: "lyrics_waiting")
        if lyricLabel.text != line { lyricLabel.text = line }
    }
    
    // MARK: - 增强版封面获取器
    private func fetchArtwork(for item: MPMediaItem, trackIdentifier: String) {
        artworkRequestGeneration &+= 1
        artworkRetryWorkItem?.cancel()
        artworkRetryWorkItem = nil
        let requestGeneration = artworkRequestGeneration
        renderedArtworkTrackIdentifier = trackIdentifier

        // 每次切歌先给个默认色/占位图，防止上一首歌的封面残留
        self.artworkImageView.backgroundColor = .darkGray
        self.artworkImageView.image = nil
        let themeTrackIdentifier = trackIdentifier
        PTDashboardThemeEngine.shared.updateArtwork(nil, trackIdentifier: themeTrackIdentifier)
        
        attemptedArtworkWasMissing = item.artwork == nil
        guard let artwork = item.artwork else {
            self.artworkImageView.image = nil
            return
        }
        
        // 1. 第一波尝试：拿 300x300，如果拿不到，尝试拿原始大小
        let targetSize = CGSize(width: 300, height: 300)
        if let image = artwork.image(at: targetSize) ?? artwork.image(at: artwork.bounds.size) {
            self.artworkImageView.image = image
            // EN: Reuse the already decoded artwork for decorative theme extraction.
            // ES: Reutiliza la portada ya decodificada para extraer el tema decorativo.
            // 中文：复用已经解码的封面，提取装饰主题，避免重复读取媒体资源。
            PTDashboardThemeEngine.shared.updateArtwork(image, trackIdentifier: themeTrackIdentifier)
        } else {
            // 2. 第二波尝试 (核心黑科技)：
            // 如果走到这里，说明是流媒体歌曲，系统抛出了通知但图片还在解码。
            // 我们给它 0.5 秒的缓冲时间再次拉取。
            let retry = DispatchWorkItem { [weak self] in
                guard let self, self.artworkRequestGeneration == requestGeneration else { return }
                self.artworkRetryWorkItem = nil
                guard self.window != nil else { return }
                
                // EN: A delayed artwork result must belong to the latest track request.
                // ES: El resultado retrasado de la portada debe pertenecer a la última solicitud de pista.
                // 中文：延迟返回的封面必须属于当前最新的歌曲请求。
                guard self.artworkRequestGeneration == requestGeneration,
                      self.currentTrackSnapshot?.id == trackIdentifier,
                      self.musicPlayer.nowPlayingItem?.persistentID == item.persistentID else { return }
                
                if let delayedArtwork = self.musicPlayer.nowPlayingItem?.artwork,
                   let delayedImage = delayedArtwork.image(at: targetSize) ?? delayedArtwork.image(at: delayedArtwork.bounds.size) {
                    
                    // 加上一个平滑的渐现动画，让封面的出现不那么突兀
                    if self.ordinaryPresentationActive && !UIAccessibility.isReduceMotionEnabled {
                        UIView.transition(with: self.artworkImageView,
                                          duration: 0.3,
                                          options: .transitionCrossDissolve,
                                          animations: {
                                              self.artworkImageView.image = delayedImage
                                          }, completion: nil)
                    } else {
                        self.artworkImageView.image = delayedImage
                    }
                    PTDashboardThemeEngine.shared.updateArtwork(
                        delayedImage,
                        trackIdentifier: themeTrackIdentifier
                    )
                } else {
                    self.artworkImageView.image = nil
                    PTDashboardThemeEngine.shared.updateArtwork(nil, trackIdentifier: themeTrackIdentifier)
                }
            }
            artworkRetryWorkItem = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: retry)
        }
    }

    @objc private func playbackStateDidChange() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.playbackStateDidChange() }
            return
        }
        guard window != nil else { return }
        updatePlaybackAccessibility()
        // 根据当前的播放状态决定是否启动定时器
        if musicPlayer.playbackState == .playing {
            startTimer()
        } else {
            stopTimer()
        }
    }
    
    // MARK: - 进度条与时间计算核心逻辑
        
    private func startTimer() {
        guard ordinaryPresentationActive, window != nil, progressTimer == nil else { return }
        // 每 0.5 秒刷新一次进度条，保证流畅度
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateProgress()
        }
        progressTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    
    private func stopTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }
    
    @objc private func updateProgress() {
        guard ordinaryPresentationActive, window != nil, let item = musicPlayer.nowPlayingItem else { return }

        let duration = item.playbackDuration
        let currentPlaybackTime = musicPlayer.currentPlaybackTime
        guard duration.isFinite, duration > 0, currentPlaybackTime.isFinite else { return }
        
        let progress = CGFloat(currentPlaybackTime / duration)
        let remainingTime = duration - currentPlaybackTime
        
        // 更新 CAShapeLayer 的进度，系统自带极其平滑的过渡动画！
        let clamped = min(1, max(0, progress))
        if progressLayer.strokeEnd != clamped { progressLayer.strokeEnd = clamped }
        let timeText = "-\(formatTime(remainingTime))"
        if timeLabel.text != timeText { timeLabel.text = timeText }
        updateLyricsLine()
    }
    
    // MARK: - 辅助方法：将秒数格式化为 分:秒
    private func formatTime(_ timeInSeconds: TimeInterval) -> String {
        // 防止出现负数或非数字的异常情况
        guard timeInSeconds.isFinite, timeInSeconds >= 0,
              timeInSeconds < Double(Int.max) else { return "00:00" }
        
        let totalSeconds = Int(timeInSeconds)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        
        // 格式化为 00:00
        return String(format: "%02lld:%02lld", Int64(minutes), Int64(seconds))
    }
}
