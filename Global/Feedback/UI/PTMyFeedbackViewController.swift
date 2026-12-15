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
        view.dataSource = self
        view.delegate = self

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

        tableView.snp.makeConstraints { make in
            make.top.equalToSuperview()
                .inset(CGFloat.kNavBarHeight_Total)
            make.left.right.bottom.equalToSuperview()
        }

        emptyLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.left.right.equalToSuperview().inset(40)
        }

        loadingIndicator.snp.makeConstraints { $0.center.equalToSuperview() }
        emptyLabel.isHidden = true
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
        guard refreshTask == nil else { return }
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
            records = next
            tableView.reloadData()
        }
        // Keep the table available for pull-to-refresh even with no records.
        tableView.isHidden = false
        emptyLabel.isHidden = !records.isEmpty
    }
}

extension PTMyFeedbackViewController: UITableViewDataSource {
    func tableView(
        _ tableView: UITableView,
        numberOfRowsInSection section: Int
    ) -> Int {
        records.count
    }

    func tableView(
        _ tableView: UITableView,
        cellForRowAt indexPath: IndexPath
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: "FeedbackCell",
            for: indexPath
        )

        let record = records[indexPath.row]

        var content = cell.defaultContentConfiguration()
        content.text = record.title

        let status = PTFeedbackPresentation.statusTitle(
            record.status
        )
        let module = PTFeedbackPresentation.moduleTitle(
            record.module
        )
        content.secondaryText = "\(status) · \(module)"
        content.secondaryTextProperties.color = .secondaryLabel

        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator

        return cell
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

        guard records.indices.contains(indexPath.row) else { return }
        let controller = PTFeedbackDetailViewController(
            record: records[indexPath.row]
        )

        navigationController?.pushViewController(
            controller,
            animated: true
        )
    }
}
