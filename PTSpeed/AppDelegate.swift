//
//  AppDelegate.swift
//  PTSpeed
//
//  Created by 邓杰豪 on 8/6/2026.
//

import UIKit
import UserNotifications
import AMapFoundationKit
import AMapNaviKit
import IQKeyboardToolbarManager
import IQKeyboardManagerSwift
import PooTools
import IQKeyboardToolbar
import Bugly
import QWeatherSDK
import TipKit
import PToolsLogging

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    private enum OrdinaryNotificationDestination {
        case announcements, feedback
    }
    private var pendingOrdinaryNotification: (destination: OrdinaryNotificationDestination, deadline: TimeInterval)?
    private var ordinaryNotificationTask: Task<Void, Never>?
    private var ordinaryNotificationTaskID: UUID?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let metrics = PTOrdinaryPerformanceMetrics.shared
        let token = metrics.begin(.startup)
        defer { metrics.end(token) }
        configureLaunchDiagnostics()
        restoreApplicationLanguage()
        configureMapSDK()
        configureKeyboardAndAppearance()
        configureWeatherService()
        restoreExistingServices()
        scheduleNonVehicleMaintenance()
        return true
    }

    // Ordered startup stages retain the pre-existing vehicle, notification,
    // permission and service restoration sequence. Optional maintenance is
    // still scheduled independently of synchronous launch configuration.
    private func configureLaunchDiagnostics() {
        // Override point for customization after application launch.
        PTDebugFunction.registerDefaultsFromSettingsBundle()
        
        var debugDevice = false
        let buglyConfig = BuglyConfig()
        #if DEBUG
        debugDevice = true
        buglyConfig.debugMode = debugDevice
        #else
        buglyConfig.debugMode = debugDevice
        #endif
        buglyConfig.channel = "iOS"
        buglyConfig.blockMonitorEnable = debugDevice
        buglyConfig.blockMonitorTimeout = 2
        buglyConfig.consolelogEnable = !debugDevice
        buglyConfig.deviceIdentifier = ""
        buglyConfig.unexpectedTerminatingDetectionEnable = !debugDevice
        buglyConfig.viewControllerTrackingEnable = !debugDevice
        Bugly.start(withAppId: "d4ef3cd7ec",
                    developmentDevice: debugDevice,
                    config: buglyConfig)

        // EN: Register aggregate performance diagnostics once without collecting vehicle payloads.
        // ES: Registra una vez el diagnóstico agregado de rendimiento sin recopilar cargas del vehículo.
        // 中文：只注册一次聚合性能诊断，不收集车辆报文内容。
        PTPerformanceMonitor.shared.start()

        // EN: Configure TipKit once so contextual hints can be dismissed and remembered by the system.
        // ES: Configura TipKit una vez para que el sistema pueda recordar las sugerencias descartadas.
        // 中文：只配置一次 TipKit，让系统记录用户已关闭的上下文提示。
        if #available(iOS 17.0, *) {
            do {
                try Tips.configure()
            } catch {
                PTLogger.warning("startup.tipkit.configuration_failed", category: .general)
            }
        }
    }

    private func restoreApplicationLanguage() {
        if PTMotoUserDefaultStruct.appFirst {
            // EN: Match the first supported app language against the system preference, including region variants.
            // ES: Relaciona el primer idioma compatible con la preferencia del sistema, incluidas las variantes regionales.
            // 中文：首次启动时根据系统首选语言匹配 App 支持的语言，并兼容地区变体。
            PTLanguage.share.language = PTLocale.en.rawValue
            let currentPhoneLanguage = Locale.preferredLanguages.first ?? PTLocale.en.rawValue
            let preferredLanguageCode = Locale(identifier: currentPhoneLanguage).language.languageCode?.identifier
            let findModel = PTDashboardConfig.shared.lauguageModels.first { model in
                let modelLanguageCode = Locale(identifier: model.localozableName).language.languageCode?.identifier
                return currentPhoneLanguage.caseInsensitiveCompare(model.localozableName) == .orderedSame
                    || preferredLanguageCode == modelLanguageCode
            }

            if let findModel {
                PTLanguage.share.language = findModel.localozableName
                PTMotoUserDefaultStruct.userSetLanguage = findModel.keyName
            } else {
                PTLanguage.share.language = PTLocale.en.rawValue
                PTMotoUserDefaultStruct.userSetLanguage = PTLocale.en.rawValue
            }
            
            PTMotoUserDefaultStruct.appFirst.toggle()
        }

        // EN: Reapply the app-owned language on every launch so an older Build 48 selection
        // is not overwritten by a stale third-party resolver value.
        // ES: Reaplica el idioma elegido por la app en cada inicio para que una selección de Build 48
        // no sea reemplazada por un valor antiguo del resolvedor externo.
        // 中文：每次启动都重新应用 App 自己保存的语言，避免 Build48 的选择被第三方旧解析值覆盖。
        let requestedLanguage = PTDashboardConfig.selectedLanguageIdentifier
        PTLanguage.share.language = requestedLanguage
        if PTLanguage.share.language != requestedLanguage {
            PTLogger.warning("startup.language.fallback", category: .general)
        }
        if CDCapabilityPolicy.isAvailable(.appGroups),
           CDCapabilityPolicy.isAvailable(.widget),
           let sharedDefaults = PTWidgetDataKeys.sharedDefaults(),
           sharedDefaults.object(forKey: PTWidgetDataKeys.lastUpdateTime) != nil {
            PTWidgetDataManager.shared.updateLanguageIdentifier(requestedLanguage)
        }
    }

    private func configureMapSDK() {
        AMapNaviManagerConfig.shared().updatePrivacyShow(AMapPrivacyShowStatus.didShow, privacyInfo: AMapPrivacyInfoStatus.didContain)
        AMapNaviManagerConfig.shared().updatePrivacyAgree(.didAgree)
        AMapServices.shared().apiKey = "b634e7bfe8637676248d4360bd6ee65c"
        AMapServices.shared().enableHTTPS = true
    }

    private func configureKeyboardAndAppearance() {
        IQKeyboardManager.shared.isEnabled = true
        IQKeyboardToolbarManager.shared.isEnabled = true
        IQKeyboardToolbarManager.shared.toolbarConfiguration.placeholderConfiguration.font = .appfont(size: 14)
        IQKeyboardToolbarManager.shared.toolbarConfiguration.placeholderConfiguration.color = .lightGray
        IQKeyboardToolbarManager.shared.toolbarConfiguration.useTextInputViewTintColor = false
        IQKeyboardToolbarManager.shared.toolbarConfiguration.doneBarButtonConfiguration = IQBarButtonItemConfiguration(
            title: PTDashboardConfig.languageFunc(text: "button_done")
        )
        
        PTAppBaseConfig.share.viewControllerBaseBackgroundColor = .black
        var motion = PTTabBarSelectionAnimationConfiguration.water
        motion.allowsInteractiveDragging = true
        PTAppBaseConfig.share.tabBarSelectionAnimationConfiguration = motion
        PTAppBaseConfig.share.tab26Mode = true
        PTAppBaseConfig.share.tabbarMetailMode = true
        PTAppBaseConfig.share.tabSelectedMetailColor = .grayCA
        PTAppBaseConfig.share.tabTopSpacing = 4.adapter
        PTAppBaseConfig.share.tabBottomSpacing = 4.adapter
        PTAppBaseConfig.share.tab26BottomSpacing = 20.adapter
        PTAppBaseConfig.share.tabContentSpacing = 1.adapter
        PTAppBaseConfig.share.tabNormalFont = .appfont(size: 10.adapter)
        PTAppBaseConfig.share.tabSelectedFont = .appfont(size: 10.adapter,bold:true)
        PTAppBaseConfig.share.tabNormalColor = .gray7F
        PTAppBaseConfig.share.tabSelectedColor = PTDashboardConfig.shared.appMainColor
        PTAppBaseConfig.share.viewControllerBackItemImage = UIImage(.chevron.compactLeft).withTintColor(.white, renderingMode: .alwaysOriginal)
        PTAppBaseConfig.share.navTitleTextColor = .white
        PTAppBaseConfig.share.navTitleFont = .appfont(size: 24,bold: true)
        PTMediaLibUIConfig.share.selectLibTitleFont = .appfont(size: 15)
        PTMediaLibUIConfig.share.selectLibSubTitleFont = .appfont(size: 12)
        PTMediaLibUIConfig.share.albumCellTitleFont = .appfont(size: 18,bold: true)
        PTMediaLibUIConfig.share.albumCellDescFont = .appfont(size: 14)
        PTMediaLibUIConfig.share.selectedBorderColor = PTDashboardConfig.shared.appMainColor
        PTMediaLibUIConfig.share.albumListNavName = PTDashboardConfig.languageFunc(text: "ALbum list")
        appNotifiCenter()

        // EN: Restore alarm records without requesting permission or creating a new alarm at launch.
        // ES: Restaura los registros de alarmas sin solicitar permisos ni crear una alarma al iniciar.
        // 中文：启动时只恢复提醒记录，不申请权限，也不创建新的提醒。
        PTMotoAlarmCoordinator.shared.bootstrap()
    }

    private func configureWeatherService() {
        guard CDCapabilityPolicy.isAvailable(.independentWeatherService) else { return }
        // EN: Configure one QWeather actor and inject it into every read-only weather service.
        // ES: Configura un solo actor de QWeather y lo inyecta en todos los servicios meteorológicos de solo lectura.
        // 中文：只初始化一个 QWeather actor，并将它注入所有只读天气服务。
        guard let privateKey = qWeatherValue(forKey: "QWeatherPrivateKey"),
              let projectID = qWeatherValue(forKey: "QWeatherProjectID"),
              let keyID = qWeatherValue(forKey: "QWeatherKeyID"),
              let host = qWeatherValue(forKey: "QWeatherHost") else {
            PTLogger.warning("startup.weather_fallback.credentials_unavailable", category: .general)
            return
        }
        Task { @MainActor in
            do {
                let jwt = JWTGenerator(privateKey: privateKey, pid: projectID, kid: keyID)
                let configuredService = try await QWeather.getInstance(host)
                    .setupTokenGenerator(jwt)
                    .setupLogEnable(true)
                PTWeatherManager.shared.configureQWeather(configuredService)
                PTRouteWeatherRiskService.shared.configureQWeather(configuredService)
                PTLogger.debug("startup.weather_fallback.configured", category: .general)
            } catch {
                PTLogger.warning("startup.weather_fallback.configuration_failed", category: .general)
            }
        }
    }

    private func restoreExistingServices() {
        // EN: Restore intercom services only after the user opts in; always clear stale activities without starting PTT.
        // ES: Restauramos el intercomunicador solo con consentimiento explícito; limpiamos actividades antiguas sin iniciar PTT.
        // 中文：只有用户显式开启时才恢复对讲服务；默认只清理残留 Activity，不启动 PTT。
        if PTMotoUserDefaultStruct.PTTLaunchAutoRestoreEnabled {
            PTLocalIntercomManager.shared.restoreIntercomStateAtLaunch()
        } else {
            PTLiveActivityManager.shared.reconcileIntercomActivitiesAtLaunch()
        }

        // EN: Start dashboard observation at app launch so garage sync never depends on opening a page.
        // ES: Inicia la observación del tablero al arrancar para que la sincronización no dependa de abrir una página.
        // 中文：应用启动时就开始监听仪表，自动同步不再依赖用户打开某个页面。
        _ = PTVehicleConnectivityCoordinator.shared.snapshot

        // EN: Start health timeline observation after the existing stores are available.
        // ES: Inicia la observación de la línea temporal de salud después de cargar los almacenes existentes.
        // 中文：在现有存储可用后启动健康时间线监听。
        PTVehicleHealthRepository.shared.start()

        // EN: Start the read-only road-surface projection on the existing GPS and motion streams.
        // ES: Inicia la proyección de superficie de carretera de solo lectura sobre los flujos GPS y de movimiento existentes.
        // 中文：启动基于现有 GPS 与运动数据流的只读道路体验投影。
        PTRoadSurfaceRepository.shared.start()
    }

    private func scheduleNonVehicleMaintenance() {
        // EN: Recover only orphaned local atomic-write files; committed data is never touched.
        // ES: Recupera solo archivos locales huérfanos de escritura atómica; nunca toca datos confirmados.
        // 中文：只清理本地原子写入残留，不触碰任何已提交数据。
        Task {
            _ = try? await PTDataPersistenceActor.shared.recoverOrphanedTemporaryFiles()
        }

        // EN: Build the privacy-safe Spotlight index after the app's main stores are available.
        // ES: Construye el índice de Spotlight respetuoso con la privacidad cuando los almacenes principales están disponibles.
        // 中文：在主数据存储可用后建立保护隐私的 Spotlight 索引。
        Task { @MainActor in
            PTMotoSpotlightIndexer.shared.bootstrap()
        }
    }

    // Ordinary notification taps do not carry a UIWindowScene. Do not guess
    // between multiple active app windows or present in CarPlay. Keep only the
    // newest tap for a short cold-start/transition window; never persist it.
    private func enqueueOrdinaryNotification(_ destination: OrdinaryNotificationDestination) {
        pendingOrdinaryNotification = (destination, ProcessInfo.processInfo.systemUptime + 60)
        ordinaryNotificationTask?.cancel()
        ordinaryNotificationTask = nil
        ordinaryNotificationTaskID = nil
        retryOrdinaryNotification()
    }

    func ordinaryNotificationSceneDidActivate() {
        guard pendingOrdinaryNotification != nil else { return }
        // Wake a task sleeping until expiry while no scene was active.
        ordinaryNotificationTask?.cancel()
        ordinaryNotificationTask = nil
        ordinaryNotificationTaskID = nil
        retryOrdinaryNotification()
    }

    private func retryOrdinaryNotification() {
        if drainOrdinaryNotification() { return }
        guard ordinaryNotificationTask == nil else { return }
        let taskID = UUID()
        ordinaryNotificationTaskID = taskID
        ordinaryNotificationTask = Task { @MainActor [weak self] in
            defer {
                if self?.ordinaryNotificationTaskID == taskID {
                    self?.ordinaryNotificationTask = nil
                    self?.ordinaryNotificationTaskID = nil
                }
            }
            // Poll only while an application scene is active, and only
            // until the original pending tap expires. A prolonged modal or
            // navigation transition must not silently strand the route.
            var attempts = 0
            while !Task.isCancelled {
                guard let deadline = self?.pendingOrdinaryNotification?.deadline else { return }
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 {
                    _ = self?.drainOrdinaryNotification()
                    return
                }
                let active = PTSceneContext.connectedWindowScenes().contains {
                    $0.session.role == .windowApplication && $0.activationState == .foregroundActive
                }
                let interval = active ? (attempts < 12 ? 0.25 : 1.0) : remaining
                let milliseconds = max(1, Int(min(remaining, interval) * 1000))
                do { try await Task.sleep(for: .milliseconds(milliseconds)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                if self.drainOrdinaryNotification() { return }
                attempts += 1
            }
        }
    }

    @discardableResult
    private func drainOrdinaryNotification() -> Bool {
        guard let pending = pendingOrdinaryNotification else { return true }
        guard ProcessInfo.processInfo.systemUptime < pending.deadline else {
            pendingOrdinaryNotification = nil
            return true
        }
        let active = PTSceneContext.connectedWindowScenes().filter {
            $0.session.role == .windowApplication && $0.activationState == .foregroundActive
        }
        let keyed = active.filter { scene in
            PTSceneContext.activeWindow(in: scene)?.isKeyWindow == true
        }
        guard let scene = active.count == 1 ? active.first : (keyed.count == 1 ? keyed.first : nil),
              let current = PTSceneContext.currentViewController(in: scene),
              current.viewIfLoaded?.window?.windowScene === scene,
              let navigation = current.navigationController,
              navigation.topViewController === current,
              current.presentedViewController == nil,
              navigation.presentedViewController == nil,
              current.transitionCoordinator == nil,
              navigation.transitionCoordinator == nil else { return false }
        pendingOrdinaryNotification = nil
        switch pending.destination {
        case .announcements:
            if !(current is PTAnnouncementListViewController) {
                navigation.pushViewController(PTAnnouncementListViewController(), animated: true)
            }
        case .feedback:
            if !(current is PTMyFeedbackViewController) {
                navigation.pushViewController(PTMyFeedbackViewController(), animated: true)
            }
        }
        return true
    }

    // MARK: UISceneSession Lifecycle

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // Called when a new scene session is being created.
        // Use this method to select a configuration to create the new scene with.
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        // Called when the user discards a scene session.
        // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
        // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return PTRotationManager.shared.orientationMask
    }

    // CloudKit subscriptions only signal that remote Feedback state changed.
    // PTCloudNotificationRouter fetches the current CloudKit state before
    // completing the background fetch.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard CDCapabilityPolicy.isAvailable(.remoteNotifications),
              CDCapabilityPolicy.isAvailable(.cloudKit) else {
            completionHandler(.noData)
            return
        }
        Task { @MainActor in
            let result = await PTCloudNotificationRouter
                .shared
                .handleRemoteNotification(userInfo)
            completionHandler(result)
        }
    }
    
    func applicationWillTerminate(_ application: UIApplication) { }

