//
//  PTMusicStateView.swift
//  CrazyDashboard
//
//  English: Shared empty, loading, error and retry presentation for Music screens.
//  Español: Presentación compartida de vacío, carga, error y reintento para Music.
//  中文：为 Music 页面统一提供空状态、加载、错误和重试界面。
//

import UIKit

@MainActor
final class PTOrdinaryContentStateView: UIView {

    var onRetry: (() -> Void)?

    private let messageLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private struct Presentation: Equatable {
        let message: String?
        let showsRetry: Bool
        let showsLoading: Bool
        let actionTitle: String?
    }
    private var lastPresentation: Presentation?
    private lazy var stackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [activityIndicator, messageLabel, retryButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        return stack
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }

    convenience init(plainAction: Bool) {
        self.init(frame: .zero)
        if plainAction { retryButton.configuration = .plain() }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func render(
        message: String?,
        showsRetry: Bool,
        showsLoading: Bool,
        actionTitle: String? = nil
    ) {
        let next = Presentation(message: message, showsRetry: showsRetry, showsLoading: showsLoading, actionTitle: actionTitle)
        guard next != lastPresentation else { return }
        lastPresentation = next
        isHidden = message == nil
        messageLabel.text = message
        retryButton.isHidden = !showsRetry
        retryButton.configuration?.title = actionTitle ?? NSLocalizedString("重试", comment: "")

        activityIndicator.accessibilityLabel = showsLoading ? message : nil
        updateActivity()
    }

    // Shared precedence: cached content is never covered by an ordinary
    // refresh; without content, distinguish pending, failure and known empty.
    func renderList(hasContent: Bool, loading: Bool, failed: Bool,
                    emptyMessage: String, loadingMessage: String,
                    errorMessage: String, retryTitle: String) {
        if hasContent {
            render(message: nil, showsRetry: false, showsLoading: false)
        } else if loading {
            render(message: loadingMessage, showsRetry: false, showsLoading: true)
        } else if failed {
            render(message: errorMessage, showsRetry: true, showsLoading: false, actionTitle: retryTitle)
        } else {
            render(message: emptyMessage, showsRetry: false, showsLoading: false)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateActivity()
    }

    private func updateActivity() {
        let loading = lastPresentation?.showsLoading == true && window != nil && !isHidden
        if loading { activityIndicator.startAnimating() }
        else { activityIndicator.stopAnimating() }
        activityIndicator.isHidden = !loading
    }

    private func setupView() {
        backgroundColor = .clear
        messageLabel.textAlignment = .center
        messageLabel.textColor = .secondaryLabel
        messageLabel.font = .preferredFont(forTextStyle: .body)
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.numberOfLines = 0
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.titleLabel?.numberOfLines = 0
        retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        retryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true

        retryButton.configuration = .borderedProminent()
        retryButton.configuration?.title = NSLocalizedString("重试", comment: "")
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)

        addSubview(stackView)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isHidden = true
    }

    @objc private func retryTapped() {
        onRetry?()
    }
}

// Existing Music pages retain their source-compatible name and render API.
typealias PTMusicStateView = PTOrdinaryContentStateView
