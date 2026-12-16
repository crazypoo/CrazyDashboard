//
//  PTFeedbackComposeViewController.swift
//  CrazyDashboard
//
//  Build74: optional privacy-sanitized screenshot attachments.
//

import PhotosUI
import UniformTypeIdentifiers
import UIKit
import PooTools
import SnapKit

@MainActor
final class PTFeedbackComposeViewController: PTMotoBaseViewController {

    private var draft = PTFeedbackDraft()
    private let draftOwnerID = UUID()
    private var isSubmitting = false
    private var didSubmit = false
    private var pendingSuccessMessage: String?
    private var pendingFailureMessage: String?
    private var navigationTopConstraint: Constraint?
    private var lastNavigationTopInset: CGFloat?
    private weak var activeScreenshotPicker: PHPickerViewController?
    private var acceptsAttachmentResults = true
    private var draftSaveTask: Task<Void, Never>?
    private var attachmentDrafts: [PTFeedbackAttachmentDraft] = []
    private var attachmentTask: Task<Void, Never>?
    private var attachmentGeneration: UInt64 = 0
    private var draftLoadTask: Task<Void, Never>?
    private var hasEditedDraft = false
    private var didResolveInitialDraft = false
    private var isLoadingAttachments = false

    private lazy var scrollView: UIScrollView = {
        let view = UIScrollView()
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        return view
    }()

    private lazy var contentView = UIView()

    private lazy var categoryButton: UIButton = makePickerButton()
    private lazy var moduleButton: UIButton = makePickerButton()