//    private func configureQWeatherIfAvailable() {
//        guard
//            let privateKey = qWeatherValue(forKey: "QWeatherPrivateKey"),
//            let projectID = qWeatherValue(forKey: "QWeatherProjectID"),
//            let keyID = qWeatherValue(forKey: "QWeatherKeyID"),
//            let host = qWeatherValue(forKey: "QWeatherHost")
//        else {
//            PTNSLogConsole("ℹ️ [天气服务] 未配置和风天气密钥，已跳过备用服务初始化。")
//            return
//        }
//
//        Task { @MainActor in
//            do {
//                let jwt = JWTGenerator(privateKey: privateKey, pid: projectID, kid: keyID)
//                let configuredService = try await QWeather.getInstance(host)
//                    .setupTokenGenerator(jwt)
//                    .setupLogEnable(true)
//                PTWeatherManager.shared.configureQWeather(configuredService)
//                PTNSLogConsole("✅ [天气服务] 和风天气备用服务初始化完成")
//            } catch {
//                PTNSLogConsole("❌ [天气服务] 和风天气备用服务初始化失败: \(error.localizedDescription)")
//            }
//        }
//    }

    private func qWeatherValue(forKey key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty, !trimmedValue.contains("$(") else { return nil }
        return trimmedValue
    }
}

