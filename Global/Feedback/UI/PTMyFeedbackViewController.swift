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
    private var didLoadLocal = false
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)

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

    private lazy var emptyLabel: UILabel = {
        let view = UILabel()
        view.numberOfLines = 0
        view.textAlignment = .center
        view.textColor = .secondaryLabel
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.text = PTFeedbackPresentation.text(
            "feedback_empty",
            fallback: "还没有提交过反馈"
        )
        return view
    }()

    override func viewDidLoad() {
        super.viewDidLoad()

        pt_Title = PTFeedbackPresentation.text(
            "feedback_my_feedback",
            fallback: "我的反馈"
        )
        
        view.addSubviews([
            tableView,
            emptyLabel,
            loadingIndicator
        ])

        _ = dataSource
        var initial = NSDiffableDataSourceSnapshot<Int, UUID>()
        initial.appendSections([0])
        dataSource.apply(initial, animatingDifferences: false)
        tableView.snp.makeConstraints { make in
            navigationTopConstraint = make.top.equalToSuperview()
                .inset(CGFloat.kNavBarHeight_Total).constraint
            make.left.right.bottom.equalToSuperview()
        }

        emptyLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.left.right.equalToSuperview().inset(40)
        }

        loadingIndicator.snp.makeConstraints { $0.center.equalToSuperview() }
        emptyLabel.isHidden = true
        emptyLabel.isUserInteractionEnabled = false
        loadingIndicator.accessibilityLabel = PTFeedbackPresentation.text("alert_loading", fallback: "Loading")
    }

    deinit { refreshTask?.cancel() }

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
        refreshRequested()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        loadingIndicator.stopAnimating()
        tableView.refreshControl?.endRefreshing()
    }

    @objc
    private func refreshRequested() {
        guard refreshTask == nil else {
            tableView.refreshControl?.endRefreshing()
            return
        }
        generation &+= 1
        let revision = generation
        if records.isEmpty && !didLoadLocal {
            emptyLabel.isHidden = true
            loadingIndicator.startAnimating()
        }
        refreshTask = Task { @MainActor [weak self] in
            let local = try? await PTFeedbackManager.shared.feedbackRecords()
            guard let self, !Task.isCancelled, self.generation == revision else { return }
            if let local {
                self.didLoadLocal = true
                self.applyRecords(local)
            }
            let remote = try? await PTFeedbackManager.shared.refreshStatuses()
            guard !Task.isCancelled, self.generation == revision else { return }
            if let remote {
                self.didLoadLocal = true
                self.applyRecords(remote)
            }
            self.loadingIndicator.stopAnimating()
            self.tableView.refreshControl?.endRefreshing()
            self.refreshTask = nil
            self.emptyLabel.isHidden = !self.records.isEmpty
            if self.records.isEmpty {
                self.emptyLabel.text = self.didLoadLocal
                    ? PTFeedbackPresentation.text("feedback_empty", fallback: "还没有提交过反馈")
                    : PTFeedbackPresentation.text("feedback_submit_failed", fallback: "读取反馈失败")
            }
        }
    }

    private func applyRecords(_ next: [PTFeedbackLocalRecord]) {
        if records != next {
            let previous = recordsByID
            var unique: [PTFeedbackLocalRecord] = []
            var seen = Set<UUID>()
            for record in next where seen.insert(record.feedbackID).inserted { unique.append(record) }
            records = unique
            recordsByID = Dictionary(uniqueKeysWithValues: unique.map { ($0.feedbackID, $0) })
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            snapshot.appendItems(unique.map(\.feedbackID), toSection: 0)
            let changed = unique.filter { previous[$0.feedbackID] != nil && previous[$0.feedbackID] != $0 }.map(\.feedbackID)
            snapshot.reconfigureItems(changed)
            dataSource.apply(snapshot, animatingDifferences: !UIAccessibility.isReduceMotionEnabled && view.window != nil)
        }
        // Keep the table available for pull-to-refresh even with no records.
        tableView.isHidden = false
        emptyLabel.isHidden = !records.isEmpty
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

        guard let id = dataSource.itemIdentifier(for: indexPath),
              let record = recordsByID[id] else { return }
        let controller = PTFeedbackDetailViewController(record: record)

        navigationController?.pushViewController(
            controller,
            animated: true
        )
    }
}