    private lazy var titleField: UITextField = {
        let view = UITextField()
        view.placeholder = PTFeedbackPresentation.text(
            "feedback_title_placeholder",
            fallback: "简要描述问题"
        )
        view.accessibilityLabel = view.placeholder
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .secondarySystemBackground
        view.textColor = .label
        view.clearButtonMode = .whileEditing
        view.returnKeyType = .next
        view.addTarget(self, action: #selector(markDraftEdited), for: .editingChanged)
        view.layer.cornerRadius = 10
        view.leftView = UIView(frame: .init(x: 0, y: 0, width: 12, height: 1))
        view.leftViewMode = .always
        return view
    }()

    private lazy var bodyTextView: UITextView = {
        let view = UITextView()
        view.backgroundColor = .secondarySystemBackground
        view.textColor = .label
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.accessibilityLabel = PTFeedbackPresentation.text("feedback_compose_title", fallback: "提交反馈")
        view.layer.cornerRadius = 10
        view.textContainerInset = .init(top: 12, left: 8, bottom: 12, right: 8)
        view.delegate = self
        return view
    }()

    private lazy var diagnosticsLabel = makeSwitchTitle(
        PTFeedbackPresentation.text(
            "feedback_include_diagnostics",
            fallback: "附带匿名诊断摘要"
        )
    )

    private lazy var diagnosticsSwitch: UISwitch = {
        let view = UISwitch()
        view.isOn = true
        view.accessibilityLabel = diagnosticsLabel.text
        view.onTintColor = PTDashboardConfig.shared.appMainColor
        view.addTarget(self, action: #selector(markDraftEdited), for: .valueChanged)
        return view
    }()

    private lazy var telemetryLabel = makeSwitchTitle(
        PTFeedbackPresentation.text(
            "feedback_link_telemetry",
            fallback: "关联当前 Telemetry Session"
        )
    )

    private lazy var telemetrySwitch: UISwitch = {
        let view = UISwitch()
        view.isOn = false
        view.isEnabled = false
        view.accessibilityLabel = telemetryLabel.text
        view.onTintColor = PTDashboardConfig.shared.appMainColor
        view.addTarget(self, action: #selector(markDraftEdited), for: .valueChanged)
        return view
    }()

    private lazy var attachmentButton: PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.setTitleColor(.label, for: .normal)
        view.viewCorner(radius: 10)
        view.addActionHandlers { [weak self] _ in
            self?.presentScreenshotPicker()
        }
        return view
    }()

    private lazy var attachmentLabel: UILabel = {
        let view = UILabel()
        view.numberOfLines = 0
        view.font = .preferredFont(forTextStyle: .footnote)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .secondaryLabel
        return view
    }()

    private lazy var privacyLabel: UILabel = {
        let view = UILabel()
        view.numberOfLines = 0
        view.font = .preferredFont(forTextStyle: .footnote)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .secondaryLabel
        view.text = PTFeedbackPresentation.text(
            "feedback_privacy_detail_build74",
            fallback: "反馈正文会先脱敏并加密。可选截图会在设备端重新绘制为 JPEG，移除 EXIF/GPS metadata 后再独立加密上传；最多 3 张，每张不超过 2 MB。Telemetry 关联只引用现有匿名 Session，不会为反馈启动或结束采集。"
        )
        return view
    }()

    private lazy var submitButton: PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.setTitle(
            PTFeedbackPresentation.text("feedback_submit", fallback: "提交反馈"),
            for: .normal
        )
        view.setTitleColor(.white, for: .normal)
        view.setBackgroundColor(
            color: PTDashboardConfig.shared.appMainColor,
            forState: .normal
        )
        view.addActionHandlers { [weak self] _ in
            self?.submit()
        }
        return view
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        PTOrdinaryPageTheme.apply(to: view)
        pt_Title = PTFeedbackPresentation.text(
            "feedback_compose_title",
            fallback: "提交反馈"
        )
        setupUI()
        rebuildMenus()
        refreshAttachmentUI()
        NotificationCenter.default.addObserver(
            self, selector: #selector(sceneDidActivate(_:)),
            name: UIScene.didActivateNotification, object: nil
        )

        loadDraftIfNeeded()
    }

    private func loadDraftIfNeeded() {
        guard !didResolveInitialDraft, draftLoadTask == nil else { return }
        let owner = draftOwnerID
        draftLoadTask = Task { @MainActor [weak self] in
            let saved = await PTFeedbackDraftStore.shared.beginEditing(owner: owner)
            guard !Task.isCancelled, let self else { return }
            if let saved, !self.hasEditedDraft, !self.isSubmitting {
                self.draft = saved
                self.applyDraft()
            }
            self.didResolveInitialDraft = true
            self.refreshAttachmentUI()
            await self.refreshTelemetryAvailability()
            self.draftLoadTask = nil
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PTOrdinaryPageTheme.apply(to: view)
        acceptsAttachmentResults = true
        loadDraftIfNeeded()
        refreshAttachmentUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showPendingResultIfPossible()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              lastNavigationTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastNavigationTopInset = inset
        navigationTopConstraint?.update(inset: inset)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            acceptsAttachmentResults = false
            activeScreenshotPicker = nil
            draftLoadTask?.cancel()
            draftLoadTask = nil
            attachmentTask?.cancel()
            attachmentGeneration &+= 1
            isLoadingAttachments = false
            attachmentTask = nil
        }
        // A presentation transition (including PHPicker) must not replace
        // an existing draft with untouched UI before its initial read completes.
        guard !isSubmitting, !didSubmit, didResolveInitialDraft, hasEditedDraft else { return }
        updateDraftFromUI()
        let snapshot = draft
        let previous = draftSaveTask
        let owner = draftOwnerID
        // Serialize this compose owner's saves so a prior disappearance cannot
        // restore a draft after a subsequent successful submission clears it.
        draftSaveTask = Task {
            await previous?.value
            await PTFeedbackDraftStore.shared.save(snapshot, owner: owner)
        }
    }

    private func setupUI() {
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)

        let diagnosticsRow = makeSwitchRow(label: diagnosticsLabel, control: diagnosticsSwitch)
        let telemetryRow = makeSwitchRow(label: telemetryLabel, control: telemetrySwitch)
        [
            categoryButton,
            moduleButton,
            titleField,
            bodyTextView,
            diagnosticsRow,
            telemetryRow,
            attachmentButton,
            attachmentLabel,
            privacyLabel,
            submitButton
        ].forEach(contentView.addSubview)

        scrollView.snp.makeConstraints { make in
            navigationTopConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
            make.left.right.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide)
        }
        contentView.snp.makeConstraints { make in
            make.edges.equalTo(scrollView.contentLayoutGuide)
            make.width.equalTo(scrollView.frameLayoutGuide)
        }
        categoryButton.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(20)
            make.left.right.equalToSuperview().inset(20)
            make.height.equalTo(44)
        }
        moduleButton.snp.makeConstraints { make in
            make.top.equalTo(categoryButton.snp.bottom).offset(10)
            make.left.right.height.equalTo(categoryButton)
        }
        titleField.snp.makeConstraints { make in
            make.top.equalTo(moduleButton.snp.bottom).offset(16)
            make.left.right.equalTo(categoryButton)
            make.height.equalTo(46)
        }
        bodyTextView.snp.makeConstraints { make in
            make.top.equalTo(titleField.snp.bottom).offset(12)
            make.left.right.equalTo(categoryButton)
            make.height.equalTo(190)
        }
        diagnosticsRow.snp.makeConstraints { make in
            make.top.equalTo(bodyTextView.snp.bottom).offset(18)
            make.left.right.equalTo(categoryButton)
        }
        telemetryRow.snp.makeConstraints { make in
            make.top.equalTo(diagnosticsRow.snp.bottom).offset(14)
            make.left.right.equalTo(categoryButton)
        }
        attachmentButton.snp.makeConstraints { make in
            make.top.equalTo(telemetryRow.snp.bottom).offset(20)
            make.left.right.equalTo(categoryButton)
            make.height.equalTo(44)
        }
        attachmentLabel.snp.makeConstraints { make in
            make.top.equalTo(attachmentButton.snp.bottom).offset(8)
            make.left.right.equalTo(categoryButton)
        }
        privacyLabel.snp.makeConstraints { make in
            make.top.equalTo(attachmentLabel.snp.bottom).offset(16)
            make.left.right.equalTo(categoryButton)
        }
        submitButton.snp.makeConstraints { make in
            make.top.equalTo(privacyLabel.snp.bottom).offset(24)
            make.left.right.equalTo(categoryButton)
            make.height.equalTo(48)
            make.bottom.equalToSuperview().inset(30)
        }

        categoryButton.viewCorner(radius: 10)
        moduleButton.viewCorner(radius: 10)
        submitButton.viewCorner(radius: 10)
    }

    private func makePickerButton() -> UIButton {
        let view = UIButton(type: .system)
        view.contentHorizontalAlignment = .leading
        view.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        view.setTitleColor(.label, for: .normal)
        view.backgroundColor = .secondarySystemBackground
        view.showsMenuAsPrimaryAction = true
        view.contentEdgeInsets = .init(top: 0, left: 12, bottom: 0, right: 12)
        return view
    }

    private func makeSwitchRow(label: UILabel, control: UISwitch) -> UIStackView {
        label.isAccessibilityElement = false
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label, control])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        return row
    }

    private func makeSwitchTitle(_ text: String) -> UILabel {
        let view = UILabel()
        view.numberOfLines = 0
        view.textColor = PTOrdinaryPageTheme.primaryText
        view.font = .preferredFont(forTextStyle: .subheadline)
        view.adjustsFontForContentSizeCategory = true
        view.text = text
        return view
    }

    private func rebuildMenus() {
        categoryButton.setTitle(
            PTFeedbackPresentation.text("feedback_category_prefix", fallback: "类型")
            + ": " + PTFeedbackPresentation.categoryTitle(draft.category),
            for: .normal
        )
        categoryButton.menu = UIMenu(children: PTFeedbackCategory.allCases.map { value in
            UIAction(
                title: PTFeedbackPresentation.categoryTitle(value),
                state: draft.category == value ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                hasEditedDraft = true
                draft.category = value
                rebuildMenus()
            }
        })

        moduleButton.setTitle(
            PTFeedbackPresentation.text("feedback_module_prefix", fallback: "模块")
            + ": " + PTFeedbackPresentation.moduleTitle(draft.module),
            for: .normal
        )
        moduleButton.menu = UIMenu(children: PTFeedbackModule.allCases.map { value in
            UIAction(
                title: PTFeedbackPresentation.moduleTitle(value),
                state: draft.module == value ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                hasEditedDraft = true
                draft.module = value
                rebuildMenus()
            }
        })
    }

    @objc private func markDraftEdited() { hasEditedDraft = true }

    private func applyDraft() {
        titleField.text = draft.title
        bodyTextView.text = draft.body
        diagnosticsSwitch.isOn = draft.includeDiagnostics
        telemetrySwitch.isOn = draft.linkCurrentTelemetrySession
        rebuildMenus()
    }

    private func updateDraftFromUI() {
        draft.title = titleField.text ?? ""
        draft.body = bodyTextView.text ?? ""
        draft.includeDiagnostics = diagnosticsSwitch.isOn
        draft.linkCurrentTelemetrySession = telemetrySwitch.isOn
    }

    private func refreshTelemetryAvailability() async {
        let telemetryLink = await PTFeedbackTelemetryLink.currentLink()
        guard !Task.isCancelled else { return }
        telemetrySwitch.isEnabled = telemetryLink != nil
        if telemetryLink == nil { telemetrySwitch.isOn = false }
    }

    private func refreshAttachmentUI() {
        contentView.isUserInteractionEnabled = didResolveInitialDraft && !isSubmitting && !didSubmit
        attachmentButton.isEnabled = didResolveInitialDraft && !isSubmitting && !didSubmit && !isLoadingAttachments
        submitButton.isEnabled = didResolveInitialDraft && !isSubmitting && !didSubmit && !isLoadingAttachments
        let count = attachmentDrafts.count
        let buttonTitle = count == 0
            ? PTFeedbackPresentation.text("feedback_add_screenshot", fallback: "添加截图（可选）")
            : PTFeedbackPresentation.text("feedback_manage_screenshot", fallback: "重新选择截图") + " (\(count)/3)"
        attachmentButton.setTitle(buttonTitle, for: .normal)
        attachmentLabel.text = count == 0
            ? PTFeedbackPresentation.text(
                "feedback_attachment_hint",
                fallback: "使用系统照片选择器；CrazyDashboard 不需要读取整个照片库。"
            )
            : PTFeedbackPresentation.text(
                "feedback_attachment_ready",
                fallback: "截图已在内存中重新编码并移除 metadata，提交时会独立加密。"
            )
    }

    private func presentScreenshotPicker() {
        guard !isSubmitting, !didSubmit, !isLoadingAttachments, acceptsAttachmentResults,
              canPresentResult, activeScreenshotPicker == nil else { return }
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 3
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        activeScreenshotPicker = picker
        present(picker, animated: true)
    }

    private func submit() {
        guard didResolveInitialDraft, !isSubmitting, !didSubmit, !isLoadingAttachments,
              activeScreenshotPicker == nil, canPresentResult else { return }
        pendingFailureMessage = nil
        // Direct routes and already-open compose pages also respect the
        // persisted purge gate, before building diagnostics or telemetry links.
        if PTLocalAppFlags.feedbackPendingPurge.isEnabled() {
            let language = PTDashboardConfig.selectedLanguageIdentifier
            let message = language.hasPrefix("zh-Hant")
                ? "待傳送的加密回饋尚未確認清除，請返回回饋中心重試清理。"
                : language.hasPrefix("zh")
                    ? "待发送的加密反馈尚未确认清除，请返回反馈中心重试清理。"
                    : language.hasPrefix("es")
                        ? "El borrado de comentarios cifrados pendientes no se ha confirmado. Vuelve al centro de comentarios para reintentar."
                        : "Deletion of pending encrypted feedback is not confirmed. Return to the feedback center to retry."
            showResult(title: PTFeedbackPresentation.text("feedback_submit_failed", fallback: "提交失败"),
                       message: message, popAfterDismiss: false)
            return
        }
        draftLoadTask?.cancel()
        updateDraftFromUI()

        let draftSnapshot = draft
        let context = PTFeedbackContextBuilder.make()
        let diagnostics = draftSnapshot.includeDiagnostics
            ? PTFeedbackDiagnosticsBuilder.make()
            : nil
        let attachments = attachmentDrafts

        isSubmitting = true
        refreshAttachmentUI()
        submitButton.setTitle(
            PTFeedbackPresentation.text("feedback_submitting", fallback: "提交中…"),
            for: .normal
        )

        Task {
            await draftSaveTask?.value
            draftSaveTask = nil
            guard await PTFeedbackDraftStore.shared.prepareSubmission(draftSnapshot, owner: draftOwnerID) else {
                isSubmitting = false
                refreshAttachmentUI()
                submitButton.setTitle(PTFeedbackPresentation.text("feedback_submit", fallback: "提交反馈"), for: .normal)
                pendingFailureMessage = PTFeedbackPresentation.text("feedback_compose_stale_owner", fallback: "另一反馈页面已接管草稿，请返回后重新打开反馈页面。")
                showPendingResultIfPossible()
                return
            }
            let telemetryLink: PTFeedbackTelemetryLinkSnapshot?
            if draftSnapshot.linkCurrentTelemetrySession {
                telemetryLink = await PTFeedbackTelemetryLink.currentLink()
            } else {
                telemetryLink = nil
            }

            do {
                let result = try await PTFeedbackManager.shared.submit(
                    draft: draftSnapshot,
                    context: context,
                    diagnostics: diagnostics,
                    telemetrySessionID: telemetryLink?.sessionID,
                    telemetrySessionOffsetMilliseconds: telemetryLink?.sessionOffsetMilliseconds
                )

                if !attachments.isEmpty {
                    await PTFeedbackAttachmentManager.shared.submit(
                        feedbackID: result.feedbackID,
                        drafts: attachments
                    )
                }

                didSubmit = true
                await draftSaveTask?.value
                draftSaveTask = nil
                await PTFeedbackDraftStore.shared.finishSubmission(owner: draftOwnerID, succeeded: true)
                attachmentDrafts.removeAll()

                let message = result.uploadedImmediately
                    ? PTFeedbackPresentation.text(
                        "feedback_submitted_cloud_build74",
                        fallback: attachments.isEmpty
                            ? "反馈已加密并提交到 CloudKit。"
                            : "反馈已提交；截图附件已独立加密并进入上传队列。"
                    )
                    : PTFeedbackPresentation.text(
                        "feedback_submitted_queued",
                        fallback: "反馈已安全保存在本地队列，网络或 iCloud 恢复后会重试。"
                    )

                pendingFailureMessage = nil
                pendingSuccessMessage = message
                showPendingResultIfPossible()
            } catch {
                await PTFeedbackDraftStore.shared.finishSubmission(owner: draftOwnerID, succeeded: false)
                pendingFailureMessage = error.localizedDescription
                showPendingResultIfPossible()
            }

            isSubmitting = false
            refreshAttachmentUI()
            submitButton.setTitle(
                PTFeedbackPresentation.text("feedback_submit", fallback: "提交反馈"),
                for: .normal
            )
        }
    }

    private var canPresentResult: Bool {
        guard let window = viewIfLoaded?.window,
              window.windowScene?.activationState == .foregroundActive,
              presentedViewController == nil else { return false }
        return navigationController?.topViewController === self || navigationController == nil
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard let scene = notification.object as? UIScene,
              viewIfLoaded?.window?.windowScene === scene else { return }
        showPendingResultIfPossible()
    }

    private func showPendingResultIfPossible() {
        guard canPresentResult else { return }
        if let message = pendingSuccessMessage {
            pendingSuccessMessage = nil
            showResult(
                title: PTFeedbackPresentation.text("feedback_submit_success", fallback: "已收到"),
                message: message,
                popAfterDismiss: true
            )
        } else if let message = pendingFailureMessage {
            pendingFailureMessage = nil
            showResult(
                title: PTFeedbackPresentation.text("feedback_submit_failed", fallback: "提交失败"),
                message: message,
                popAfterDismiss: false
            )
        }
    }

    private func showResult(title: String, message: String, popAfterDismiss: Bool) {
        guard canPresentResult else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(
            title: PTFeedbackPresentation.text("button_confirm", fallback: "确定"),
            style: .default
        ) { [weak self] _ in
            guard popAfterDismiss, let self, let navigationController = self.navigationController,
                  navigationController.topViewController === self else { return }
            navigationController.popViewController(animated: true)
        })
        present(alert, animated: true)
    }
}

