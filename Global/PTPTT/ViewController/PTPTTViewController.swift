//
//  PTPTTViewController.swift
//  PTSpeed
//
//  Created by 邓杰豪 on 30/7/2026.
//

import UIKit
import PooTools
import SnapKit
import MultipeerConnectivity

class PTPeerAvatarView: UIView {
    let peerID: MCPeerID
    private let nameLabel = UILabel()
    private var speaking = false
    private var lastSignal: (latency: Int, level: PTNetworkSignalLevel)?
    
    lazy var signalLabel:PTActionLayoutButton = {
        let view = PTActionLayoutButton()
        view.progressLayerBorderColor = .clear
        view.midSpacing = 0
        view.layoutStyle = .leftImageRightTitle
        view.imageSize = .init(width: 15, height: 15)
        view.setTitleColor(.white, state: .normal)
        view.setTitleFont(.appfont(size: 13), state: .normal)
        view.isUserInteractionEnabled = false
        return view
    }()
    
    init(peerID: MCPeerID) {
        self.peerID = peerID
        super.init(frame: .zero)
        
        backgroundColor = UIColor.white.withAlphaComponent(0.1)
        layer.cornerRadius = 32
        
        // 截取名字的前两个字当头像显示
        let displayName = peerID.displayName
        nameLabel.text = displayName
        nameLabel.textColor = .white
        nameLabel.font = .appfont(size: 16, bold: true)
        nameLabel.textAlignment = .center
        
        addSubview(nameLabel)
        nameLabel.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        
        addSubviews([signalLabel])
        signalLabel.snp.makeConstraints { make in
            make.top.left.right.equalToSuperview()
            make.height.equalTo(self.signalLabel.imageSize.height)
        }
    }
    
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    
    // 控制光晕特效的方法
    func setSpeakingGlow(_ isSpeaking: Bool) {
        guard speaking != isSpeaking else { return }
        speaking = isSpeaking
        let changes = {
            if isSpeaking {
                self.layer.shadowColor = UIColor.systemGreen.cgColor
                self.layer.shadowRadius = 12
                self.layer.shadowOpacity = 1.0
                self.layer.shadowOffset = .zero
                self.layer.masksToBounds = false
                self.transform = CGAffineTransform(scaleX: 1.15, y: 1.15)
                self.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.3)
            } else {
                self.layer.shadowOpacity = 0.0
                self.transform = .identity
                self.backgroundColor = UIColor.white.withAlphaComponent(0.1)
            }
        }
        let policy = PTMotionPolicy(
            baseDuration: isSpeaking ? 0.2 : 0.3,
            environment: PTMotionEnvironment(
                reduceMotion: UIAccessibility.isReduceMotionEnabled,
                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                isVisible: window != nil,
                isAppActive: window?.windowScene?.activationState == .foregroundActive
            )
        )
        switch policy.decision() {
        case .animated(let duration):
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState], animations: changes)
        case .staticOnly, .disabled:
            UIView.performWithoutAnimation(changes)
        }
    }

    func updateSignal(latency: Int, signal: PTNetworkSignalLevel) {
        if let previous = lastSignal, previous.latency == latency, previous.level == signal { return }
        lastSignal = (latency, signal)
        signalLabel.setTitle("\(latency)ms", state: .normal)
        switch signal {
        case .strong:
            signalLabel.setTitleColor(.systemGreen, state: .normal)
            signalLabel.setImage(UIImage(systemName: "wifi", withConfiguration: UIImage.SymbolConfiguration(weight: .bold)), state: .normal)
        case .normal:
            signalLabel.setTitleColor(.systemYellow, state: .normal)
            signalLabel.setImage(UIImage(systemName: "wifi", withConfiguration: UIImage.SymbolConfiguration(weight: .regular)), state: .normal)
        case .weak:
            signalLabel.setTitleColor(.systemRed, state: .normal)
            signalLabel.setImage(UIImage(systemName: "wifi.exclamationmark"), state: .normal)
        }
    }
}

class PTPTTViewController: PTMotoBaseViewController {

