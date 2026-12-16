//
//  PTAnnouncementDetailViewController.swift
//  CrazyDashboard
//

import UIKit
import PooTools
import SnapKit

@MainActor
final class PTAnnouncementDetailViewController: PTMotoBaseViewController {
    private let announcement: PTAnnouncement
    private let textView = UITextView()
    private var topConstraint: Constraint?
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
        textView.snp.makeConstraints { make in
            topConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total + 12).constraint
            make.left.right.equalToSuperview().inset(16)
            make.bottom.equalTo(view.safeAreaLayoutGuide)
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
        lastTopInset = inset
        topConstraint?.update(inset: inset + 12)
    }

    private func renderLanguage() {
        let language = PTDashboardConfig.selectedLanguageIdentifier
        guard renderedLanguage != language else { return }
        renderedLanguage = language
        pt_Title = announcement.localizedTitle(languageIdentifier: language)
        textView.text = announcement.localizedBody(languageIdentifier: language)
    }
}
