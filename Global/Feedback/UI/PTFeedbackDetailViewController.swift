//
//  PTFeedbackDetailViewController.swift
//  CrazyDashboard
//  Build75: developer reply / resolution note presentation.
//

import UIKit
import PooTools
import SnapKit
import PToolsDate

@MainActor
final class PTFeedbackDetailViewController: PTMotoBaseViewController {
    private let record: PTFeedbackLocalRecord
    private var topConstraint: Constraint?
    private var lastTopInset: CGFloat?

    init(record: PTFeedbackLocalRecord) {
        self.record = record
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private lazy var scrollView: UIScrollView = UIScrollView()

    private lazy var stackView: UIStackView = {
        let view = UIStackView()
        view.axis = .vertical
        view.spacing = 14
        return view
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        PTOrdinaryPageTheme.apply(to: view)
        pt_Title = PTFeedbackPresentation.text("feedback_detail", fallback: "反馈详情")

        view.addSubview(scrollView)
        scrollView.addSubview(stackView)
        scrollView.snp.makeConstraints { make in
            topConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
            make.left.right.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide)
        }
        stackView.snp.makeConstraints { make in
            make.edges.equalTo(scrollView.contentLayoutGuide).inset(24)
            make.width.equalTo(scrollView.frameLayoutGuide).offset(-48)
        }

        let titleLabel = makeValueLabel(title: record.title, font: .systemFont(ofSize: 22, weight: .bold))
        titleLabel.accessibilityTraits.insert(.header)
        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(makeValueLabel(title: PTFeedbackPresentation.statusTitle(record.status), font: .systemFont(ofSize: 16, weight: .semibold)))
        stackView.addArrangedSubview(makeValueLabel(title: PTFeedbackPresentation.moduleTitle(record.module), font: .systemFont(ofSize: 14)))
        stackView.addArrangedSubview(makeValueLabel(title: record.bodyPreview, font: .systemFont(ofSize: 15)))

        let language = PTDashboardConfig.selectedLanguageIdentifier
        if let reply = record.localizedDeveloperReply(languageIdentifier: language), !reply.isEmpty {
            stackView.addArrangedSubview(makeDivider())
            let replyHeading = makeValueLabel(
                title: PTFeedbackPresentation.text("feedback_developer_reply", fallback: "开发者回复"),
                font: .systemFont(ofSize: 16, weight: .semibold)
            )
            replyHeading.accessibilityTraits.insert(.header)
            stackView.addArrangedSubview(replyHeading)
            let replyLabel = makeValueLabel(title: reply, font: .systemFont(ofSize: 15))
            replyLabel.textColor = .secondaryLabel
            stackView.addArrangedSubview(replyLabel)

            if let epoch = record.developerReplyUpdatedAtEpochMilliseconds {
                // Keep the server's millisecond contract explicit and
                // preserve the existing medium/short presentation format.
                let date = Date.fromTimestamp(TimeInterval(epoch), unit: .milliseconds)
                let context = PTDateContext(calendar: .current, timeZone: .current,
                                            locale: Locale(identifier: language))
                let formatter = DateFormatter()
                formatter.locale = context.locale
                formatter.calendar = context.calendar
                formatter.timeZone = context.timeZone
                formatter.dateStyle = .medium
                formatter.timeStyle = .short
                let time = makeValueLabel(
                    title: formatter.string(from: date),
                    font: .systemFont(ofSize: 12)
                )
                time.textColor = .tertiaryLabel
                stackView.addArrangedSubview(time)
            }
        }

        if let resolutionBuild = record.resolutionBuild, !resolutionBuild.isEmpty {
            stackView.addArrangedSubview(
                makeValueLabel(
                    title: PTFeedbackPresentation.text("feedback_resolution_build", fallback: "解决版本") + ": \(resolutionBuild)",
                    font: .systemFont(ofSize: 14)
                )
            )
        }

        if let issueNumber = record.issueNumber {
            let button = PTBaseButton(type: .custom)
            button.setTitle("GitHub Issue #\(issueNumber)", for: .normal)
            button.setTitleColor(PTDashboardConfig.shared.appMainColor, for: .normal)
            button.accessibilityTraits.insert(.link)
            button.addActionHandlers { [weak self] _ in
                guard let self, self.navigationController?.topViewController === self,
                      self.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
                      let url = URL(string: "https://github.com/crazypoo/CrazyDashboard/issues/\(issueNumber)") else { return }
                UIApplication.shared.open(url)
            }
            stackView.addArrangedSubview(button)
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.snp.makeConstraints { make in make.height.greaterThanOrEqualTo(44) }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PTOrdinaryPageTheme.apply(to: view)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              lastTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastTopInset = inset
        topConstraint?.update(inset: inset)
    }

    private func makeValueLabel(title: String, font: UIFont) -> UILabel {
        let view = UILabel()
        view.numberOfLines = 0
        view.text = title
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        return view
    }

    private func makeDivider() -> UIView {
        let view = UIView()
        view.backgroundColor = .separator
        view.snp.makeConstraints { make in make.height.equalTo(1 / max(1, traitCollection.displayScale)) }
        return view
    }
}