extension AppDelegate:UNUserNotificationCenterDelegate {
    func appNotifiCenter() {
        let center = UNUserNotificationCenter.current()
        // EN: Register the delegate and categories only; permission is requested from an explicit user action.
        // ES: Registra el delegado y las categorías; el permiso solo se solicita mediante una acción explícita del usuario.
        // 中文：这里只注册代理和通知分类，权限必须由用户的明确操作触发。
        center.delegate = self
        PTNotificationCenter.registerCategories()
    }
    
    public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                       willPresent notification: UNNotification,
                                       withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    // EN: Notification actions operate on the existing local state machine and never send a vehicle command.
    // ES: Las acciones de notificación usan la máquina de estados local y nunca envían comandos al vehículo.
    // 中文：通知操作只作用于现有本地状态机，不会向车辆发送指令。
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            switch response.actionIdentifier {
            case PTNotificationCenter.acknowledgeActionIdentifier:
                PTAntiTheftManager.shared.acknowledgeLatestAlarm()
            case PTNotificationCenter.snoozeActionIdentifier:
                PTAntiTheftManager.shared.snooze(for: 30 * 60)
            case PTNotificationCenter.openActionIdentifier:
                let notificationKind = response.notification.request.content.userInfo["pt_notification_kind"] as? String
                if notificationKind == PTAppNotificationKind.alarm.rawValue {
                    let alarmID = (response.notification.request.content.userInfo["pt_alarm_id"] as? String)
                        .flatMap(UUID.init(uuidString:))
                    _ = PTRoutingManager.shared.execute(action: .openAlarmCenter(id: alarmID))
                } else {
                    _ = PTRoutingManager.shared.execute(action: .openSafety)
                }
            // EN: Tapping an alarm notification body opens the same alarm center as its explicit action.
            // ES: Tocar el cuerpo de una notificación de alarma abre el mismo centro que su acción explícita.
            // 中文：直接点击提醒通知正文时，也进入与显式按钮相同的提醒中心。
            case UNNotificationDefaultActionIdentifier:
                let notificationKind = response.notification.request.content.userInfo["pt_notification_kind"] as? String
                if notificationKind == PTCommunityLocalNotificationManager.announcementNotificationKind {
                    enqueueOrdinaryNotification(.announcements)
                } else if notificationKind == PTFeedbackLocalNotificationManager.notificationKind {
                    enqueueOrdinaryNotification(.feedback)
                } else if notificationKind == PTAppNotificationKind.alarm.rawValue {
                    let alarmID = (response.notification.request.content.userInfo["pt_alarm_id"] as? String)
                        .flatMap(UUID.init(uuidString:))
                    _ = PTRoutingManager.shared.execute(action: .openAlarmCenter(id: alarmID))
                }
            default:
                break
            }
            completionHandler()
        }
    }
}
