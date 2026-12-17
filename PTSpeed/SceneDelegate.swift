//
//  SceneDelegate.swift
//  PTSpeed
//
//  Created by 邓杰豪 on 8/6/2026.
//

import UIKit
import PooTools
import PToolsLogging
import CoreSpotlight
import SnapKit

@MainActor
class SceneDelegate: PTWindowSceneDelegate {
    private var foregroundPresentationGeneration: UInt64 = 0
    private var foregroundUpdateTask: Task<Void, Never>?
    private var weatherAttachmentTask: Task<Void, Never>?
    private var attachedWeatherOverlay: PTWeatherOverlayView?
    private var weatherDecorationKey: String?
    
    lazy var snifferOverlay: PTECUSnifferOverlay = {
        let view = PTECUSnifferOverlay(frame: AppWindows?.bounds ?? .zero)
        return view
    }()
    
    lazy var weatherOverlay:PTWeatherOverlayView = {
        let view = PTWeatherOverlayView(frame: .zero)
        return view
    }()

    // EN: Queue cold-start routes until this application scene is active and owns the UI.
    // ES: Encola las rutas de arranque en frío hasta que esta escena esté activa y sea dueña de la UI.
    // 中文：将冷启动路由排队，直到当前应用场景激活并真正拥有 UI。
    private var pendingExternalURLs: [URL] = []
    private var queuedExternalURLKeys = Set<String>()
    private var pendingSpotlightIdentifiers: [String] = []
    private var queuedSpotlightIdentifiers = Set<String>()
    
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // Use this method to optionally configure and attach the UIWindow `window` to the provided UIWindowScene `scene`.
        // If using a storyboard, the `window` property will automatically be initialized and attached to the scene.
        // This delegate does not imply the connecting scene or session are new (see `application:configurationForConnectingSceneSession` instead).
        guard let scene = (scene as? UIWindowScene) else { return }

        // EN: A new scene never restores the developer console or its high-risk permission from stale process state.
        // ES: Una escena nueva nunca restaura la consola de desarrollador ni su permiso de riesgo desde un estado obsoleto.
        // 中文：新场景绝不从过期进程状态恢复开发者控制台或高风险权限。
        PTMotoUserDefaultStruct.BleTestDataGet = false
        if PTDeveloperSafetyGate.shared.isEnabled {
            PTDeveloperSafetyGate.shared.disable(reason: .lifecycleReset)
        }
        self.makeKeyAndVisible(in: scene, viewController: PTMotoBaseTabbarController(), tint: .white)
        PTLaunchAnimationPresenter.present(in: scene)
        connectionOptions.urlContexts.forEach { enqueueExternalURL($0.url) }
        connectionOptions.userActivities.forEach { enqueueSpotlightIdentifier(from: $0) }
        
        scheduleWeatherAttachment(in: scene)
        
        PTMusicModuleBootstrap.start()

        Task {
            guard CDCapabilityPolicy.isAvailable(.cloudKit) else { return }
            do {
                let configuration =
                    try PTTelemetryConfiguration(
                        cloudKitContainerIdentifier:
                            "iCloud.com.cxl.xp400.telemetry",
                        serverPublicKeyBase64:
                            "k6jSFSpg1rn3aPM6YdO/cfpLgnO6OiGFES3z5S/hgD4="
                    )

                let manager =
                    PTTelemetryResearchManager.shared

                await manager.configure(
                    configuration
                )

                // App 启动时顺手重试之前断网留下的加密队列。
                await manager.flushPendingUploads()

            } catch {
                PTNSLogConsole(
                    "Telemetry configure error:",
                    error
                )
            }
        }
        
