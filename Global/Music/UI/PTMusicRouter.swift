//
//  PTMusicRouter.swift
//  CrazyDashboard
//

import UIKit

@MainActor
public enum PTMusicRouter {

    public static func openPlayer(
        from presenter: UIViewController,
        animated: Bool = true
    ) {
        push(
            PTMusicViewController(),
            from: presenter,
            animated: animated
        )
    }

    public static func openSearch(
        from presenter: UIViewController,
        animated: Bool = true
    ) {
        push(
            PTMusicSearchViewController(),
            from: presenter,
            animated: animated
        )
    }

    public static func openLibrary(
        from presenter: UIViewController,
        animated: Bool = true
    ) {
        push(
            PTMusicLibraryViewController(),
            from: presenter,
            animated: animated
        )
    }

    private static func push(
        _ viewController: UIViewController,
        from presenter: UIViewController,
        animated: Bool
    ) {
        // Resolve only inside the supplied presenter's own active scene.
        // Do not borrow the global key window or push under an existing modal.
        guard let scene = presenter.viewIfLoaded?.window?.windowScene,
              scene.activationState == .foregroundActive,
              let host = visibleHost(from: presenter),
              host.viewIfLoaded?.window?.windowScene === scene,
              !host.isBeingDismissed, !host.isMovingFromParent,
              host.presentedViewController == nil else { return }

        if let navigationController = host.navigationController {
            guard navigationController.topViewController === host,
                  navigationController.transitionCoordinator == nil else { return }
            navigationController.pushViewController(viewController, animated: animated)
            return
        }

        let navigationController = UINavigationController(rootViewController: viewController)
        navigationController.modalPresentationStyle = .fullScreen
        host.present(navigationController, animated: animated)
    }

    private static func visibleHost(from controller: UIViewController) -> UIViewController? {
        // An alert or unrelated modal is not a music navigation host.
        guard !(controller is UIAlertController),
              !controller.isBeingDismissed, !controller.isMovingFromParent else { return nil }
        if let navigation = controller.navigationController,
           navigation.topViewController !== controller { return nil }
        // A stale leaf may not redirect into a different page's navigation stack.
        if let presented = controller.presentedViewController {
            guard !presented.isBeingDismissed, !presented.isBeingPresented else { return nil }
            return visibleHost(from: presented)
        }
        if let navigation = controller as? UINavigationController {
            return navigation.visibleViewController.flatMap { visibleHost(from: $0) }
        }
        if let tab = controller as? UITabBarController {
            return tab.selectedViewController.flatMap { visibleHost(from: $0) }
        }
        if let navigation = controller.navigationController,
           navigation.topViewController !== controller { return nil }
        return controller
    }
}