extension PTFeedbackComposeViewController: PHPickerViewControllerDelegate {
    nonisolated func picker(
        _ picker: PHPickerViewController,
        didFinishPicking results: [PHPickerResult]
    ) {
        Task { @MainActor [weak self] in
            guard let self, self.activeScreenshotPicker === picker else { return }
            self.activeScreenshotPicker = nil
            picker.dismiss(animated: true)
            guard self.acceptsAttachmentResults, !self.isSubmitting, !self.didSubmit,
                  !results.isEmpty else { return }
            self.attachmentTask?.cancel()
            self.attachmentGeneration &+= 1
            let generation = self.attachmentGeneration
            self.isLoadingAttachments = true
            self.refreshAttachmentUI()
            self.attachmentTask = Task { @MainActor [weak self] in
                var sanitized: [PTFeedbackAttachmentDraft] = []
                for result in results.prefix(3) {
                    guard !Task.isCancelled else { return }
                    do {
                        let draft = try await Self.loadScreenshot(from: result.itemProvider)
                        guard !Task.isCancelled, let self, self.attachmentGeneration == generation else { return }
                        sanitized.append(draft)
                    } catch { continue }
                }
                guard !Task.isCancelled, let self, self.attachmentGeneration == generation else { return }
                // Preserve the previous selection on cancellation or total failure.
                if !sanitized.isEmpty { self.attachmentDrafts = sanitized }
                self.isLoadingAttachments = false
                self.attachmentTask = nil
                self.refreshAttachmentUI()
            }
        }
    }

