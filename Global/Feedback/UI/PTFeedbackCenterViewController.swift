//
//  PTFeedbackCenterViewController.swift
//  CrazyDashboard
//

import UIKit
import UserNotifications
import PooTools
import SnapKit
import PToolsConnectivity

@MainActor
final class PTFeedbackCenterViewController: PTMotoBaseViewController {
    private var navigationTopConstraint: Constraint?
    private var lastNavigationTopInset: CGFloat?

    private var refreshTask: Task<Void, Never>?
    private var connectivityTask: Task<Void, Never>?
    private var refreshGeneration: UInt64 = 0
    private var notificationActionInFlight = false
    private lazy var networkLabel: UILabel = {
        let view = UILabel()
        view.textColor = .secondaryLabel
        view.font = .preferredFont(forTextStyle: .footnote)
        view.adjustsFontForContentSizeCategory = true
        view.numberOfLines = 0
        view.isHidden = true
        return view
    }()
    private lazy var explanationLabel: UILabel = {
        let view = UILabel()
        view.numberOfLines = 0
        view.textColor = .secondaryLabel
        view.font = .preferredFont(forTextStyle: .subheadline)
        view.adjustsFontForContentSizeCategory = true
        view.text = PTFeedbackPresentation.text(
            "feedback_privacy_summary",
            fallback: "反馈正文会在设备端脱敏并加密后通过 CloudKit 提交。公开的建议/Issue 只来自服务器再次脱敏后的人工发布内容。"
        )
        return view
    }()

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private lazy var stack = UIStackView()
    private lazy var composeButton = makeButton(
        title: PTFeedbackPresentation.text("feedback_submit", fallback: "提交反馈"),
        primary: true
    ) { [weak self] in
        self?.navigationController?.pushViewController(
            PTFeedbackComposeViewController(), animated: true
        )
    }
    private lazy var historyButton = makeButton(
        title: PTFeedbackPresentation.text("feedback_my_feedback", fallback: "我的反馈")
    ) { [weak self] in
        self?.navigationController?.pushViewController(
            PTMyFeedbackViewController(), animated: true
        )
    }
    private lazy var trendingButton = makeButton(
        title: PTFeedbackPresentation.text("feedback_trending", fallback: "热门反馈 / 投票")
    ) { [weak self] in
        self?.navigationController?.pushViewController(
            PTFeatureSuggestionListViewController(), animated: true
        )
    }
    private lazy var announcementButton = makeButton(
        title: PTFeedbackPresentation.text("feedback_announcements", fallback: "公告")
    ) { [weak self] in
        self?.navigationController?.pushViewController(
            PTAnnouncementListViewController(), animated: true
        )
    }
    private lazy var notificationButton = makeButton(title: "") { [weak self] in
        guard let self else { return }
        Task { await self.handleNotificationAction() }
    }
    private lazy var queueLabel: UILabel = {
        let view = UILabel()
        view.textColor = .tertiaryLabel
        view.font = .preferredFont(forTextStyle: .footnote)
        view.adjustsFontForContentSizeCategory = true
        view.numberOfLines = 0
        return view
    }()

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let measured = PTNavigationBarManager.shared.measuredNavigationTopInset(
                  in: view, navigationController: navigationController
              ) else { return }
        let inset = measured + 24
        guard lastNavigationTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastNavigationTopInset = inset
        navigationTopConstraint?.update(inset: inset)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        pt_Title = PTFeedbackPresentation.text("feedback_center_title", fallback: "用户反馈")
        scrollView.alwaysBounceVertical = true
        contentStack.axis = .vertical
        contentStack.spacing = 16
        stack.axis = .vertical
        stack.spacing = 12
        stack.distribution = .fill
        [composeButton, historyButton, trendingButton, announcementButton, notificationButton]
            .forEach(stack.addArrangedSubview)
        [explanationLabel, stack, queueLabel, networkLabel].forEach(contentStack.addArrangedSubview)
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        scrollView.snp.makeConstraints { make in
            navigationTopConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total + 24).constraint
            make.left.right.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom)
        }
        contentStack.snp.makeConstraints { make in
            make.edges.equalTo(scrollView.contentLayoutGuide).inset(UIEdgeInsets(top: 0, left: 24, bottom: 24, right: 24))
            make.width.equalTo(scrollView.frameLayoutGuide).offset(-48)
        }
    }

    deinit {
        refreshTask?.cancel()
        connectivityTask?.cancel()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        beginRefresh()
        observeConnectivity()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        refreshGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        connectivityTask?.cancel()
        connectivityTask = nil
        networkLabel.isHidden = true
    }

    private func beginRefresh() {
        guard refreshTask == nil else { return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        refreshTask = Task { @MainActor [weak self] in
            await PTFeedbackBootstrap.configureFromInfoPlist()
            guard !Task.isCancelled, let self, self.refreshGeneration == generation else { return }
            await self.refreshState(generation: generation)
            if self.refreshGeneration == generation { self.refreshTask = nil }
        }
    }

    private func observeConnectivity() {
        guard connectivityTask == nil else { return }
        let monitor = PTConnectivityMonitor()
        connectivityTask = Task { @MainActor [weak self] in
            let stream = await monitor.snapshots()
            for await snapshot in stream {
                guard !Task.isCancelled, let self else { break }
                // NWPath is advisory only. Never block submission or cloud retry.
                self.networkLabel.isHidden = snapshot.status != .unsatisfied
                if snapshot.status == .unsatisfied {
                    let language = PTDashboardConfig.selectedLanguageIdentifier
                    self.networkLabel.text = language.hasPrefix("zh")
                        ? (language.hasPrefix("zh-Hant") ? "目前網絡不可用；仍可提交到本機佇列。" : "当前网络不可用；仍可提交到本地队列。")
                        : (language.hasPrefix("es") ? "Sin conexión; aún puedes enviar a la cola local." : "Offline. Feedback can still be queued locally.")
                }
            }
            // Each page owns its own monitor rather than stopping the shared one.
            await monitor.stop()
        }
    }

    private func makeButton(
        title: String,
        primary: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> PTBaseButton {
        let view = PTBaseButton(type: .custom)
        view.setTitle(title, for: .normal)
        view.setTitleColor(.label, for: .normal)
        view.backgroundColor = .secondarySystemBackground
        view.titleLabel?.font = .preferredFont(forTextStyle: primary ? .headline : .body)
        view.titleLabel?.adjustsFontForContentSizeCategory = true
        view.titleLabel?.numberOfLines = 0
        view.titleLabel?.textAlignment = .center
        view.contentEdgeInsets = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        view.snp.makeConstraints { $0.height.greaterThanOrEqualTo(48) }
        view.viewCorner(radius: 10)
        view.addActionHandlers { _ in action() }
        return view
    }

    private func refreshState(generation: UInt64) async {
        let feedbackCount = await PTFeedbackManager.shared.pendingUploadCount()
        let attachmentCount = await PTFeedbackAttachmentManager.shared.pendingCount()
        let bodyConflicts = await PTFeedbackManager.shared.conflictCount()
        let attachmentConflicts = await PTFeedbackAttachmentManager.shared.conflictCount()
        let conflicts = bodyConflicts + attachmentConflicts
        let recoveryFailures = await PTFeedbackManager.shared.pendingHistoryRecoveryFailureCount()
        guard !Task.isCancelled, generation == refreshGeneration else { return }
        let total = max(0, feedbackCount + attachmentCount - conflicts)
        var lines: [String] = []
        if total > 0 {
            lines.append(PTFeedbackPresentation.text("feedback_pending_prefix", fallback: "等待 CloudKit 上传") + ": \(total)")
        }
        if conflicts > 0 {
            let language = PTDashboardConfig.selectedLanguageIdentifier
            let message = language.hasPrefix("zh-Hant") ? "雲端衝突，已保留本機加密資料"
                : language.hasPrefix("zh") ? "云端冲突，已保留本地加密数据"
                : language.hasPrefix("es") ? "Conflictos de iCloud; datos cifrados conservados"
                : "iCloud conflicts; encrypted local data retained"
            lines.append(message + ": \(conflicts)")
        }
        if recoveryFailures > 0 {
            let language = PTDashboardConfig.selectedLanguageIdentifier
            let message = language.hasPrefix("zh-Hant") ? "本機回饋記錄待恢復"
                : language.hasPrefix("zh") ? "本地反馈记录待恢复"
                : language.hasPrefix("es") ? "Registros locales pendientes de recuperación"
                : "Local feedback records awaiting recovery"
            lines.append(message + ": \(recoveryFailures)")
        }
        queueLabel.text = lines.isEmpty ? nil : lines.joined(separator: "\n")
        await refreshNotificationButton(generation: generation)
    }

    private func refreshNotificationButton(generation: UInt64) async {
        let status = await PTFeedbackLocalNotificationManager.shared.authorizationStatus()
        guard !Task.isCancelled, generation == refreshGeneration else { return }
        let title: String
        switch status {
        case .authorized, .provisional, .ephemeral:
            title = PTFeedbackPresentation.text("feedback_notifications_enabled", fallback: "反馈与公告通知：已开启")
        case .denied:
            title = PTFeedbackPresentation.text("feedback_notifications_denied", fallback: "反馈与公告通知：前往系统设置开启")
        case .notDetermined:
            title = PTFeedbackPresentation.text("feedback_notifications_enable", fallback: "开启反馈与公告通知")
        @unknown default:
            title = PTFeedbackPresentation.text("feedback_notifications_enable", fallback: "开启反馈与公告通知")
        }
        notificationButton.setTitle(title, for: .normal)
    }

    private func handleNotificationAction() async {
        guard !notificationActionInFlight else { return }
        notificationActionInFlight = true
        notificationButton.isEnabled = false
        let generation = refreshGeneration
        defer { notificationActionInFlight = false; notificationButton.isEnabled = true }
        let manager = PTFeedbackLocalNotificationManager.shared
        let status = await manager.authorizationStatus()
        guard generation == refreshGeneration,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
        switch status {
        case .notDetermined:
            _ = await manager.requestVisibleAuthorization()
        case .denied:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                await UIApplication.shared.open(url)
            }
        case .authorized, .provisional, .ephemeral:
            break
        @unknown default:
            break
        }
        await refreshNotificationButton(generation: generation)
    }
}