    private let peersScrollView = UIScrollView()
    private let peersStackView = UIStackView()
    // 追踪当前渲染在屏幕上的头像
    private var peerViews: [MCPeerID: PTPeerAvatarView] = [:]
    private var peerOrder: [MCPeerID] = []
    private var speakingPeers = Set<MCPeerID>()
    private var peerSignals: [MCPeerID: (latency: Int, level: PTNetworkSignalLevel)] = [:]
    private var pageVisible = false
    private var navigationTopConstraint: Constraint?
    private var lastNavigationTopInset: CGFloat?
    private var localGlow: Bool?

    // Read-only UI projection; the manager remains the sole owner of audio,
    // membership and the existing PTT command/connection lifecycle.
    private struct Presentation {
        let status: String
        let peers: [MCPeerID]
        let isRunning: Bool
        let handsFree: Bool
        let needsAudioResume: Bool
        let hasConnectedPeers: Bool
        let localSpeaking: Bool
    }

    private func currentPresentation() -> Presentation {
        let manager = PTLocalIntercomManager.shared
        return Presentation(status: manager.currentStatusText, peers: manager.activePeers,
                            isRunning: manager.isRunning, handsFree: manager.isHandsFreeMode,
                            needsAudioResume: manager.needsAudioResume,
                            hasConnectedPeers: manager.connectedPeersCount > 0,
                            localSpeaking: manager.isLocalUserSpeaking)
    }