    private static func loadScreenshot(from provider: NSItemProvider) async throws -> PTFeedbackAttachmentDraft {
        try Task.checkCancellation()
        if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
            // The provider's temporary URL is valid only during this callback.
            // Return only sanitized JPEG bytes, never copy the source file.
            let transfer = PTSelectedImageTransfer<PTFeedbackAttachmentDraft>()
            return try await transfer.load { finish in
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    do {
                        if let error { throw error }
                        guard let url else { throw PTFeedbackError.storageFailure("无法读取所选截图") }
                        finish(.success(try PTFeedbackAttachmentBuilder.sanitizedJPEG(fromFile: url)))
                    } catch { finish(.failure(error)) }
                }
            }
        }
        // Object-only providers retain the UIKit sanitizer for orientation
        // compatibility, but share the same cancellable Progress and one-shot
        // continuation. Only the sanitized draft leaves the UI owner.
        let transfer = PTSelectedImageTransfer<PTFeedbackAttachmentDraft>()
        return try await transfer.load { finish in
            provider.loadObject(ofClass: UIImage.self) { [weak transfer] object, error in
                if let error {
                    finish(.failure(error))
                    return
                }
                guard let image = object as? UIImage else {
                    finish(.failure(PTFeedbackError.storageFailure("无法读取所选截图")))
                    return
                }
                Task { @MainActor in
                    guard transfer?.isPending == true else { return }
                    do {
                        finish(.success(try PTFeedbackAttachmentBuilder.sanitizedJPEG(from: image)))
                    } catch {
                        finish(.failure(error))
                    }
                }
            }
        }
    }
}


extension PTFeedbackComposeViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        markDraftEdited()
    }
}
