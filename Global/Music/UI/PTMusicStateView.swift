//
//  PTMusicStateView.swift
//  CrazyDashboard
//
//  English: Shared empty, loading, error and retry presentation for Music screens.
//  Español: Presentación compartida de vacío, carga, error y reintento para Music.
//  中文：为 Music 页面统一提供空状态、加载、错误和重试界面。
//

import UIKit
import PToolsContentState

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
        let showsSkeleton: Bool
    }
    private var lastPresentation: Presentation?
    private var skeletonView: PTOrdinaryListSkeletonView?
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
        actionTitle: String? = nil,
        showsSkeleton: Bool = false
    ) {
        let next = Presentation(message: message, showsRetry: showsRetry, showsLoading: showsLoading,
                                actionTitle: actionTitle, showsSkeleton: showsSkeleton)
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
        // Share PTools' typed state contract while retaining the localized,
        // bounded UIKit renderer. The pinned PTContentStateView hides its
        // content host on loading and has hard-coded retry/error copy.
        let state: PTContentState<Bool>
        if hasContent { state = .content(true) }
        else if loading { state = .loading(previous: nil) }
        else if failed { state = .error(PTContentError(message: errorMessage, retryable: true)) }
        else { state = .empty(PTEmptyState(title: emptyMessage)) }

        switch state.display {
        case .content, .idle:
            render(message: nil, showsRetry: false, showsLoading: false)
        case .loading:
            render(message: loadingMessage, showsRetry: false, showsLoading: true, showsSkeleton: true)
        case .error(let error):
            render(message: error.message, showsRetry: error.retryable, showsLoading: false, actionTitle: retryTitle)
        case .empty(let empty):
            render(message: empty.title, showsRetry: false, showsLoading: false)
        case .offline:
            render(message: errorMessage, showsRetry: true, showsLoading: false, actionTitle: retryTitle)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateActivity()
    }

    private func updateActivity() {
        let loading = lastPresentation?.showsLoading == true && window != nil && !isHidden
        let wantsSkeleton = loading && lastPresentation?.showsSkeleton == true
        if wantsSkeleton, skeletonView == nil { installSkeleton() }
        skeletonView?.isHidden = !wantsSkeleton
        let wantsSpinner = loading && !wantsSkeleton
        if wantsSpinner { activityIndicator.startAnimating() }
        else { activityIndicator.stopAnimating() }
        activityIndicator.isHidden = !wantsSpinner
    }

    private func installSkeleton() {
        // UITableView background state is not a business data source.
        // Use an independent static overlay rather than fictitious rows.
        let skeleton = PTOrdinaryListSkeletonView(frame: .zero)
        skeleton.translatesAutoresizingMaskIntoConstraints = false
        stackView.insertArrangedSubview(skeleton, at: 0)
        let preferredHeight = skeleton.heightAnchor.constraint(equalToConstant: 156)
        preferredHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            skeleton.widthAnchor.constraint(equalTo: stackView.layoutMarginsGuide.widthAnchor),
            skeleton.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, multiplier: 0.4),
            preferredHeight
        ])
        skeletonView = skeleton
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

// Static and bounded: no display link, shimmer, fake diffable IDs or
// accessibility focus on decorative placeholders. The loading label stays
// readable even when available height is too small to show the shapes.
@MainActor
private final class PTOrdinaryListSkeletonView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (view: PTOrdinaryListSkeletonView, _) in view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard bounds.width >= 48, bounds.height >= 24 else { return }
        let rows = min(3, max(1, Int(bounds.height / 44)))
        let rowHeight = bounds.height / CGFloat(rows)
        UIColor.tertiarySystemFill.resolvedColor(with: traitCollection).setFill()
        for row in 0..<rows {
            let y = CGFloat(row) * rowHeight
            let lineHeight = min(11, rowHeight * 0.22)
            let first = CGRect(x: 8, y: y + rowHeight * 0.18,
                               width: (bounds.width - 16) * 0.86, height: lineHeight)
            let second = CGRect(x: 8, y: y + rowHeight * 0.55,
                                width: (bounds.width - 16) * (row == 1 ? 0.43 : 0.63), height: lineHeight)
            UIBezierPath(roundedRect: first, cornerRadius: lineHeight / 2).fill()
            UIBezierPath(roundedRect: second, cornerRadius: lineHeight / 2).fill()
        }
    }
}
