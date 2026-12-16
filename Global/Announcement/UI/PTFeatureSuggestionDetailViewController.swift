//
//  PTFeatureSuggestionDetailViewController.swift
//  CrazyDashboard
//

import UIKit
import PooTools
import SnapKit

@MainActor
final class PTFeatureSuggestionDetailViewController: PTMotoBaseViewController {
    private var suggestion: PTFeatureSuggestion
    private var voted: Bool?
    private var visible = false
    private var readGeneration: UInt64 = 0
    private var readTask: Task<Void, Never>?
    private var voteTask: Task<Void, Never>?
    private var voteError = false
    private var readError = false
    private var topConstraint: Constraint?
    private var lastTopInset: CGFloat?

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let summaryLabel = UILabel()
    private let metaLabel = UILabel()
    private let statusLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private lazy var voteButton: PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.setTitleColor(.white, for: .normal)
        view.setBackgroundColor(color: PTDashboardConfig.shared.appMainColor, forState: .normal)
        view.viewCorner(radius: 10)
        view.titleLabel?.font = .preferredFont(forTextStyle: .body)
        view.titleLabel?.adjustsFontForContentSizeCategory = true
        view.titleLabel?.numberOfLines = 0
        view.titleLabel?.textAlignment = .center
        view.addActionHandlers { [weak self] _ in self?.toggleVote() }
        return view
    }()

    init(suggestion: PTFeatureSuggestion) {
        self.suggestion = suggestion
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        PTOrdinaryPageTheme.apply(to: view)
        pt_Title = suggestion.title
        stack.axis = .vertical
        stack.spacing = 18
        for (label, style) in [(summaryLabel, UIFont.TextStyle.body),
                               (metaLabel, .footnote), (statusLabel, .footnote)] {
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: style)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = label === summaryLabel ? PTOrdinaryPageTheme.primaryText : PTOrdinaryPageTheme.secondaryText
        }
        retryButton.setTitle(PTFeedbackPresentation.text("button_retry", fallback: "重试"), for: .normal)
        retryButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.addTarget(self, action: #selector(retryRead), for: .touchUpInside)
        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        [summaryLabel, metaLabel, voteButton, statusLabel, retryButton].forEach { stack.addArrangedSubview($0) }
        scrollView.snp.makeConstraints { make in
            topConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
            make.left.right.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide)
        }
        stack.snp.makeConstraints { make in
            make.edges.equalTo(scrollView.contentLayoutGuide).inset(24)
            make.width.equalTo(scrollView.frameLayoutGuide).offset(-48)
        }
        voteButton.snp.makeConstraints { $0.height.greaterThanOrEqualTo(48) }
        retryButton.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
        NotificationCenter.default.addObserver(self, selector: #selector(cacheChanged),
                                               name: .ptFeatureSuggestionsDidChange, object: nil)
        refreshView()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PTOrdinaryPageTheme.apply(to: view)
        visible = true
        if voteTask == nil { loadVoteState() }
        refreshView()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        readGeneration &+= 1
        readTask?.cancel()
        readTask = nil
        // Do not cancel a submitted CloudKit mutation: the server may
        // already have committed it. Its terminal result never presents UI
        // on a departed page.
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
        readTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func retryRead() {
        voteError = false
        loadVoteState()
    }

    @objc private func cacheChanged() {
        guard visible, voteTask == nil else { return }
        loadVoteState()
    }

    private func loadVoteState() {
        guard visible, voteTask == nil else { return }
        readGeneration &+= 1
        let expected = readGeneration
        let id = suggestion.suggestionID
        readTask?.cancel()
        voted = nil
        readError = false
        readTask = Task { @MainActor [weak self] in
            let manager = PTFeatureSuggestionManager.shared
            let cached = await manager.suggestions()
            let result: Bool?
            do { result = try await manager.isVoted(suggestionID: id) }
            catch { result = nil }
            guard !Task.isCancelled, let self, self.visible,
                  self.readGeneration == expected, self.voteTask == nil else { return }
            self.readTask = nil
            if let latest = cached.first(where: { $0.suggestionID == id }) { self.suggestion = latest }
            self.voted = result
            self.readError = result == nil
            self.refreshView()
        }
        refreshView()
    }

    private func refreshView() {
        guard visible || !isViewLoaded || viewIfLoaded?.window == nil else { return }
        summaryLabel.text = suggestion.summary
        metaLabel.text = "\(suggestion.module) · \(suggestion.voteCount) votes · \(suggestion.reportCount) reports · \(PTFeatureSuggestionPresentation.status(suggestion.state))"
        voteButton.isHidden = !suggestion.isVotingOpen
        voteButton.isEnabled = visible && suggestion.isVotingOpen && voted != nil && readTask == nil && voteTask == nil
        voteButton.setTitle(
            voted == true
                ? PTFeedbackPresentation.text("feedback_vote_remove", fallback: "取消我也遇到了")
                : PTFeedbackPresentation.text("feedback_vote_add", fallback: "我也遇到了 / +1"),
            for: .normal
        )
        if voteTask != nil || readTask != nil {
            statusLabel.text = PTFeedbackPresentation.text("alert_loading", fallback: "正在加载")
        } else if readError || voteError {
            statusLabel.text = PTFeedbackPresentation.text("feedback_load_failed", fallback: "操作状态暂时无法确认，请重试")
        } else {
            statusLabel.text = nil
        }
        statusLabel.isHidden = statusLabel.text == nil
        retryButton.isHidden = !(readError || voteError) || readTask != nil || voteTask != nil
        // The title describes the available action; selected describes the current state.
        // Do not announce the opposite action as the current accessibility value.
        voteButton.accessibilityValue = nil
        if voted == true { voteButton.accessibilityTraits.insert(.selected) }
        else { voteButton.accessibilityTraits.remove(.selected) }
    }

    private func toggleVote() {
        guard visible, viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              suggestion.isVotingOpen, let voted, voteTask == nil, readTask == nil else { return }
        let id = suggestion.suggestionID
        let desired = !voted
        voteError = false
        readError = false
        voteTask = Task { @MainActor [weak self] in
            let manager = PTFeatureSuggestionManager.shared
            var failed = false
            do { try await manager.setVoted(desired, suggestionID: id) }
            catch { failed = true }
            // Resolve even an ambiguous write failure against the server;
            // never infer success by blindly toggling the previous UI value.
            let confirmed: Bool?
            do { confirmed = try await manager.isVoted(suggestionID: id) }
            catch { confirmed = nil }
            let cached = await manager.suggestions()
            guard let self else { return }
            self.voteTask = nil
            self.voted = confirmed
            self.readError = confirmed == nil
            self.voteError = confirmed != desired || (failed && confirmed == nil)
            if let latest = cached.first(where: { $0.suggestionID == id }) { self.suggestion = latest }
            guard self.visible else { return }
            self.refreshView()
        }
        refreshView()
    }
}
