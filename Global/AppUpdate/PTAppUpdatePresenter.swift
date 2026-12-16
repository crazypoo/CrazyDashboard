//
//  PTAppUpdatePresenter.swift
//  PTSpeed
//
//  Created by 邓杰豪 on 17/9/2026.
//

import UIKit
import ptools

@MainActor
final class PTAppUpdatePresenter {

    static let shared = PTAppUpdatePresenter()

    private weak var activeAlert: UIAlertController?
    private var activeScope: PTSceneContext.Scope?
    private var activePresentationID: UUID?
    private var lastOptionalAction: (buildID: String, date: Date)?

    private init() {}

    // MARK: - Public

    func present(_ result: PTAppUpdateResult, in scene: UIWindowScene) {
        guard scene.activationState == .foregroundActive else { return }
        if let alert = activeAlert,
           alert.presentingViewController != nil || alert.viewIfLoaded?.window != nil { return }
        activeAlert = nil
        activeScope = nil
        activePresentationID = nil

        let manifest: PTAppUpdateManifest
        let required: Bool
        switch result {
        case .latest, .unavailable: return
        case .optional(let value): manifest = value; required = false
        case .required(let value): manifest = value; required = true
        }

        if !required, let lastOptionalAction, lastOptionalAction.buildID == manifest.latest.buildId {
            let elapsed = Date().timeIntervalSince(lastOptionalAction.date)
            if elapsed >= 0, elapsed < 30 * 60 { return }
        }

        guard let scope = PTSceneContext.scope(for: scene),
              let controller = PTSceneContext.currentViewController(in: scene),
              controller.viewIfLoaded?.window?.windowScene === scene,
              !(controller is UIAlertController),
              controller.presentedViewController == nil,
              !controller.isBeingDismissed, !controller.isBeingPresented else { return }
        let presentationID = UUID()
        let alert = makeAlert(
            title: updateTitle(required: required),
            message: updateMessage(manifest: manifest, required: required),
            required: required, manifest: manifest,
            scope: scope, presentationID: presentationID
        )
        activeAlert = alert
        activeScope = scope
        activePresentationID = presentationID
        controller.present(alert, animated: true)
    }

    func sceneDidDisconnect(_ scene: UIWindowScene) {
        // The session identifier survives UIKit detaching all windows.
        guard activeScope?.persistentIdentifier == scene.session.persistentIdentifier else { return }
        let alert = activeAlert
        clearPresentation()
        alert?.dismiss(animated: false)
    }

    private func clearPresentation() {
        activeAlert = nil
        activeScope = nil
        activePresentationID = nil
    }

    private func consumeAction(scope: PTSceneContext.Scope, presentationID: UUID) -> Bool {
        guard activeScope == scope, activePresentationID == presentationID else { return false }
        let scene = PTSceneContext.connectedWindowScenes().first {
            $0.session.persistentIdentifier == scope.persistentIdentifier
        }
        let isActive = scene?.activationState == .foregroundActive
        clearPresentation()
        return isActive
    }

    // MARK: - Alert

    private func makeAlert(
        title: String,
        message: String,
        required: Bool,
        manifest: PTAppUpdateManifest,
        scope: PTSceneContext.Scope,
        presentationID: UUID
    ) -> UIAlertController {

        let alert = UIAlertController(
            title: title,
            message: message,
            preferredStyle: .alert
        )

        if !required {

            let later = UIAlertAction(
                title: "稍后",
                style: .cancel
            ) { [weak self] _ in

                guard let self, self.consumeAction(scope: scope, presentationID: presentationID) else { return }
                self.lastOptionalAction = (manifest.latest.buildId, Date())
            }

            alert.addAction(later)
        }

        let update = UIAlertAction(
            title: "前往 TestFlight",
            style: .default
        ) { [weak self] _ in

            guard let self, self.consumeAction(scope: scope, presentationID: presentationID) else { return }

            if !required { self.lastOptionalAction = (manifest.latest.buildId, Date()) }

            self.openTestFlight(
                manifest
            )
        }

        alert.addAction(update)

        alert.preferredAction = update

        return alert
    }

    // MARK: - TestFlight

    private func openTestFlight(
        _ manifest: PTAppUpdateManifest
    ) {
        guard
            let value = manifest.testFlight.url,
            !value.isEmpty,
            let url = URL(string: value)
        else {
            return
        }

        UIApplication.shared.open(
            url,
            options: [:]
        )
    }

    // MARK: - Content

    private func updateTitle(
        required: Bool
    ) -> String {
        required
            ? "需要更新 CrazyDashboard"
            : "发现新版本"
    }

    private func updateMessage(
        manifest: PTAppUpdateManifest,
        required: Bool
    ) -> String {

        var values = [String]()

        let current = PTAppVersion.current

        values.append(
            "当前版本：\(current.version) (\(current.build))"
        )

        values.append(
            "最新版本：\(manifest.latest.version) (\(manifest.latest.build))"
        )

        if required,
           let minimum = manifest.policy.minimumSupported {

            values.append(
                "最低支持：\(minimum.version) (\(minimum.build))"
            )
        }

        if let notes = preferredReleaseNotes(
            from: manifest
        ) {
            values.append("")
            values.append("更新内容")
            values.append(notes)
        }

        if required {
            values.append("")
            values.append(
                "当前版本已停止支持，请更新后继续使用。"
            )
        }

        return values.joined(
            separator: "\n"
        )
    }

    // MARK: - Release Notes

    private func preferredReleaseNotes(
        from manifest: PTAppUpdateManifest
    ) -> String? {

        guard !manifest.releaseNotes.isEmpty else {
            return nil
        }

        let preferredLanguages =
            Locale.preferredLanguages

        for language in preferredLanguages {

            if let exact =
                manifest.releaseNotes[language],
               !exact.isEmpty {

                return normalizeReleaseNotes(
                    exact
                )
            }

            let languageCode =
                language
                .split(separator: "-")
                .first
                .map(String.init)

            guard let languageCode else {
                continue
            }

            if let match = manifest.releaseNotes.first(
                where: {
                    $0.key.hasPrefix(languageCode)
                        && !$0.value.isEmpty
                }
            ) {
                return normalizeReleaseNotes(
                    match.value
                )
            }
        }

        if let english =
            manifest.releaseNotes["en-US"]
            ?? manifest.releaseNotes["en"] {

            return normalizeReleaseNotes(
                english
            )
        }

        if let first =
            manifest.releaseNotes.values.first {

            return normalizeReleaseNotes(
                first
            )
        }

        return nil
    }

    private func normalizeReleaseNotes(
        _ value: String
    ) -> String {

        let text = value.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !text.isEmpty else {
            return text
        }

        // TestFlight What's New 如果本身已经分行，
        // 保持原格式。
        return text
    }

}
