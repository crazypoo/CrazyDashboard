//
//  PTAnnouncementDetailViewController.swift
//  CrazyDashboard
//

import UIKit
import PooTools
import PToolsConstraintLayout

@MainActor
final class PTAnnouncementDetailViewController: PTMotoBaseViewController {
    private let announcement: PTAnnouncement
    private let textView = UITextView()
    private var topConstraint: PTLayoutConstraint?
    private var fallbackTopConstraint: NSLayoutConstraint?
    private var lastTopInset: CGFloat?
    private var renderedLanguage: String?

    init(announcement: PTAnnouncement) {
        self.announcement = announcement
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        PTOrdinaryPageTheme.apply(to: view)
        textView.isSelectable = true
        textView.isEditable = false
        textView.backgroundColor = .clear
        textView.textColor = PTOrdinaryPageTheme.primaryText
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.accessibilityIdentifier = "announcement.body"
        view.addSubview(textView)
        let initialInset = CGFloat.kNavBarHeight_Total + 12
        let result = textView.ptLayout.makeConstraints { make in
            topConstraint = make.top.equalToSuperview().offset(initialInset).constraint
            make.leading.trailing.equalToSuperview().inset(16)
            make.bottom.equalTo(view.safeAreaLayoutGuide)
        }
        // The pinned layout engine validates before committing. If it
        // rejects the transaction, use one native constraint set instead.
        if !result.isSuccess {
            topConstraint = nil
            textView.translatesAutoresizingMaskIntoConstraints = false
            let top = textView.topAnchor.constraint(equalTo: view.topAnchor, constant: initialInset)
            fallbackTopConstraint = top
            NSLayoutConstraint.activate([
                top,
                textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
            ])
        }
        renderLanguage()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PTOrdinaryPageTheme.apply(to: view)
        renderLanguage()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              lastTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        if let topConstraint {
            guard topConstraint.update(offset: inset + 12).isSuccess else { return }
        } else {
            fallbackTopConstraint?.constant = inset + 12
        }
        lastTopInset = inset
    }

    private func renderLanguage() {
        let language = PTDashboardConfig.selectedLanguageIdentifier
        guard renderedLanguage != language else { return }
        renderedLanguage = language
        pt_Title = announcement.localizedTitle(languageIdentifier: language)
        textView.text = announcement.localizedBody(languageIdentifier: language)
    }
}