    private var connectFriend:Int = 0
    // MARK: - UI 组件
    private let statusLabel = UILabel()
    private let peersCountLabel = UILabel()
    private let pttButton = UIButton(type: .custom) // 巨大的 PTT 对讲按钮
    private lazy var resumeAudioButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle(PTDashboardConfig.languageFunc(text: "ptt_resume_audio"), for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = .appfont(size: 15, bold: true)
        button.backgroundColor = .systemOrange
        button.layer.cornerRadius = 8
        button.addTarget(self, action: #selector(resumeAudio), for: .touchUpInside)
        button.isHidden = true
        return button
    }()
    
    // 震动反馈引擎，提升按键真实感
    private let hapticGenerator = UIImpactFeedbackGenerator(style: .heavy)
    
    lazy var appLogo:UIImageView = {
        let view = UIImageView()
        view.image = UIImage(named: "app_inside_logo")
        view.bounds = .init(origin: .zero, size: .init(width: 108.adapter, height: PTAppBaseConfig.share.navBarButtonSize))
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = false
        return view
    }()
             
    private lazy var modeSwitchButton: UIButton = {
        let btn = UIButton(type: .system)
        btn.setTitle(PTDashboardConfig.languageFunc(text: "ptt_change_hand_free"), for: .normal)
        btn.setTitleColor(.white, for: .normal)
        btn.titleLabel?.font = .appfont(size: 16)
        btn.backgroundColor = .darkGray
        btn.layer.cornerRadius = 8
        btn.addTarget(self, action: #selector(togglePTTMode), for: .touchUpInside)
        return btn
    }()
    
    private lazy var powerButton: UIButton = {
        let btn = UIButton(type: .system)
        btn.setTitle(PTDashboardConfig.languageFunc(text: "ptt_in"), for: .normal)
        btn.setTitleColor(.white, for: .normal)
        btn.titleLabel?.font = .appfont(size: 16, bold: true)
        btn.backgroundColor = PTDashboardConfig.shared.appMainColor
        btn.layer.cornerRadius = 8
        btn.addTarget(self, action: #selector(togglePower), for: .touchUpInside)
        return btn
    }()

    let tapButtonSize:CGFloat = 150.adapter
    
    lazy var pencilButton:PTBaseButton = {
        
        let view = PTBaseButton(type: .custom)
        view.setImage(UIImage(.pencil.line).withTintColor(.white, renderingMode: .alwaysOriginal), for: .normal)
        view.accessibilityLabel = PTDashboardConfig.languageFunc(text: "Edit name")
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.addActionHandlers(handler: { [weak self] _ in
            guard let self, self.pageVisible, self.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
            UIAlertController.base_textfield_alertVC(title:PTDashboardConfig.languageFunc(text: "Edit name"),okBtn: PTDashboardConfig.languageFunc(text: "button_confirm"), cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"), placeHolders: ["Name"], textFieldTexts: [PTLocalIntercomManager.shared.customUserName], keyboardType: [.default], textFieldDelegate: self) { result in
                if let resultValue = result["Name"] {
                    if PTLocalIntercomManager.shared.customUserName != resultValue {
                        PTLocalIntercomManager.shared.updateUserName(newName: resultValue)
                    }
                }
            }
        })
        return view
    }()
    
    lazy var avatarButton:PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.imageView?.contentMode = .scaleAspectFit
        view.setImage(PTLocalIntercomManager.shared.currentMyAvatar().pt_toMapCircleAvatar(), for: .normal)
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.addActionHandlers(handler: { [weak self] _ in
            guard let self, self.viewIfLoaded?.window != nil else { return }
            // Configure only this selection session; other album screens retain
            // their own settings and the shared legacy defaults are not mutated.
            var options = PTMediaLibSelectionOptions.current()
            options.allowTakePhotoInLibrary = false
            options.allowEditImage = false
            options.allowSelectImage = true
            options.allowSelectVideo = false
            options.allowSelectGif = false
            options.allowEditVideo = false
            options.maxSelectCount = 1
            options.cameraOptions = PTMediaLibCameraOptions(allowTakePhoto: false, allowRecordVideo: false)
            let vc = PTMediaLibViewController()
            vc.selectionOptions = options
            vc.selectImageBlock = { [weak self] result, _ in
                guard let image = result.first?.image else { return }
                PTLocalIntercomManager.shared.updateAndBroadcastMyAvatar(image)
                self?.avatarButton.setImage(image, for: .normal)
            }
            vc.mediaLibShow()
        })
        return view
    }()
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        pageVisible = true
        setLeftButtons(views: [appLogo])
        setCustomRightButtons(buttons: [pencilButton,avatarButton],buttonSpacing: CGFloat.GlobalItemSpacing)

        refreshPeerUI()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        
        // 设置代理，接收底层状态回调
        PTLocalIntercomManager.shared.delegate = self
    }
    
    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController) else { return }
        let target = max(inset, view.safeAreaInsets.top) + CGFloat.GlobalItemSpacing
        guard lastNavigationTopInset.map({ abs($0 - target) > 0.5 }) ?? true else { return }
        lastNavigationTopInset = target
        navigationTopConstraint?.update(inset: target)
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshPeerUI()
    }
    
    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pageVisible = false
        pttButton.layer.removeAllAnimations()
        for avatar in peerViews.values { avatar.layer.removeAllAnimations() }
        localGlow = nil
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 不因页面切换改变 PTT 状态；是否运行由用户开关和组网状态决定。
    }
    
    // MARK: - UI 布局设置 (SnapKit)
    private func setupUI() {
        view.backgroundColor = .black // 极客暗黑风
                
        // 1. 状态文本
        statusLabel.text = PTDashboardConfig.languageFunc(text: "ptt_ready_connect")
        statusLabel.textColor = .white
        statusLabel.font = .appfont(size: 20,bold:true)
        statusLabel.textAlignment = .center
        view.addSubview(statusLabel)
        
        statusLabel.snp.makeConstraints { make in
            navigationTopConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total + CGFloat.GlobalItemSpacing).constraint
            make.left.right.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.centerX.equalToSuperview()
        }
        
        // 2. 附近车友数量
        updatePeerCount(connectFriend)
        peersCountLabel.textAlignment = .center
        peersCountLabel.font = .appfont(size: 14,bold: true)
        view.addSubview(peersCountLabel)
        
        peersCountLabel.snp.makeConstraints { make in
            make.top.equalTo(statusLabel.snp.bottom).offset(CGFloat.GlobalItemSpacing)
            make.left.right.equalTo(self.statusLabel)
        }
        
        peersScrollView.showsHorizontalScrollIndicator = false
        peersScrollView.clipsToBounds = false
        view.addSubview(peersScrollView)
        
        peersStackView.axis = .horizontal
        peersStackView.spacing = CGFloat.GlobalItemSpacing
        peersStackView.alignment = .center
        peersStackView.distribution = .equalCentering
        peersStackView.clipsToBounds = false
        peersScrollView.addSubview(peersStackView)
        
        peersScrollView.snp.makeConstraints { make in
            make.top.equalTo(peersCountLabel.snp.bottom).offset(20)
            make.left.right.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.height.equalTo(88) // 容纳发光动画的高度
        }
        
        peersStackView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
            make.height.equalToSuperview()
        }

        // 3. 巨大的 PTT 按键
        pttButton.backgroundColor = .systemOrange
        pttButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_push"), for: .normal)
        pttButton.titleLabel?.font = .appfont(size: 28,bold: true)
        pttButton.titleLabel?.numberOfLines = 0
        pttButton.setTitleColor(.white, for: .normal)
        pttButton.layer.cornerRadius = tapButtonSize / 2 // 变圆
        
        // 🚨 核心交互：绑定按下和松开的事件
        pttButton.addTarget(self, action: #selector(pttButtonTouchDown), for: .touchDown)
        pttButton.addTarget(self, action: #selector(pttButtonTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        
        view.addSubview(pttButton)
        pttButton.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.top.equalTo(peersScrollView.snp.bottom).offset(CGFloat.GlobalItemSpacing * 3)
            make.width.height.equalTo(tapButtonSize)
        }
        
        view.addSubview(modeSwitchButton)
        modeSwitchButton.snp.makeConstraints { make in
            make.top.equalTo(pttButton.snp.bottom).offset(40)
            make.centerX.equalToSuperview()
            make.left.right.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.height.equalTo(44)
        }

        view.addSubview(powerButton)
        powerButton.snp.makeConstraints { make in
            make.top.equalTo(modeSwitchButton.snp.bottom).offset(20)
            make.centerX.equalToSuperview()
            make.left.right.height.equalTo(self.modeSwitchButton)
        }

        view.addSubview(resumeAudioButton)
        resumeAudioButton.snp.makeConstraints { make in
            make.top.equalTo(powerButton.snp.bottom).offset(12)
            make.centerX.equalToSuperview()
            make.leading.trailing.equalTo(powerButton)
            make.height.equalTo(44)
        }

        pt_observerLanguage { [weak self] in
            if let self, self.vcDidLoad {
                self.statusLabel.text = PTDashboardConfig.languageFunc(text: "ptt_ready_connect")
                self.updatePeerCount(self.connectFriend)
                self.pttButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_push"), for: .normal)
                self.resumeAudioButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_resume_audio"), for: .normal)
                self.pencilButton.accessibilityLabel = PTDashboardConfig.languageFunc(text: "Edit name")
                // EN: Rebuild state-dependent PTT titles too, so mode and power buttons do not keep the old locale.
                // ES: Actualiza también los títulos dependientes del estado para que modo y encendido no conserven el locale anterior.
                // 中文：同时刷新依赖状态的 PTT 文案，避免模式和电源按钮继续显示旧语言。
                self.updateUIState()
            }
        }
        vcDidLoad = true
    }

    // EN: Render the count and peer cards from one current membership snapshot.
    // ES: Renderizar el contador y las tarjetas desde una sola instantánea actual.
    // 中文：使用同一份当前成员快照渲染人数和成员头像。
    private func refreshPeerUI() {
        let snapshot = currentPresentation()
        let members = Set(snapshot.peers)
        speakingPeers.formIntersection(members)
        peerSignals = peerSignals.filter { members.contains($0.key) }
        guard pageVisible else { return }
        if statusLabel.text != snapshot.status { statusLabel.text = snapshot.status }
        updatePeerCount(snapshot.peers.count)
        renderPeerList(snapshot.peers)
        for (peer, avatar) in peerViews {
            avatar.setSpeakingGlow(speakingPeers.contains(peer))
            if let signal = peerSignals[peer] {
                avatar.updateSignal(latency: signal.latency, signal: signal.level)
            }
        }
        updateUIState(snapshot)
        renderLocalGlow(snapshot.localSpeaking)
    }

    private func updatePeerCount(_ count: Int) {
        connectFriend = count
        let title = PTDashboardConfig.language(key: "ptt_ready_connect_count", count)
        if peersCountLabel.text != title { peersCountLabel.text = title }
        let color: UIColor = count > 0 ? .systemGreen : .gray
        if peersCountLabel.textColor != color { peersCountLabel.textColor = color }
    }

    private func renderPeerList(_ peers: [MCPeerID]) {
        var seen = Set<MCPeerID>()
        let ordered = peers.filter { seen.insert($0).inserted }
        guard ordered != peerOrder else { return }
        for peer in Array(peerViews.keys) where !seen.contains(peer) {
            if let avatar = peerViews.removeValue(forKey: peer) {
                peersStackView.removeArrangedSubview(avatar)
                avatar.removeFromSuperview()
            }
        }
        speakingPeers.formIntersection(seen)
        for (index, peer) in ordered.enumerated() {
            let avatar: PTPeerAvatarView
            if let existing = peerViews[peer] {
                avatar = existing
                if peersStackView.arrangedSubviews.indices.contains(index),
                   peersStackView.arrangedSubviews[index] === avatar { continue }
                peersStackView.removeArrangedSubview(avatar)
            } else {
                avatar = PTPeerAvatarView(peerID: peer)
                avatar.snp.makeConstraints { make in make.width.height.equalTo(64) }
                peerViews[peer] = avatar
                avatar.setSpeakingGlow(speakingPeers.contains(peer))
            }
            peersStackView.insertArrangedSubview(avatar, at: min(index, peersStackView.arrangedSubviews.count))
        }
        peerOrder = ordered
    }
    
    @objc private func togglePTTMode() {
        guard PTLocalIntercomManager.shared.connectedPeersCount > 0 else { return }
        let isCurrentlyHandsFree = PTLocalIntercomManager.shared.isHandsFreeMode
        
        // 翻转状态
        let willBeHandsFree = !isCurrentlyHandsFree
        PTLocalIntercomManager.shared.toggleHandsFreeMode(isOn: willBeHandsFree)
        
        if willBeHandsFree {
            // 进入免提模式
            modeSwitchButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_change_ptt"), for: .normal)
            modeSwitchButton.backgroundColor = .systemGreen
            
            // 禁用大圆钮（因为已经免提了）
            pttButton.isEnabled = false
            pttButton.backgroundColor = .systemGray
            pttButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_hand_free_listening"), for: .normal)
        } else {
            // 恢复按键对讲模式
            modeSwitchButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_change_hand_free"), for: .normal)
            modeSwitchButton.backgroundColor = .darkGray
            
            pttButton.isEnabled = true
            pttButton.backgroundColor = .systemOrange
            pttButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_push"), for: .normal)
        }
    }
    
    @objc private func togglePower() {
        if PTLocalIntercomManager.shared.isRunning {
            // 主动关机
            PTLocalIntercomManager.shared.stopOfflineIntercom()
        } else {
            // 主动开机
            PTLocalIntercomManager.shared.startOfflineIntercom()
        }
        refreshPeerUI()
    }

    // EN: Resume only the playback graph; the user must explicitly enable the microphone again.
    // ES: Reanuda solo el grafo de reproducción; el usuario debe habilitar el micrófono explícitamente.
    // 中文：只恢复播放音频图，麦克风必须由用户重新主动开启。
    @objc private func resumeAudio() {
        PTLocalIntercomManager.shared.resumeAudioAfterInterruption()
        updateUIState()
    }

    // MARK: - 按键交互逻辑
    @objc private func pttButtonTouchDown() {
        hapticGenerator.impactOccurred() // 物理震动反馈
        
        // 视觉缩小动画，模拟真实按压
        UIView.animate(withDuration: 0.1) {
            self.pttButton.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            self.pttButton.backgroundColor = .systemRed // 说话时变红
            self.pttButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_release"), for: .normal)
        }
        
        // 触发底层引擎说话
        PTLocalIntercomManager.shared.startTalking()
    }
    
    @objc private func pttButtonTouchUp() {
        // 视觉恢复动画
        UIView.animate(withDuration: 0.2, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0.5, options: .curveEaseInOut) {
            self.pttButton.transform = .identity
            self.pttButton.backgroundColor = .systemOrange
            self.pttButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_push"), for: .normal)
        }
        
        // 触发底层引擎停止
        PTLocalIntercomManager.shared.stopTalking()
    }
    
    private func updateUIState(_ presentation: Presentation? = nil) {
        guard pageVisible else { return }
        let snapshot = presentation ?? currentPresentation()
        let isRunning = snapshot.isRunning
        let isHandsFree = snapshot.handsFree
        let hasConnectedPeers = snapshot.hasConnectedPeers
        
        if isRunning {
            powerButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_out"), for: .normal)
            powerButton.backgroundColor = .systemRed
            modeSwitchButton.isHidden = false
            pttButton.isHidden = false
            let needsAudioResume = snapshot.needsAudioResume
            resumeAudioButton.isHidden = !needsAudioResume
            modeSwitchButton.isEnabled = !needsAudioResume
            pttButton.isEnabled = !needsAudioResume && hasConnectedPeers
            
            // 恢复免提状态下的 UI
            if isHandsFree {
                modeSwitchButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_change_ptt"), for: .normal)
                modeSwitchButton.backgroundColor = .systemGreen
                pttButton.isEnabled = false
                pttButton.backgroundColor = .systemGray
                pttButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_hand_free_listening"), for: .normal)
            } else {
                modeSwitchButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_change_hand_free"), for: .normal)
                modeSwitchButton.backgroundColor = .darkGray
                modeSwitchButton.isEnabled = hasConnectedPeers && !needsAudioResume
                pttButton.isEnabled = hasConnectedPeers && !needsAudioResume
                pttButton.backgroundColor = hasConnectedPeers && !needsAudioResume ? .systemOrange : .systemGray
                pttButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_push"), for: .normal)
            }
        } else {
            // 引擎没开，禁用这些按钮
            powerButton.setTitle(PTDashboardConfig.languageFunc(text: "ptt_in"), for: .normal)
            powerButton.backgroundColor = PTDashboardConfig.shared.appMainColor
            modeSwitchButton.isHidden = true
            pttButton.isHidden = true
            resumeAudioButton.isHidden = true
        }
    }
}

