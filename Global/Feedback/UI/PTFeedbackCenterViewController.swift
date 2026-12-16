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
    private var reconciliationObserver: Task<Void, Never>?
    private var connectivityTask: Task<Void, Never>?
    private var refreshGeneration: UInt64 = 0
    private var notificationActionInFlight = false
    private var notificationOwnerGeneration: UInt64 = 0
    private var notificationStatusGeneration: UInt64 = 0
    private var pageVisible = false
    private var maintenanceActionInFlight = false
    private var maintenanceState: PTFeedbackManager.LocalMaintenanceState?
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
        self?.startNotificationAction()
    }
    private lazy var maintenanceLabel: UILabel = {
        let label = UILabel()
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.isHidden = true
        return label
    }()
    private lazy var retryPurgeButton = makeButton(title: "") { [weak self] in
        self?.retryMaintenance(history: false)
    }
    private lazy var retryHistoryButton = makeButton(title: "") { [weak self] in
        self?.confirmHistoryRetry()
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
        PTOrdinaryPageTheme.apply(to: view)
        pt_Title = PTFeedbackPresentation.text("feedback_center_title", fallback: "用户反馈")
        scrollView.alwaysBounceVertical = true
        contentStack.axis = .vertical
        contentStack.spacing = 16
        stack.axis = .vertical
        stack.spacing = 12
        stack.distribution = .fill
        [composeButton, historyButton, trendingButton, announcementButton, notificationButton]
            .forEach(stack.addArrangedSubview)
        retryPurgeButton.isHidden = true
        retryHistoryButton.isHidden = true
        [explanationLabel, stack, maintenanceLabel, retryPurgeButton, retryHistoryButton, queueLabel, networkLabel].forEach(contentStack.addArrangedSubview)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneActivated(_:)),
            name: UIScene.didActivateNotification, object: nil)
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

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PTOrdinaryPageTheme.apply(to: view)
        pageVisible = true
        notificationOwnerGeneration &+= 1
        notificationButton.isEnabled = !notificationActionInFlight
        beginRefresh()
        observeConnectivity()
        observeReconciliation()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pageVisible = false
        notificationOwnerGeneration &+= 1
        notificationStatusGeneration &+= 1
        refreshGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        connectivityTask?.cancel()
        connectivityTask = nil
        reconciliationObserver?.cancel()
        reconciliationObserver = nil
        networkLabel.isHidden = true
    }

    @MainActor deinit {
        refreshTask?.cancel()
        connectivityTask?.cancel()
        reconciliationObserver?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func sceneActivated(_ notification: Notification) {
        guard pageVisible, let scene = notification.object as? UIScene,
              viewIfLoaded?.window?.windowScene === scene else { return }
        beginRefresh()
    }

    private func beginRefresh() {
        guard pageVisible, refreshTask == nil else { return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        refreshTask = Task { @MainActor [weak self] in
            defer {
                if self?.refreshGeneration == generation { self?.refreshTask = nil }
            }
            await PTFeedbackBootstrap.configureFromInfoPlist()
            guard !Task.isCancelled, self?.refreshGeneration == generation, self?.pageVisible == true else { return }
            let state = await PTFeedbackManager.shared.localMaintenanceState()
            guard !Task.isCancelled, self?.refreshGeneration == generation, self?.pageVisible == true else { return }
            self?.applyMaintenance(state)
            await self?.refreshState(generation: generation)
        }
    }

    private func observeReconciliation() {
        reconciliationObserver?.cancel()
        let maintenance = PTFeedbackBootstrap.requestReconciliation()
        reconciliationObserver = Task { @MainActor [weak self] in
            await maintenance.value
            guard !Task.isCancelled, self?.pageVisible == true else { return }
            let currentRefresh = self?.refreshTask
            await currentRefresh?.value
            guard !Task.isCancelled, let self, self.pageVisible else { return }
            self.reconciliationObserver = nil
            self.beginRefresh()
        }
    }

    private func observeConnectivity() {
        guard connectivityTask == nil else { return }
        let monitor = PTConnectivityMonitor()
        let owner = notificationOwnerGeneration
        connectivityTask = Task { @MainActor [weak self] in
            let stream = await monitor.snapshots()
            for await snapshot in stream {
                guard !Task.isCancelled, let self, self.pageVisible,
                      self.notificationOwnerGeneration == owner else { break }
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
            if self?.notificationOwnerGeneration == owner { self?.connectivityTask = nil }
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

    private func maintenanceText(_ simplified: String, _ traditional: String, _ english: String, _ spanish: String) -> String {
        let language = PTDashboardConfig.selectedLanguageIdentifier
        if language.hasPrefix("zh-Hant") { return traditional }
        if language.hasPrefix("zh") { return simplified }
        if language.hasPrefix("es") { return spanish }
        return english
    }

    private func applyMaintenance(_ state: PTFeedbackManager.LocalMaintenanceState) {
        maintenanceState = state
        var lines: [String] = []
        if state.pendingPurgeRequired {
            lines.append(maintenanceText(
                "待发送的加密反馈尚未确认清除。提交与上传已暂停，请重试清理。",
                "待傳送的加密回饋尚未確認清除。提交與上傳已暫停，請重試清理。",
                "Deletion of pending encrypted feedback is not confirmed. Submission and upload are paused. Retry deletion.",
                "No se ha confirmado la eliminación de los comentarios cifrados pendientes. El envío está pausado. Reintenta la eliminación."
            ))
        }
        if state.historyPurgeFailed {
            lines.append(maintenanceText(
                "本地反馈历史清除失败，记录可能仍然存在。",
                "本機回饋歷史清除失敗，記錄可能仍然存在。",
                "Local feedback history could not be cleared. Records may still exist.",
                "No se pudo borrar el historial local. Es posible que aún existan registros."
            ))
        }
        if maintenanceActionInFlight || state.pendingPurgeInProgress || state.historyPurgeInProgress {
            lines.append(maintenanceText("正在清理…", "正在清理…", "Deleting…", "Eliminando…"))
        }
        maintenanceLabel.text = lines.joined(separator: "\n")
        maintenanceLabel.isHidden = lines.isEmpty
        retryPurgeButton.setTitle(maintenanceText("重试清除待发送反馈", "重試清除待傳送回饋", "Retry deleting pending feedback", "Reintentar eliminar comentarios pendientes"), for: .normal)
        retryHistoryButton.setTitle(maintenanceText("重试清除本地历史", "重試清除本機歷史", "Retry clearing local history", "Reintentar borrar historial local"), for: .normal)
        retryPurgeButton.isHidden = !state.pendingPurgeRequired
        retryHistoryButton.isHidden = !state.historyPurgeFailed
        let busy = maintenanceActionInFlight || state.pendingPurgeInProgress || state.historyPurgeInProgress
        retryPurgeButton.isEnabled = !busy
        retryHistoryButton.isEnabled = !busy
        composeButton.isEnabled = !busy && !state.pendingPurgeRequired
    }

    private var canPerformMaintenance: Bool {
        pageVisible && !maintenanceActionInFlight &&
        navigationController?.topViewController === self &&
        viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive &&
        presentedViewController == nil
    }

    private func confirmHistoryRetry() {
        guard canPerformMaintenance, maintenanceState?.historyPurgeFailed == true else { return }
        let alert = UIAlertController(
            title: maintenanceText("清除本地反馈历史", "清除本機回饋歷史", "Clear local feedback history", "Borrar historial local"),
            message: maintenanceText("这将删除当前本地历史，包括上次失败后新增的记录。不会删除 CloudKit 中已提交的数据。",
                "這將刪除目前本機歷史，包括上次失敗後新增的記錄。不會刪除 CloudKit 中已提交的資料。",
                "This removes the current local history, including records added since the failed attempt. It does not delete submitted CloudKit data.",
                "Se borrará el historial local actual, incluidos los registros añadidos después del fallo. No se borrarán los datos enviados a CloudKit."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: PTFeedbackPresentation.text("button_cancel", fallback: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: maintenanceText("清除", "清除", "Clear", "Borrar"), style: .destructive) { [weak self] _ in
            Task { @MainActor [weak self] in
                // UIKit may still be dismissing the confirmation.
                self?.retryMaintenance(history: true, confirmed: true)
            }
        })
        present(alert, animated: true)
    }

    private func retryMaintenance(history: Bool, confirmed: Bool = false) {
        guard pageVisible, !maintenanceActionInFlight,
              navigationController?.topViewController === self,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              history ? (confirmed && maintenanceState?.historyPurgeFailed == true) : (canPerformMaintenance && maintenanceState?.pendingPurgeRequired == true)
        else { return }
        maintenanceActionInFlight = true
        if let maintenanceState { applyMaintenance(maintenanceState) }
        Task { @MainActor [weak self] in
            let manager = PTFeedbackManager.shared
            if history { await manager.retryFailedLocalHistoryPurge() }
            else { await manager.retryPendingEncryptedPurge() }
            let state = await manager.localMaintenanceState()
            guard let self else { return }
            self.maintenanceActionInFlight = false
            guard self.pageVisible else { return }
            self.refreshGeneration &+= 1
            self.refreshTask?.cancel()
            self.refreshTask = nil
            self.applyMaintenance(state)
            self.beginRefresh()
        }
    }

    private func refreshState(generation: UInt64) async {
        let feedbackCount = await PTFeedbackManager.shared.pendingUploadCount()
        let attachmentCount = await PTFeedbackAttachmentManager.shared.pendingCount()
        let bodyConflicts = await PTFeedbackManager.shared.conflictCount()
        let attachmentConflicts = await PTFeedbackAttachmentManager.shared.conflictCount()
        let conflicts = bodyConflicts + attachmentConflicts
        let recoveryFailures = await PTFeedbackManager.shared.pendingHistoryRecoveryFailureCount()
        let maintenance = await PTFeedbackManager.shared.localMaintenanceState()
        guard !Task.isCancelled, pageVisible, generation == refreshGeneration else { return }
        applyMaintenance(maintenance)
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
        guard pageVisible, generation == refreshGeneration else { return }
        notificationStatusGeneration &+= 1
        let expectedStatus = notificationStatusGeneration
        let status = await PTFeedbackLocalNotificationManager.shared.authorizationStatus()
        guard !Task.isCancelled, pageVisible, generation == refreshGeneration,
              notificationStatusGeneration == expectedStatus else { return }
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

    private var ownsNotificationPresentation: Bool {
        pageVisible &&
        navigationController?.topViewController === self &&
        viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive &&
        presentedViewController == nil
    }

    private func startNotificationAction() {
        guard ownsNotificationPresentation, !notificationActionInFlight else { return }
        notificationActionInFlight = true
        notificationButton.isEnabled = false
        let owner = notificationOwnerGeneration
        // The permission request may already be issued to iOS when this page leaves.
        // Keep it single-flight, but do not retain the page or present from an old owner.
        Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.notificationActionInFlight = false
                    if self.pageVisible { self.notificationButton.isEnabled = true }
                }
            }
            let manager = PTFeedbackLocalNotificationManager.shared
            let status = await manager.authorizationStatus()
            guard self?.notificationOwnerGeneration == owner,
                  self?.ownsNotificationPresentation == true else { return }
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
            // Read actual current permission rather than applying the old status
            // to a possibly reattached page. Ordinary maintenance refreshes do not
            // invalidate a user's explicit authorization action.
            guard let self, self.pageVisible else { return }
            await self.refreshNotificationButton(generation: self.refreshGeneration)
        }
    }
}