        // Preserve app-level CloudKit/APNs reconciliation, once per process;
        // never request visible notification permission at launch.
        PTFeedbackBootstrap.start()
    }

    // The ordinary decoration belongs to the scene that created it. No
    // global window fallback after a scene has disconnected.
    private func scheduleWeatherAttachment(in scene: UIWindowScene) {
        weatherAttachmentTask?.cancel()
        weatherAttachmentTask = nil
        // The initial call is made after makeKeyAndVisible in willConnect.
        // Attach immediately if the scene already owns a window; only retry
        // if UIKit has not established that window yet.
        if attachWeatherOverlay(in: scene) { return }
        weatherAttachmentTask = PTMainActorBridge.after(0.5) { [weak self, weak scene] in
            guard let self, let scene else { return }
            self.weatherAttachmentTask = nil
            guard scene.activationState != .unattached else { return }
            _ = self.attachWeatherOverlay(in: scene)
        }
    }

    @discardableResult
    private func attachWeatherOverlay(in scene: UIWindowScene) -> Bool {
        guard scene.delegate === self, scene.session.role == .windowApplication,
              scene.activationState != .background,
              let window = PTSceneContext.activeWindow(in: scene), window.windowScene === scene else { return false }
        let overlay = weatherOverlay
        if overlay.superview !== window {
            suspendWeatherDecoration()
            overlay.snp.removeConstraints()
            overlay.removeFromSuperview()
            overlay.frame = window.bounds
            window.addSubview(overlay)
            overlay.snp.makeConstraints { $0.edges.equalTo(window) }
        }
        attachedWeatherOverlay = overlay
        PTLaunchAnimationPresenter.bringToFrontIfVisible(in: scene)
        PTWeatherManager.shared.renderLatestDecoration(in: scene)
        return true
    }

    // Dashboard rotation is an ordinary presentation operation. Never
    // create constraints against an unattached overlay or a different scene.
    func updateWeatherOverlayLayout(in scene: UIWindowScene) {
        guard scene.delegate === self, scene.activationState != .background,
              let overlay = attachedWeatherOverlay, let host = overlay.superview as? UIWindow,
              host.windowScene === scene else { return }
        host.setNeedsLayout()
        overlay.setNeedsLayout()
    }

    func applyWeatherDecoration(key: String, in scene: UIWindowScene,
                                render: (PTWeatherOverlayView) -> Void) {
        guard scene.delegate === self, scene.activationState == .foregroundActive,
              let overlay = attachedWeatherOverlay, overlay.window?.windowScene === scene,
              weatherDecorationKey != key else { return }
        weatherDecorationKey = key
        render(overlay)
    }

    private func suspendWeatherDecoration() {
        attachedWeatherOverlay?.stopWeather()
        weatherDecorationKey = nil
    }

    // EN: Lazily attach the developer surface so launch never starts its timer or obscures normal controls.
    // ES: Adjunta la superficie de desarrollador bajo demanda para que el arranque no inicie su temporizador ni tape los controles.
    // 中文：按需挂载开发者层，避免启动时开启定时器或遮挡普通操作。
    func showDeveloperSniffer() {
        let overlay = snifferOverlay
        overlay.frame = AppWindows?.bounds ?? overlay.frame
        if overlay.superview == nil {
            AppWindows?.addSubview(overlay)
        }
        overlay.showSniffer()
        if let windowScene = AppWindows?.windowScene {
            PTLaunchAnimationPresenter.bringToFrontIfVisible(in: windowScene)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        foregroundPresentationGeneration &+= 1
        foregroundUpdateTask?.cancel()
        foregroundUpdateTask = nil
        weatherAttachmentTask?.cancel()
        weatherAttachmentTask = nil
        suspendWeatherDecoration()
        attachedWeatherOverlay?.snp.removeConstraints()
        attachedWeatherOverlay?.removeFromSuperview()
        attachedWeatherOverlay = nil
        if let windowScene = scene as? UIWindowScene {
            PTAppUpdatePresenter.shared.sceneDidDisconnect(windowScene)
        }
        PTPitWallManager.shared.setSceneActive(false, sceneID: scene.session.persistentIdentifier)
        // Called as the scene is being released by the system.
        // This occurs shortly after the scene enters the background, or when its session is discarded.
        // Release any resources associated with this scene that can be re-created the next time the scene connects.
        // The scene may re-connect later, as its session was not necessarily discarded (see `application:didDiscardSceneSessions` instead).
        if let windowScene = scene as? UIWindowScene {
            PTLaunchAnimationPresenter.dismiss(in: windowScene)
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // Called when the scene has moved from an inactive state to an active state.
        // Use this method to restart any tasks that were paused (or not yet started) when the scene was inactive.
        guard let windowScene = scene as? UIWindowScene else { return }
        drainPendingExternalURLs(in: windowScene)
        drainPendingSpotlightIdentifiers(in: windowScene)
        drainPendingSystemRoute(in: windowScene)
        if attachedWeatherOverlay?.window !== PTSceneContext.activeWindow(in: windowScene) || attachedWeatherOverlay == nil {
            scheduleWeatherAttachment(in: windowScene)
        } else {
            PTWeatherManager.shared.renderLatestDecoration(in: windowScene)
        }
        (UIApplication.shared.delegate as? AppDelegate)?.ordinaryNotificationSceneDidActivate()

        // EN: Start the opt-in Pit Wall only while the iPhone scene is visibly active.
        // ES: Inicia el Pit Wall opcional solo mientras la escena del iPhone está activa y visible.
        // 中文：仅在 iPhone 场景处于前台活跃状态时启动可选的 Pit Wall。
        PTPitWallManager.shared.setSceneActive(true, sceneID: scene.session.persistentIdentifier)
        
        foregroundPresentationGeneration &+= 1
        let generation = foregroundPresentationGeneration
        foregroundUpdateTask?.cancel()
        foregroundUpdateTask = Task { @MainActor [weak self, weak windowScene] in
            let metrics = PTOrdinaryPerformanceMetrics.shared
            let token = metrics.begin(.updateManifest)
            let result = await PTAppUpdateManager.shared.checkIfNeeded()
            metrics.end(token)
            guard !Task.isCancelled, let self, let windowScene,
                  self.foregroundPresentationGeneration == generation,
                  windowScene.activationState == .foregroundActive else { return }
            self.foregroundUpdateTask = nil
            PTAppUpdatePresenter.shared.present(result, in: windowScene)
        }
        
        // Push may be coalesced by the system, so every foreground activation
        // performs a cheap source-of-truth status reconciliation.
        Task { @MainActor in
            await PTFeedbackPushManager.shared.refreshOnForeground()
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        suspendWeatherDecoration()
        foregroundPresentationGeneration &+= 1
        foregroundUpdateTask?.cancel()
        foregroundUpdateTask = nil
        weatherAttachmentTask?.cancel()
        weatherAttachmentTask = nil
        // Called when the scene will move from an active state to an inactive state.
        // This may occur due to temporary interruptions (ex. an incoming phone call).
        if let windowScene = scene as? UIWindowScene {
            PTLaunchAnimationPresenter.dismiss(in: windowScene)
        }

        // EN: Stop the local server before the app is backgrounded; no background LAN endpoint is kept alive.
        // ES: Detiene el servidor local antes de pasar a segundo plano; no se mantiene un punto LAN en background.
        // 中文：进入后台前停止本地服务，不保留后台局域网入口。
        PTPitWallManager.shared.setSceneActive(false, sceneID: scene.session.persistentIdentifier)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        // Called as the scene transitions from the background to the foreground.
        // Use this method to undo the changes made on entering the background.
        PTLogger.debug("scene.foreground.enter", category: .general)
        PTDashboardConfig.shared.appInBackground = false

        // EN: Reconcile requested peripheral advertising after the scene returns; the operation is idempotent.
        // ES: Reconcilia la publicidad solicitada al volver la escena; la operación es idempotente.
        // 中文：场景回到前台后校正用户请求的外设广播，重复执行不会重复添加服务或广播。
        PTBluetoothServerManager.shared.reconcilePeripheralLifecycle()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        // Called as the scene transitions from the foreground to the background.
        // Use this method to save data, release shared resources, and store enough scene-specific state information
        // to restore the scene back to its current state.
        PTLogger.debug("scene.background.enter", category: .general)
        PTDashboardConfig.shared.appInBackground = true
        NotificationCenter.default.post(name: PTAppEnterBackgroundNotification, object: nil)

        // EN: Keep an active peripheral session alive in the declared Bluetooth background mode.
        // ES: Mantén activa una sesión periférica en el modo Bluetooth de background declarado.
        // 中文：依靠工程声明的蓝牙后台模式保持已请求的外设会话，不因界面进入后台主动停止广播。
        PTBluetoothServerManager.shared.reconcilePeripheralLifecycle()
    }
        
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let windowScene = scene as? UIWindowScene else { return }

        for context in URLContexts {
            if windowScene.activationState == .foregroundActive {
                routeExternalURL(context.url, in: windowScene)
            } else {
                enqueueExternalURL(context.url)
            }
        }
    }

    // EN: Spotlight launches are queued just like URL routes so cold starts cannot lose the selected record.
    // ES: Los lanzamientos desde Spotlight se encolan igual que las rutas URL para no perder el registro seleccionado.
    // 中文：Spotlight 启动与 URL 路由使用同样的队列，避免冷启动丢失选中的记录。
    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        guard let windowScene = scene as? UIWindowScene,
              let identifier = spotlightIdentifier(from: userActivity) else { return }
        if windowScene.activationState == .foregroundActive {
            routeSpotlightIdentifier(identifier, in: windowScene)
        } else {
            enqueueSpotlightIdentifier(identifier)
        }
    }

    // EN: Keep URL delivery scene-aware and avoid losing a route during a cold launch.
    // ES: Mantén la entrega de URL consciente de la escena y evita perder rutas durante un arranque en frío.
    // 中文：让 URL 投递绑定到具体场景，避免冷启动时丢失路由。
    private func enqueueExternalURL(_ url: URL) {
        let key = url.absoluteString
        guard queuedExternalURLKeys.insert(key).inserted else { return }
        pendingExternalURLs.append(url)
    }

    private func drainPendingExternalURLs(in scene: UIWindowScene) {
        guard scene.activationState == .foregroundActive,
              !pendingExternalURLs.isEmpty else { return }

        // EN: Loading the root view here makes the custom tab selection and navigation observers ready.
        // ES: Cargar aquí la vista raíz deja listos la pestaña personalizada y sus observadores de navegación.
        // 中文：在此加载根视图，确保自定义 Tab 选择和导航观察者已准备好。
        PTSceneContext.rootViewController(in: scene)?.loadViewIfNeeded()
        let urls = pendingExternalURLs
        pendingExternalURLs.removeAll()
        queuedExternalURLKeys.removeAll()

        for url in urls {
            routeExternalURL(url, in: scene)
        }
    }

    private func enqueueSpotlightIdentifier(from userActivity: NSUserActivity) {
        guard let identifier = spotlightIdentifier(from: userActivity) else { return }
        enqueueSpotlightIdentifier(identifier)
    }

    private func spotlightIdentifier(from userActivity: NSUserActivity) -> String? {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              !identifier.isEmpty else {
            return nil
        }
        return identifier
    }

    private func enqueueSpotlightIdentifier(_ identifier: String) {
        guard PTMotoSpotlightIdentifier.destination(for: identifier) != nil,
              queuedSpotlightIdentifiers.insert(identifier).inserted else { return }
        pendingSpotlightIdentifiers.append(identifier)
    }

    private func drainPendingSpotlightIdentifiers(in scene: UIWindowScene) {
        guard scene.activationState == .foregroundActive,
              !pendingSpotlightIdentifiers.isEmpty else { return }

        PTSceneContext.rootViewController(in: scene)?.loadViewIfNeeded()
        let identifiers = pendingSpotlightIdentifiers
        pendingSpotlightIdentifiers.removeAll()
        queuedSpotlightIdentifiers.removeAll()
        for identifier in identifiers {
            routeSpotlightIdentifier(identifier, in: scene)
        }
    }

    private func routeSpotlightIdentifier(_ identifier: String, in scene: UIWindowScene) {
        guard let destination = PTMotoSpotlightIdentifier.destination(for: identifier) else { return }
        let action: PTExternalAction
        switch destination {
        case .vehicle(let id): action = .openGarage(vehicleID: id)
        case .roadbook: action = .openRoadbooks
        case .ride(let id): action = .openRideHistory(id: id)
        }
        guard let request = PTRoutingManager.uiRequest(for: action, source: .spotlight) else { return }
        _ = PTRoutingManager.shared.executeUIRoute(request, in: scene)
    }

    private func routeExternalURL(_ url: URL, in scene: UIWindowScene) {
        let handled = PTRoutingManager.shared.handle(url: url, in: scene)
        if handled {
            PTLogger.debug("scene.external_url.handled", category: .general)
        } else {
            PTLogger.warning("scene.external_url.not_handled", category: .general)
        }
    }

    // EN: Consume one system-control destination only after the scene owns a ready root UI.
    // ES: Consume un destino de control del sistema solo cuando la escena ya tiene una UI raíz lista.
    // 中文：仅在场景拥有已准备好的根界面后，消费一次系统控件目标。
    private func drainPendingSystemRoute(in scene: UIWindowScene) {
        guard #available(iOS 18.0, *),
              let destination = PTMotoSystemRouteRequest.consume() else { return }

        PTSceneContext.rootViewController(in: scene)?.loadViewIfNeeded()
        let action: PTExternalAction
        switch destination {
        case .hud:
            action = .openHUD
        case .readiness:
            action = .openSafety
        case .parking:
            action = .openGarage(vehicleID: nil)
        case .alarms:
            action = .openAlarmCenter(id: nil)
        }

        guard let request = PTRoutingManager.uiRequest(for: action, source: .appIntent) else { return }
        let result = PTRoutingManager.shared.executeUIRoute(request, in: scene)
        if result.succeeded {
            PTLogger.debug("scene.intent.ui_route.handled", category: .general)
        } else {
            PTLogger.warning("scene.intent.ui_route.not_handled", category: .general)
        }
    }
}
