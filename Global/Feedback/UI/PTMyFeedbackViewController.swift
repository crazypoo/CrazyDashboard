//
//  PTMyFeedbackViewController.swift
//  CrazyDashboard
//

import UIKit
import PooTools
import SnapKit

@MainActor
final class PTMyFeedbackViewController: PTMotoBaseViewController {

    private var records: [PTFeedbackLocalRecord] = []
    private var recordsByID: [UUID: PTFeedbackLocalRecord] = [:]
    private var navigationTopConstraint: Constraint?
    private var lastNavigationTopInset: CGFloat?
    private lazy var dataSource = UITableViewDiffableDataSource<Int, UUID>(tableView: tableView) { [weak self] table, indexPath, id in
        let cell = table.dequeueReusableCell(withIdentifier: "FeedbackCell", for: indexPath)
        guard let record = self?.recordsByID[id] else {
            cell.contentConfiguration = nil
            cell.accessoryType = .none
            return cell
        }
        var content = cell.defaultContentConfiguration()
        content.text = record.title
        content.secondaryText = "\(PTFeedbackPresentation.statusTitle(record.status)) · \(PTFeedbackPresentation.moduleTitle(record.module))"
        content.secondaryTextProperties.color = .secondaryLabel
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }
    private var refreshTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var visible = false
    private var didFinishRefresh = false
    private var didFailRefresh = false
    private var renderedLanguage: String?
    private let stateView = PTOrdinaryContentStateView(plainAction: true)

    private lazy var tableView: UITableView = {
        let view = UITableView(
            frame: .zero,
            style: .insetGrouped
        )
        view.register(
            UITableViewCell.self,
            forCellReuseIdentifier: "FeedbackCell"
        )
        view.delegate = self
        view.rowHeight = UITableView.automaticDimension
        view.estimatedRowHeight = 64
        view.alwaysBounceVertical = true

        let refresh = UIRefreshControl()
        refresh.addTarget(
            self,
            action: #selector(refreshRequested),
            for: .valueChanged
        )
        view.refreshControl = refresh

        return view
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        PTOrdinaryPageTheme.apply(to: view)

        pt_Title = PTFeedbackPresentation.text(
            "feedback_my_feedback",
            fallback: "我的反馈"
        )
        
        PTOrdinaryPageTheme.apply(to: tableView)
        view.addSubview(tableView)
        tableView.backgroundView = stateView
        stateView.onRetry = { [weak self] in self?.refreshRequested() }

        _ = dataSource
        var initial = NSDiffableDataSourceSnapshot<Int, UUID>()
        initial.appendSections([0])
        dataSource.apply(initial, animatingDifferences: false)
        tableView.snp.makeConstraints { make in
            navigationTopConstraint = make.top.equalToSuperview()
                .inset(CGFloat.kNavBarHeight_Total).constraint
            make.left.right.bottom.equalToSuperview()
        }

        renderState()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              lastNavigationTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastNavigationTopInset = inset
        navigationTopConstraint?.update(inset: inset)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PTOrdinaryPageTheme.apply(to: view)
        visible = true
        refreshRequested()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        stateView.render(message: nil, showsRetry: false, showsLoading: false)
        tableView.refreshControl?.endRefreshing()
    }

    @MainActor deinit { refreshTask?.cancel() }

    @objc
    private func refreshRequested() {
        guard visible else { tableView.refreshControl?.endRefreshing(); return }
        guard refreshTask == nil else { return }
        generation &+= 1
        let revision = generation
        didFailRefresh = false
        refreshTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.generation == revision {
                    self.refreshTask = nil
                    self.tableView.refreshControl?.endRefreshing()
                    self.renderState()
                }
            }
            let local = try? await PTFeedbackManager.shared.feedbackRecords()
            guard !Task.isCancelled, self?.generation == revision, self?.visible == true else { return }
            if let local { self?.applyRecords(local) }
            // Use the same ordered status delivery path as push/foreground
            // refresh. Manual refresh does not deliver a local push alert.
            let outcome = await PTFeedbackNotificationCoordinator.shared.refresh(trigger: .manual)
            guard !Task.isCancelled, self?.generation == revision, self?.visible == true else { return }
            let refreshed = try? await PTFeedbackManager.shared.feedbackRecords()
            guard !Task.isCancelled, let self, self.visible, self.generation == revision else { return }
            self.didFinishRefresh = true
            self.didFailRefresh = outcome == .failed || refreshed == nil
            if let refreshed { self.applyRecords(refreshed) }
        }
        renderState()
    }

    private func renderState() {
        guard visible else {
            stateView.render(message: nil, showsRetry: false, showsLoading: false)
            return
        }
        let error = PTFeedbackPresentation.text("feedback_load_failed", fallback: "读取反馈失败，请重试")
        stateView.renderList(
            hasContent: !records.isEmpty,
            loading: refreshTask != nil || !didFinishRefresh,
            failed: didFailRefresh,
            emptyMessage: PTFeedbackPresentation.text("feedback_empty", fallback: "还没有提交过反馈"),
            loadingMessage: PTFeedbackPresentation.text("alert_loading", fallback: "正在加载"),
            errorMessage: error,
            retryTitle: PTFeedbackPresentation.text("button_retry", fallback: "重试")
        )
        tableView.refreshControl?.accessibilityHint = didFailRefresh && !records.isEmpty ? error : nil
    }

    private func applyRecords(_ next: [PTFeedbackLocalRecord]) {
        let metrics = PTOrdinaryPerformanceMetrics.shared
        let token = metrics.begin(.feedbackList)
        defer { metrics.end(token) }
        var seen = Set<UUID>()
        let unique = next.filter { seen.insert($0.feedbackID).inserted }
        let language = PTDashboardConfig.selectedLanguageIdentifier
        if records != unique || renderedLanguage != language {
            let previous = recordsByID
            let languageChanged = renderedLanguage != language
            renderedLanguage = language
            records = unique
            recordsByID = Dictionary(uniqueKeysWithValues: unique.map { ($0.feedbackID, $0) })
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            snapshot.appendItems(unique.map(\.feedbackID), toSection: 0)
            let changed = unique.filter { previous[$0.feedbackID] != nil && (languageChanged || previous[$0.feedbackID] != $0) }.map(\.feedbackID)
            snapshot.reconfigureItems(changed)
            dataSource.apply(snapshot, animatingDifferences: !UIAccessibility.isReduceMotionEnabled && view.window != nil)
        }
        renderState()
    }
}

extension PTMyFeedbackViewController: UITableViewDelegate {
    func tableView(
        _ tableView: UITableView,
        didSelectRowAt indexPath: IndexPath
    ) {
        tableView.deselectRow(
            at: indexPath,
            animated: true
        )

        guard visible, let id = dataSource.itemIdentifier(for: indexPath),
              let record = recordsByID[id] else { return }
        let controller = PTFeedbackDetailViewController(record: record)

        navigationController?.pushViewController(
            controller,
            animated: true
        )
    }
}
