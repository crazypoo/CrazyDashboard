//
//  PTAnnouncementListViewController.swift
//  CrazyDashboard
//

import UIKit
import PooTools
import SnapKit

@MainActor
final class PTAnnouncementListViewController: PTMotoBaseViewController {
    private var values: [PTAnnouncement] = []
    private var valuesByID: [String: PTAnnouncement] = [:]
    private var renderedLanguage: String?
    private var visible = false
    private var generation: UInt64 = 0
    private var refreshTask: Task<Void, Never>?
    private var cacheTask: Task<Void, Never>?
    private var cacheGeneration: UInt64 = 0
    private var didFinishRefresh = false
    private var didFailRefresh = false
    private var topConstraint: Constraint?
    private var lastTopInset: CGFloat?

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let refreshControl = UIRefreshControl()
    private let stateView = PTOrdinaryContentStateView(plainAction: true)

    private lazy var dataSource = UITableViewDiffableDataSource<Int, String>(tableView: tableView) { [weak self] table, path, id in
        guard let self, let item = self.valuesByID[id] else { return nil }
        let cell = table.dequeueReusableCell(withIdentifier: "announcement", for: path)
        let language = PTDashboardConfig.selectedLanguageIdentifier
        var config = cell.defaultContentConfiguration()
        config.text = item.localizedTitle(languageIdentifier: language)
        config.secondaryText = String(item.localizedBody(languageIdentifier: language).prefix(120))
        config.textProperties.numberOfLines = 0
        config.textProperties.adjustsFontForContentSizeCategory = true
        config.secondaryTextProperties.adjustsFontForContentSizeCategory = true
        config.secondaryTextProperties.numberOfLines = self.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        PTOrdinaryPageTheme.apply(to: view)
        pt_Title = PTFeedbackPresentation.text("feedback_announcements", fallback: "公告")
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 80
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "announcement")
        tableView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(refreshRequested), for: .valueChanged)
        _ = dataSource
        var initial = NSDiffableDataSourceSnapshot<Int, String>()
        initial.appendSections([0])
        dataSource.apply(initial, animatingDifferences: false)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: PTAnnouncementListViewController, previousTraits: UITraitCollection) in
            guard self.traitCollection.preferredContentSizeCategory.isAccessibilityCategory !=
                    previousTraits.preferredContentSizeCategory.isAccessibilityCategory else { return }
            var snapshot = self.dataSource.snapshot()
            guard !snapshot.itemIdentifiers.isEmpty else { return }
            snapshot.reconfigureItems(snapshot.itemIdentifiers)
            self.dataSource.apply(snapshot, animatingDifferences: false)
        }
        PTOrdinaryPageTheme.apply(to: tableView)
        view.addSubview(tableView)
        tableView.snp.makeConstraints { make in
            topConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
            make.left.right.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide)
        }

        stateView.onRetry = { [weak self] in self?.refreshRequested() }
        tableView.backgroundView = stateView
        tableView.alwaysBounceVertical = true
        renderState()
        NotificationCenter.default.addObserver(self, selector: #selector(reloadFromCache),
            name: .ptAnnouncementsDidChange, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PTOrdinaryPageTheme.apply(to: view)
        visible = true
        reloadFromCache()
        if !didFinishRefresh || didFailRefresh { refreshRequested() }
        else { renderState() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        generation &+= 1
        cacheGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        cacheTask?.cancel()
        cacheTask = nil
        refreshControl.endRefreshing()
        stateView.render(message: nil, showsRetry: false, showsLoading: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              lastTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastTopInset = inset
        topConstraint?.update(inset: inset)
    }

    @MainActor deinit {
        refreshTask?.cancel()
        cacheTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func refreshRequested() {
        guard visible else { refreshControl.endRefreshing(); return }
        guard refreshTask == nil else { return }
        generation &+= 1
        let expected = generation
        // A cancelled refresh is not a completed empty/content result.
        didFinishRefresh = false
        didFailRefresh = false
        refreshTask = Task { @MainActor [weak self] in
            var failed = false
            do {
                _ = try await PTAnnouncementManager.shared.refresh(includeUnknownAsChange: false)
            } catch {
                // A provider may report cancellation independently of the UI task.
                guard !Task.isCancelled else { return }
                failed = true
            }
            let cached = await PTAnnouncementManager.shared.announcements()
            guard !Task.isCancelled, let self, self.visible, self.generation == expected else { return }
            self.refreshTask = nil
            self.didFinishRefresh = true
            self.didFailRefresh = failed
            self.refreshControl.endRefreshing()
            // Invalidate an older cache read before publishing the terminal refresh.
            self.cacheGeneration &+= 1
            self.cacheTask?.cancel()
            self.cacheTask = nil
            self.apply(cached)
        }
        renderState()
    }

    @objc private func reloadFromCache() {
        guard visible else { return }
        cacheGeneration &+= 1
        let expected = cacheGeneration
        cacheTask?.cancel()
        cacheTask = Task { @MainActor [weak self] in
            let cached = await PTAnnouncementManager.shared.announcements()
            guard !Task.isCancelled, let self, self.visible, self.cacheGeneration == expected else { return }
            self.cacheTask = nil
            self.apply(cached)
        }
    }

    private func apply(_ input: [PTAnnouncement]) {
        let metrics = PTOrdinaryPerformanceMetrics.shared
        let token = metrics.begin(.announcementList)
        defer { metrics.end(token) }
        var seen = Set<String>()
        let next = input.filter { seen.insert($0.id).inserted }
        let language = PTDashboardConfig.selectedLanguageIdentifier
        if next != values || renderedLanguage != language {
            let previous = valuesByID
            let languageChanged = renderedLanguage != language
            values = next
            valuesByID = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0) })
            renderedLanguage = language
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(next.map(\.id), toSection: 0)
            snapshot.reconfigureItems(next.filter {
                previous[$0.id] != nil && (languageChanged || previous[$0.id] != $0)
            }.map(\.id))
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        renderState()
    }

    private func renderState() {
        guard visible else {
            stateView.render(message: nil, showsRetry: false, showsLoading: false)
            return
        }
        let failed = PTFeedbackPresentation.text("feedback_load_failed", fallback: "加载失败，请重试")
        stateView.renderList(
            hasContent: !values.isEmpty,
            loading: refreshTask != nil || !didFinishRefresh,
            failed: didFailRefresh,
            emptyMessage: PTFeedbackPresentation.text("feedback_announcements_empty", fallback: "暂无公告"),
            loadingMessage: PTFeedbackPresentation.text("loading", fallback: "正在加载"),
            errorMessage: failed,
            retryTitle: PTFeedbackPresentation.text("button_retry", fallback: "重试")
        )
        refreshControl.accessibilityHint = didFailRefresh && !values.isEmpty ? failed : nil
    }
}

extension PTAnnouncementListViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard visible, navigationController?.topViewController === self,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              let id = dataSource.itemIdentifier(for: indexPath),
              let item = valuesByID[id] else { return }
        navigationController?.pushViewController(
            PTAnnouncementDetailViewController(announcement: item), animated: true
        )
    }
}