extension PTPTTViewController: PTLocalIntercomDelegate {

    public func intercomManager(_ manager: PTLocalIntercomManager, didChangeStatus status: String) {
        DispatchQueue.main.async { [weak self] in self?.refreshPeerUI() }
    }

    public func intercomManager(_ manager: PTLocalIntercomManager, didUpdatePeers count: Int) {
        DispatchQueue.main.async { [weak self] in self?.refreshPeerUI() }
    }

    public func intercomManager(_ manager: PTLocalIntercomManager, didUpdatePeerList peers: [MCPeerID]) {
        DispatchQueue.main.async { [weak self] in self?.refreshPeerUI() }
    }

    public func intercomManager(_ manager: PTLocalIntercomManager, speakingPeersChanged speakingPeers: [MCPeerID]) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let members = Set(PTLocalIntercomManager.shared.activePeers)
            let next = Set(speakingPeers).intersection(members)
            guard next != self.speakingPeers else { return }
            self.speakingPeers = next
            guard self.pageVisible else { return }
            for (peer, avatar) in self.peerViews { avatar.setSpeakingGlow(next.contains(peer)) }
        }
    }

    public func intercomManager(_ manager: PTLocalIntercomManager, localUserIsSpeaking: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.renderLocalGlow(PTLocalIntercomManager.shared.isLocalUserSpeaking)
        }
    }

    private func renderLocalGlow(_ speaking: Bool) {
        guard pageVisible, localGlow != speaking else { return }
        localGlow = speaking
        let changes = {
            if speaking {
                self.pttButton.layer.shadowColor = UIColor.systemRed.cgColor
                self.pttButton.layer.shadowRadius = 25
                self.pttButton.layer.shadowOffset = .zero
                self.pttButton.layer.masksToBounds = false
            }
            self.pttButton.layer.shadowOpacity = speaking ? 1 : 0
        }
        let policy = PTMotionPolicy(baseDuration: speaking ? 0.2 : 0.3,
            environment: PTMotionEnvironment(reduceMotion: UIAccessibility.isReduceMotionEnabled,
                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                isVisible: viewIfLoaded?.window != nil,
                isAppActive: viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive))
        switch policy.decision() {
        case .animated(let duration):
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState], animations: changes)
        case .staticOnly, .disabled:
            UIView.performWithoutAnimation(changes)
        }
    }

    public func intercomManager(_ manager: PTLocalIntercomManager, didUpdateNetworkStatusFor peer: MCPeerID, latency: Int, signal: PTNetworkSignalLevel) {
        DispatchQueue.main.async { [weak self] in
            guard let self, PTLocalIntercomManager.shared.activePeers.contains(peer) else { return }
            self.peerSignals[peer] = (latency, signal)
            guard self.pageVisible else { return }
            self.peerViews[peer]?.updateSignal(latency: latency, signal: signal)
        }
    }
}

extension PTPTTViewController:UITextFieldDelegate {}
