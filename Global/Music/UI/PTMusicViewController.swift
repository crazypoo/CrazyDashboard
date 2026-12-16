//
//  PTMusicViewController.swift
//  CrazyDashboard
//

import UIKit
import Combine
import MusicKit
import PooTools

@MainActor
class PTMusicViewController: PTMotoBaseViewController {

    private let modeControl = UISegmentedControl(
        items: [
            PTMusicPlayerMode.system.displayName,
            PTMusicPlayerMode.application.displayName
        ]
    )

    private let playerView = PTMusicPlayerView()
    private let permissionLabel = UILabel()
    private let authorizeButton = UIButton(type: .system)

    private let playbackManager = PTMusicPlaybackManager.shared
    private let authorizationManager = PTMusicAuthorizationManager.shared

    private var cancellables = Set<AnyCancellable>()
    private var pageVisible = false
    private var ownerGeneration: UInt64 = 0
    private var actionGeneration: UInt64 = 0
    private var authorizationTask: Task<Void, Never>?
    private var authorizationRequestID: UUID?

    lazy var searchButton:PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.setImage(UIImage(.magnifyingglass), for: .normal)
        view.accessibilityLabel = NSLocalizedString("搜索 Apple Music", comment: "")
        view.addActionHandlers(handler: { [weak self] _ in
            self?.openSearch()
        })
        view.bounds = .init(x: 0, y: 0, width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize)
        return view
    }()
    
    lazy var libButton:PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.setImage(UIImage(systemName: "music.note.list"), for: .normal)
        view.accessibilityLabel = NSLocalizedString("我的音乐", comment: "")
        view.addActionHandlers(handler: { [weak self] _ in
            self?.openLibrary()
        })
        view.bounds = .init(x: 0, y: 0, width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize)
        return view
    }()
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        setCustomRightButtons(buttons: [searchButton,libButton], buttonSpacing: CGFloat.GlobalItemSpacing)
        pageVisible = true
        ownerGeneration &+= 1
        authorizeButton.isEnabled = authorizationTask == nil
        bindState()
        playerView.render(playbackManager.snapshot)
        updateAuthorizationUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        beginAuthorization(explicit: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pageVisible = false
        ownerGeneration &+= 1
        actionGeneration &+= 1
        cancellables.removeAll()
        authorizationRequestID = nil
        authorizationTask?.cancel()
        authorizationTask = nil
    }

    @MainActor deinit {
        authorizationTask?.cancel()
    }

    private var ownsPresentation: Bool {
        pageVisible && navigationController?.topViewController === self &&
        viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive &&
        presentedViewController == nil
    }

    public override func viewDidLoad() {
        super.viewDidLoad()

        pt_Title = NSLocalizedString("音乐", comment: "")
        view.backgroundColor = .black

        setupUI()
        bindActions()
    }

    private func setupUI() {
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.selectedSegmentIndex = playbackManager.mode == .system ? 0 : 1
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)

        permissionLabel.translatesAutoresizingMaskIntoConstraints = false
        permissionLabel.textAlignment = .center
        permissionLabel.textColor = .secondaryLabel
        permissionLabel.numberOfLines = 0
        permissionLabel.font = .preferredFont(forTextStyle: .body)
        permissionLabel.adjustsFontForContentSizeCategory = true
        permissionLabel.isHidden = true

        authorizeButton.translatesAutoresizingMaskIntoConstraints = false
        authorizeButton.configuration = .filled()
        authorizeButton.configuration?.title = NSLocalizedString("允许访问 Apple Music", comment: "")
        authorizeButton.addTarget(self, action: #selector(authorizeTapped), for: .touchUpInside)
        authorizeButton.isHidden = true
        authorizeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let authorizationStack = UIStackView(
            arrangedSubviews: [permissionLabel, authorizeButton]
        )
        authorizationStack.translatesAutoresizingMaskIntoConstraints = false
        authorizationStack.axis = .vertical
        authorizationStack.alignment = .center
        authorizationStack.spacing = 12

        playerView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(modeControl)
        view.addSubview(playerView)
        view.addSubview(authorizationStack)

        NSLayoutConstraint.activate([
            modeControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            modeControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            modeControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            playerView.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 8),
            playerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerView.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor),

            authorizationStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            authorizationStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            authorizationStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 28),
            authorizationStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -28)
        ])

        updateAuthorizationUI()
    }

    private func bindState() {
        guard cancellables.isEmpty else { return }
        playbackManager.$snapshot
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshot in
                guard let self, self.pageVisible else { return }
                self.playerView.render(snapshot)
                let index = snapshot.mode == .system ? 0 : 1
                if self.modeControl.selectedSegmentIndex != index { self.modeControl.selectedSegmentIndex = index }
            }
            .store(in: &cancellables)

        authorizationManager.$authorizationStatus
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.pageVisible else { return }
                self.updateAuthorizationUI()
            }
            .store(in: &cancellables)
    }

    private func bindActions() {
        playerView.onPlayPause = { [weak self] in
            self?.performPlaybackAction {
                try await PTMusicPlaybackManager.shared.togglePlayPause()
            }
        }

        playerView.onPrevious = { [weak self] in
            self?.performPlaybackAction {
                try await PTMusicPlaybackManager.shared.previous()
            }
        }

        playerView.onNext = { [weak self] in
            self?.performPlaybackAction {
                try await PTMusicPlaybackManager.shared.next()
            }
        }

        playerView.onShuffle = {
            let manager = PTMusicPlaybackManager.shared
            manager.setShuffleEnabled(!manager.snapshot.shuffleEnabled)
        }

        playerView.onRepeat = {
            PTMusicPlaybackManager.shared.cycleRepeatMode()
        }

        playerView.onSeek = { seconds in
            PTMusicPlaybackManager.shared.seek(to: seconds)
        }
    }

    private func updateAuthorizationUI() {
        let status = authorizationManager.authorizationStatus

        switch status {
        case .authorized:
            permissionLabel.isHidden = true
            authorizeButton.isHidden = true
            playerView.isHidden = false
            navigationItem.rightBarButtonItems?.forEach { $0.isEnabled = true }

        case .notDetermined:
            authorizeButton.configuration?.title = NSLocalizedString("允许访问 Apple Music", comment: "")
            permissionLabel.text = NSLocalizedString(
                "需要 Apple Music 权限才能访问音乐资料库和目录。",
                comment: ""
            )
            permissionLabel.isHidden = false
            authorizeButton.isHidden = false
            playerView.isHidden = true
            navigationItem.rightBarButtonItems?.forEach { $0.isEnabled = false }

        case .denied:
            permissionLabel.text = NSLocalizedString(
                "Apple Music 权限已关闭，请前往系统设置重新允许。",
                comment: ""
            )
            permissionLabel.isHidden = false
            authorizeButton.configuration?.title = NSLocalizedString("打开设置", comment: "")
            authorizeButton.isHidden = false
            playerView.isHidden = true
            navigationItem.rightBarButtonItems?.forEach { $0.isEnabled = false }

        case .restricted:
            permissionLabel.text = NSLocalizedString(
                "当前设备限制了 Apple Music 访问。",
                comment: ""
            )
            permissionLabel.isHidden = false
            authorizeButton.isHidden = true
            playerView.isHidden = true
            navigationItem.rightBarButtonItems?.forEach { $0.isEnabled = false }

        @unknown default:
            permissionLabel.text = NSLocalizedString(
                "Apple Music 当前不可用。",
                comment: ""
            )
            permissionLabel.isHidden = false
            authorizeButton.isHidden = true
            playerView.isHidden = true
            navigationItem.rightBarButtonItems?.forEach { $0.isEnabled = false }
        }
    }

    @objc private func authorizeTapped() {
        guard ownsPresentation, authorizationTask == nil else { return }
        if authorizationManager.authorizationStatus == .denied {
            guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else {
                return
            }

            UIApplication.shared.open(settingsURL)
            return
        }

        beginAuthorization(explicit: true)
    }

    private func beginAuthorization(explicit: Bool) {
        guard ownsPresentation, authorizationTask == nil else { return }
        let generation = ownerGeneration
        let requestID = UUID()
        authorizationRequestID = requestID
        authorizeButton.isEnabled = false
        authorizationTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.authorizationRequestID == requestID {
                    self.authorizationTask = nil
                    self.authorizationRequestID = nil
                    self.authorizeButton.isEnabled = true
                }
            }
            guard !Task.isCancelled, self?.ownerGeneration == generation,
                  self?.ownsPresentation == true else { return }
            if explicit {
                _ = await PTMusicAuthorizationManager.shared.requestAuthorization()
            } else {
                await PTMusicCoordinator.shared.bootstrap(requestAuthorizationIfNeeded: true)
            }
            guard !Task.isCancelled, let self, self.pageVisible,
                  self.ownerGeneration == generation else { return }
            self.updateAuthorizationUI()
        }
    }

    @objc private func modeChanged() {
        guard ownsPresentation else { return }
        actionGeneration &+= 1
        let mode: PTMusicPlayerMode = modeControl.selectedSegmentIndex == 0
            ? .system
            : .application

        playbackManager.setMode(mode)
    }

    @objc private func openSearch() {
        guard ownsPresentation, authorizationManager.isAuthorized else { return }
        PTMusicRouter.openSearch(from: self)
    }

    @objc private func openLibrary() {
        guard ownsPresentation, authorizationManager.isAuthorized else { return }
        PTMusicRouter.openLibrary(from: self)
    }

    private func performPlaybackAction(
        _ operation: @escaping @MainActor () async throws -> Void
    ) {
        guard ownsPresentation else { return }
        actionGeneration &+= 1
        let action = actionGeneration
        let owner = ownerGeneration
        // Once issued, playback is owned by the shared player, not this page.
        // Only stale UI completion is suppressed when the page disappears.
        Task { @MainActor [weak self] in
            // Admission was checked synchronously at the explicit tap.
            // Do not discard an issued playback command merely because
            // another tap or a navigation transition followed it.
            do {
                try await operation()
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.ownerGeneration == owner,
                      self.actionGeneration == action, self.ownsPresentation else { return }
                self.playerView.render(self.playbackManager.snapshot)
                self.showError(error.localizedDescription)
            }
        }
    }

    private func showError(_ message: String) {
        guard ownsPresentation else { return }
        let alert = UIAlertController(
            title: NSLocalizedString("Apple Music", comment: ""),
            message: message,
            preferredStyle: .alert
        )

        alert.addAction(
            UIAlertAction(
                title: NSLocalizedString("确定", comment: ""),
                style: .default
            )
        )

        present(alert, animated: true)
    }
}
