//
//  PTMotoInfoViewController.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 19/7/2026.
//

import UIKit
import PooTools
import PToolsLogging
import SnapKit
import Combine

fileprivate extension String {
    static let TRIPSECTION = "TRIPSECTION"
    static let MOTOSECTION = "MOTOSECTION"
}

// EN: Small value state keeps rendering decisions separate from transport callbacks.
// ES: Un estado de valor pequeño separa las decisiones de renderizado de los callbacks de transporte.
// 中文：轻量值状态将渲染决策与传输回调分离。
struct PTMotoInfoViewState: Equatable, Sendable {
    var dashboardConnected = false
    var obdConnected = false
    var speedKmh: Double?
    var engineRpm: Double?
    var lastUpdateAt: Date?
    var dataSource = ""

    mutating func resetDashboard() {
        dashboardConnected = false
        lastUpdateAt = nil
        dataSource = ""
        if !obdConnected {
            speedKmh = nil
            engineRpm = nil
        }
    }
}

class PTMotoInfoViewController: PTMotoBaseViewController, PTVehicleTelemetryConsumer {

    let buttonCount:Int = 4
    let stackHeight:CGFloat = 54.adapter
    let headerHeight:CGFloat = 32
    
    var isFirstLoad:Bool = true
    private var isViewVisible = false
    private var navigationTopConstraint: Constraint?
    private var lastNavigationTopInset: CGFloat?
    private var focusPreferenceObserver: NSObjectProtocol?
    private var introductionTask: Task<Void, Never>?
    private var introductionID: UUID?
    private var introductionStarted = false
    private var introductionNewsPending = true

    private var ownsIntroduction: Bool {
        isViewVisible && navigationController?.topViewController === self &&
        viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive &&
        presentedViewController == nil && !isMovingFromParent && !isBeingDismissed
    }
    private var infoState = PTMotoInfoViewState()
    private let dashboardThemeEngine = PTDashboardThemeEngine.shared

    private lazy var telemetryScrollView: UIScrollView = {
        let view = UIScrollView()
        view.alwaysBounceVertical = true
        view.showsVerticalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        return view
    }()

    private lazy var telemetryContentView: UIView = {
        let view = UIView()
        view.backgroundColor = .clear
        return view
    }()

    private lazy var vehicleTitleLabel: UILabel = {
        let view = UILabel()
        view.font = .appfont(size: 15, bold: true)
        view.textColor = .white
        view.adjustsFontForContentSizeCategory = true
        view.accessibilityTraits = .header
        return view
    }()

    private lazy var vehicleStatusLabel: UILabel = {
        let view = UILabel()
        view.font = .appfont(size: 11)
        view.textColor = .lightGray
        view.adjustsFontForContentSizeCategory = true
        view.numberOfLines = 2
        return view
    }()

    private lazy var vehicleSummaryView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor(white: 0.12, alpha: 1)
        view.layer.cornerRadius = 12
        view.addSubviews([vehicleTitleLabel, vehicleStatusLabel])
        vehicleTitleLabel.snp.makeConstraints { make in
            make.top.left.right.equalToSuperview().inset(CGFloat.GlobalItemSpacing)
        }
        vehicleStatusLabel.snp.makeConstraints { make in
            make.left.right.bottom.equalToSuperview().inset(CGFloat.GlobalItemSpacing)
            make.top.equalTo(vehicleTitleLabel.snp.bottom).offset(2)
        }
        return view
    }()

    // EN: The compact twin is a read-only projection of the existing telemetry bridge.
    // ES: El Digital Twin compacto es una proyección de solo lectura del puente de telemetría existente.
    // 中文：紧凑数字孪生只读使用现有统一遥测桥接数据。
    private lazy var vehicleTwinCard: PTXP400TwinCardView = {
        let view = PTXP400TwinCardView()
        view.onOpen = { [weak self] in
            guard let self else { return }
            self.navigationController?.pushViewController(PTVehicleTwinViewController(), animated: true)
        }
        return view
    }()
    
    lazy var actionStack:UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.alignment = .center // 或 .fill，看你是否要垂直方向撑满
        stackView.distribution = .fill
        stackView.spacing = CGFloat.GlobalItemSpacing
        return stackView
    }()
    
    lazy var voltageLabel:PTMainProgressView = {
        let view = baseStackSubView()
        return view
    }()
    
    lazy var distToMaintenanceLabel:PTMainProgressView = {
        let view = baseStackSubView()
        return view
    }()
    
    func baseStackSubView() ->PTMainProgressView {
        let view = PTMainProgressView()
        view.bounds = .init(origin: .zero, size: .init(width: (CGFloat.kSCREEN_WIDTH - PTAppBaseConfig.share.defaultViewSpace * 2) / 2, height: stackHeight))
        return view
    }
    
    lazy var speedometer:PTSpeedometerView = {
        let view = PTSpeedometerView(frame: .zero)
        view.gaugeType = .speedometer
        view.direction = .bottomOpening
        view.sweepDirection = .standard
        view.altitudeLabel.isHidden = true
        view.pressureLabel.isHidden = true
        view.unitLabel.text = PTDashboardConfig.shared.appShowUniLabel
        view.maxSpeed = PTDashboardConfig.shared.appUniIsMetric ? 180 : 110
        view.tickStep = 5
        view.progressColor = PTDashboardConfig.shared.appMainColor
        view.needleColor = PTDashboardConfig.shared.appMainColor
        view.majorTickStep = 20
        return view
    }()
    
    lazy var speedometerReversed:PTSpeedometerView = {
        let view = PTSpeedometerView(frame: .zero)
        view.gaugeType = .tachometer
        view.direction = .bottomOpening
        view.sweepDirection = .reversed
        view.altitudeLabel.isHidden = true
        view.pressureLabel.isHidden = true
        view.unitLabel.text = RPMUnit
        view.maxSpeed = 10000
        view.tickStep = 500
        view.majorTickStep = 1000
        view.progressColor = PTDashboardConfig.shared.appMainColor
        view.needleColor = PTDashboardConfig.shared.appMainColor
        view.redlineRange = 9000...10000
        return view
    }()
    
    var bleStatusConnectImage:UIImage {
        let imageSize:CGFloat = 5
        let image = UIColor.systemGreen.createImageWithColor().transformImage(size: .init(width: imageSize, height: imageSize)).withRoundedCorners(radius: imageSize / 2) ?? UIImage()
        return image
    }
    
    var bleStatusNoConnectImage:UIImage {
        let imageSize:CGFloat = 5
        let image = UIColor.systemRed.createImageWithColor().transformImage(size: .init(width: imageSize, height: imageSize)).withRoundedCorners(radius: imageSize / 2) ?? UIImage()
        return image
    }
    
    lazy var bleConnectStatusLabel:PTBaseButton = {
        
        let baseImage = UIImage(systemName: "dot.radiowaves.left.and.right") ?? UIImage()
        let view = PTBaseButton()
        view.setImage(baseImage.withTintColor(.systemRed, renderingMode: .alwaysOriginal), for: .normal)
        view.setImage(baseImage.withTintColor(.systemGreen, renderingMode: .alwaysOriginal), for: .selected)
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.addActionHandlers { sender in
            if !PTDashboardConfig.shared.blueConnected {
                PTGCDManager.shared.runOnMain {
                    let actionsConnect = ["BLE","Mock"]
                    UIAlertController.base_alertVC(title: PTDashboardConfig.languageFunc(text: "Connect option"), titleColor: PTDashboardConfig.shared.appMainColor, titleFont: .appfont(size: 16), okBtns: actionsConnect, cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"), showIn: PTUtils.getCurrentVC(), cancelBtnColor: .systemBlue, doneBtnColors: [.systemBlue], moreBtn:  { index, title in
                        switch index {
                        case 0:
                            let vc = PTBLEConnectViewController()
                            let nav = PTBaseNavControl(rootViewController: vc)
                            nav.modalPresentationStyle = .fullScreen
                            self.navigationController?.present(nav, animated: true)
                        case 1:
                            self.bleConnectStatusLabel.startLoading()
                            _ = PTVehicleConnectivityCoordinator.shared.connectMockDashboard()
                        default:
                            break
                        }
                    })
                }
            } else {
                UIAlertController.base_alertVC(title: PTDashboardConfig.languageFunc(text: "button_dis_connect") + "?",okBtns: [PTDashboardConfig.languageFunc(text: "button_confirm")],cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"), moreBtn:  { index, title in
                    PTVehicleConnectivityCoordinator.shared.disconnectDashboard()
                })
            }
        }
        view.isSelected = false
        return view
    }()
    
    lazy var appLogo:UIImageView = {
        let view = UIImageView()
        view.image = UIImage(named: "app_inside_logo")
        view.bounds = .init(origin: .zero, size: .init(width: 108.adapter, height: PTAppBaseConfig.share.navBarButtonSize))
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = false
        return view
    }()
    
    lazy var lightControl:PTIndicatorPanel = {
        let view = PTIndicatorPanel()
        return view
    }()
    
    lazy var fuelModelView:PTMotoFuelInfoView = {
        let view = PTMotoFuelInfoView()
        return view
    }()
    
    lazy var tripItem:PTStatusItemView = {
        let view = PTStatusItemView()
        view.configure(systemIcon: UIImage(systemName: "point.topleft.down.to.point.bottomright.curvepath") ?? UIImage(),
                       iconColor: PTDashboardConfig.shared.appMainColor,
                       title: PTDashboardConfig.languageFunc(text: "casa_card_little_trip"),
                       value: "0\(PTDashboardConfig.shared.appShowUniLabel)")
        return view
    }()
    
    lazy var odoItem:PTStatusItemView = {
        let view = PTStatusItemView()
        view.configure(systemIcon: UIImage(systemName: "speedometer")!,
                       iconColor: PTDashboardConfig.shared.appMainColor,
                       title: PTDashboardConfig.languageFunc(text: "casa_card_odo_trip"),
                       value: "0\(PTDashboardConfig.shared.appShowUniLabel)")
        return view
    }()
    
    lazy var engineItem:PTStatusItemView = {
        let view = PTStatusItemView()
        view.configure(systemIcon: UIImage(systemName: "engine.combustion") ?? UIImage(),
                       iconColor: PTDashboardConfig.shared.appMainColor,
                       title: PTDashboardConfig.languageFunc(text: "casa_card_engine"),
                       value: "-")
        return view
    }()
    
    lazy var temItem:PTStatusItemView = {
        let view = PTStatusItemView()
        view.configure(systemIcon: UIImage(systemName: "thermometer") ?? UIImage(),
                       iconColor: PTDashboardConfig.shared.appMainColor,
                       title: PTDashboardConfig.languageFunc(text: "casa_card_tem"),
                       value: "0°C")
        return view
    }()
    
    lazy var globeItem:PTStatusItemView = {
        let view = PTStatusItemView()
        view.configure(systemIcon: UIImage(.globe),
                       iconColor: PTDashboardConfig.shared.appMainColor,
                       title: PTDashboardConfig.languageFunc(text: "casa_card_lan"),
                       value: PTConfigLanguage.english.getTypeName())
        return view
    }()
    
    lazy var dashboardMusic:PTMusicDashboardCardView = {
        let view = PTMusicDashboardCardView()
        return view
    }()
    
    private var musicCancellable: AnyCancellable?
    
    lazy var obdButton:PTBaseButton = {
        let baseImage = UIImage(systemName: "engine.combustion.badge.exclamationmark.fill") ?? UIImage()
        let view = PTBaseButton()
        view.setImage(baseImage.withTintColor(.white, renderingMode: .alwaysOriginal), for: .normal)
        view.setImage(baseImage.withTintColor(PTDashboardConfig.shared.appMainColor, renderingMode: .alwaysOriginal), for: .selected)
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.isSelected = PTMotoTelemetryManager.shared.isConnected
        view.addActionHandlers(handler: { sender in
            if !sender.isSelected {
                let actions = ["Connect"]
                UIAlertController.base_alertVC(title: PTDashboardConfig.languageFunc(text: "OBD info"), titleColor: PTDashboardConfig.shared.appMainColor, titleFont: .appfont(size: 16),msg: PTDashboardConfig.languageFunc(text: "If you have about elm327 obd2 moudle,you can connect it."), okBtns: actions, cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"), showIn: PTUtils.getCurrentVC(), cancelBtnColor: .systemBlue, doneBtnColors: [.systemBlue], moreBtn:  { index, title in
                    switch index {
                    case 0:
                        let actionsConnect = ["BLE","WIFI","Mock"]
                        UIAlertController.base_alertVC(title: PTDashboardConfig.languageFunc(text: "Connect option"), titleColor: PTDashboardConfig.shared.appMainColor, titleFont: .appfont(size: 16), okBtns: actionsConnect, cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"), showIn: PTUtils.getCurrentVC(), cancelBtnColor: .systemBlue, doneBtnColors: [.systemBlue], moreBtn:  { index, title in
                            switch index {
                            case 0:
                                let placeholder = PTDashboardConfig.languageFunc(text: "In put your OBD2 moudle id")
                                let obdID = PTMotoUserDefaultStruct.OBDID.isEmpty ? developerOBDID : PTMotoUserDefaultStruct.OBDID
                                UIAlertController.base_textfield_alertVC(title:PTDashboardConfig.languageFunc(text: "If you already have OBD2 moudle id,here can remember your OBD2 moudle id"),okBtn: PTDashboardConfig.languageFunc(text: "button_confirm"),cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"),placeHolders: [placeholder],textFieldTexts:[obdID],keyboardType: [.default],textFieldDelegate: self) { result in
                                    PTMotoUserDefaultStruct.OBDID = result[placeholder] ?? developerOBDID
                                    self.obdButton.startLoading()
                                    if !PTVehicleConnectivityCoordinator.shared.connectOBD(via: .bluetooth, engineType: .ice) {
                                        self.obdButton.stopLoading()
                                    }
                                }
                            case 1:
                                let placeholderWIFIAddress = PTDashboardConfig.languageFunc(text: "WIFI Address")
                                let placeholderWIFIPort = PTDashboardConfig.languageFunc(text: "Port")

                                UIAlertController.base_textfield_alertVC(title:PTDashboardConfig.languageFunc(text: "If you already have OBD2 moudle id,here can input you obd wifi address and port"),okBtn: PTDashboardConfig.languageFunc(text: "button_confirm"),cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"),placeHolders: [placeholderWIFIAddress,placeholderWIFIPort],textFieldTexts:["192.168.0.10","35000"],keyboardType: [.default],textFieldDelegate: self) { result in
                                    var wifiAddress = result[placeholderWIFIAddress] ?? ""
                                    var wifiPort = result[placeholderWIFIPort] ?? ""
                                    if wifiAddress.isEmpty {
                                        wifiAddress = "192.168.0.10"
                                    }
                                    if wifiPort.isEmpty {
                                        wifiPort = "35000"
                                    }
                                    self.obdButton.startLoading()
                                    let wifi = PTOBDConnectionType.wifi(ip: wifiAddress, port: UInt16(wifiPort) ?? 35000)
                                    if !PTVehicleConnectivityCoordinator.shared.connectOBD(via: wifi, engineType: .ice) {
                                        self.obdButton.stopLoading()
                                    }
                                }
                            case 2:
                                self.obdButton.startLoading()
                                if !PTVehicleConnectivityCoordinator.shared.connectOBD(via: .mock, engineType: .ice) {
                                    self.obdButton.stopLoading()
                                }
                            default:
                                break
                            }
                        })
                    default:
                        break
                    }
                })
            } else {
                let actions = [
                    PTDashboardConfig.languageFunc(text: "obd_diagnostic_center"),
                    PTDashboardConfig.languageFunc(text: "can_lab_title"),
                    PTDashboardConfig.languageFunc(text: "obd_disconnect")
                ]
                UIAlertController.base_alertVC(title: PTDashboardConfig.languageFunc(text: "OBD"), titleColor: PTDashboardConfig.shared.appMainColor, titleFont: .appfont(size: 16), okBtns: actions, cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"), showIn: PTUtils.getCurrentVC(), cancelBtnColor: .systemBlue, doneBtnColors: [.systemBlue], moreBtn:  { index, title in
                    switch index {
                    case 0:
                        self.navigationController?.pushViewController(
                            PTDiagnosticCenterViewController(),
                            animated: true
                        )
                    case 1:
                        self.navigationController?.pushViewController(
                            PTCANLabViewController(mode: .publicHistory),
                            animated: true
                        )
                    case 2:
                        self.obdButton.startLoading(indicatorColor: .white)
                        PTVehicleConnectivityCoordinator.shared.disconnectOBD()
                        PTGCDManager.shared.delayOnMain(time: 0.5) {
                            self.obdButton.isSelected = false
                            self.obdButton.stopLoading()
                        }
                    case 3:
//                        let config = PTOTAProductConfiguration(
//                            isMandatoryUpdate: false,
//                            minimumBatteryLevel: 0.5,
//                            recommendsExternalPower: true,
//                            blocksLowBattery: true
//                        )
//
//                        let vc = PTOTAUpgradeViewController(
//                            readOnlyResult: readOnlyResult,
//                            checklist: checklist,
//                            configuration: config
//                        )
//                        self.navigationController?.pushViewController(vc)
                        break
                    default:
                        break
                    }
                })
            }
        })
        return view
    }()
    
    lazy var motionDeviceButton:PTBaseButton = {
        let view = PTBaseButton()
        view.titleLabel?.font = .appfont(size: 24)
        view.setTitle(PTMotionDataSource.iphone.rawValue, for: .normal)
        view.setTitle(PTMotionDataSource.airpods.rawValue, for: .selected)
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.isSelected = false
        view.addActionHandlers(handler: { _ in
            UIAlertController.base_alertVC(title: PTDashboardConfig.languageFunc(text: "Motion device"), titleColor: PTDashboardConfig.shared.appMainColor, titleFont: .appfont(size: 16),msg: PTDashboardConfig.languageFunc(text: "This icon is mean,user use the motion device to show the drive data source."),cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"), showIn: PTUtils.getCurrentVC(), cancelBtnColor: .systemBlue)
        })
        return view
    }()
    
    lazy var dashboardButton:PTBaseButton = {
        let baseImage = UIImage(systemName: "gauge.with.dots.needle.bottom.0percent") ?? UIImage()
        let view = PTBaseButton()
        view.setImage(baseImage.withTintColor(.systemRed, renderingMode: .alwaysOriginal), for: .normal)
        view.setImage(baseImage.withTintColor(.systemGreen, renderingMode: .alwaysOriginal), for: .selected)
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.isSelected = false
        view.addActionHandlers(handler: { _ in
            let actionsConnect = ["Noraml", "Peugeot", PTDashboardConfig.languageFunc(text: "ride_center"),"ODB"]
            UIAlertController.base_alertVC(title: PTDashboardConfig.languageFunc(text: "Dashboard"), titleColor: PTDashboardConfig.shared.appMainColor, titleFont: .appfont(size: 16), okBtns: actionsConnect, cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"), showIn: PTUtils.getCurrentVC(), cancelBtnColor: .systemBlue, doneBtnColors: [.systemBlue], moreBtn:  { index, title in
                switch index {
                case 0:
                    let vc = PTDashBoardBaseBoardViewController()
                    self.navigationController?.pushViewController(vc, animated: true)
                case 1:
                    let vc = PTPeugeotDashBoardViewController()
                    self.navigationController?.pushViewController(vc, animated: true)
                case 2:
                    let vc = PTRideExperienceViewController()
                    self.navigationController?.pushViewController(vc, animated: true)
                case 3:
                    let vc = PTOBDDataViewController()
                    self.navigationController?.pushViewController(vc, animated: true)
                default:
                    break
                }
            })

        })
        return view
    }()
    
    override func handleMotorcycleConnect() {
        super.handleMotorcycleConnect()
        self.handleAuthSuccess()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        lightControl.isActive = true
        PTRotationManager.shared.rotationToPortrait()
        PTRotationManager.shared.isLockOrientationWhenDeviceOrientationDidChange = true
        let telemetryBridge = PTVehicleTelemetryBridge.shared
        telemetryBridge.startIfNeeded()
        dashboardThemeEngine.start()
        vehicleTwinCard.applyDashboardTheme(dashboardThemeEngine.tokens)
        PTVehicleTelemetryConsumerHub.shared.register(self)
        let connectivity = PTVehicleConnectivityCoordinator.shared
        telemetryBridge.ingest(
            legacySnapshot: connectivity.telemetrySnapshot,
            connectionSnapshot: connectivity.snapshot
        )
        PTMotoTelemetryManager.shared.addDelegate(self)
        PTMotoTelemetryManager.shared.onConnectionTimeout = { [weak self] in
            PTVehicleConnectivityCoordinator.shared.handleOBDConnectionTimeout()
            self?.obdButton.stopLoading()
        }
        setLeftButtons(views: [appLogo])
        setCustomRightButtons(buttons: [dashboardButton,motionDeviceButton,obdButton,bleConnectStatusLabel],buttonSpacing: CGFloat.GlobalItemSpacing)
        
        self.bleConnectStatusLabel.isSelected = PTDashboardConfig.shared.blueConnected
        infoState.dashboardConnected = PTDashboardConfig.shared.blueConnected
        infoState.obdConnected = PTMotoTelemetryManager.shared.isConnected
        updateVehicleSummary()
        updateFocusDisplay()
        if PTDashboardConfig.shared.blueConnected {
            syncDashboardPresentationFromCache()
        } else {
            resetDashboardPresentation()
        }
        if PTVehicleConnectivityCoordinator.shared.connectOBDIfAllowed() {
            obdButton.startLoading(indicatorColor: .white)
        }
    }
    
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController) else { return }
        let target = max(inset, view.safeAreaInsets.top)
        guard lastNavigationTopInset.map({ abs($0 - target) > 0.5 }) ?? true else { return }
        lastNavigationTopInset = target
        navigationTopConstraint?.update(inset: target)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        scheduleIntroductionIfNeeded()
        self.bleConnectStatusLabel.isSelected = PTDashboardConfig.shared.blueConnected
        if !vcDidLoad {
            speedometer.playStartupSweep(duration: 1.5)
            speedometerReversed.playStartupSweep(duration: 1.5)
            vcDidLoad = true
        }
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isViewVisible = false
        // Do not interrupt the library-owned tour after presentation; only
        // cancel an unstarted delay. Its eventual result cannot present news
        // from an offscreen owner.
        if !introductionStarted {
            introductionID = nil
            introductionTask?.cancel()
            introductionTask = nil
        }
        lightControl.isActive = false
        PTMotoTelemetryManager.shared.removeDelegate(self)
        PTVehicleTelemetryConsumerHub.shared.unregister(self)
        PTMotoTelemetryManager.shared.onConnectionTimeout = nil
        dashboardThemeEngine.stop()
    }

    @MainActor deinit {
        introductionTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        if let focusPreferenceObserver { NotificationCenter.default.removeObserver(focusPreferenceObserver) }
        PTMotoTelemetryManager.shared.removeDelegate(self)
        PTVehicleTelemetryConsumerHub.shared.unregister(self)
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        
        NotificationCenter.default.addObserver(self, selector: #selector(dashBoardReload), name: MotorcycleDashBoardChange, object: nil)
        focusPreferenceObserver = NotificationCenter.default.addObserver(
            forName: PTMotoFocusDisplayPreferences.didChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isViewVisible else { return }
                self.updateFocusDisplay()
            }
        }
        
        if PTMotoUserDefaultStruct.MotoLinkedAPP,!PTDashboardConfig.shared.blueConnected {
            PTGCDManager.shared.delayOnMain(time: 3) {
                _ = PTVehicleConnectivityCoordinator.shared.restoreDashboardConnectionIfNeeded()
            }
        }
        
         PTMotion.shared.addDelegate(self)
        NotificationCenter.default.addObserver(self, selector: #selector(appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(introductionSceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(garageDidChange), name: PTMotorcycleGarageStore.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dashboardThemeDidChange(_:)),
            name: PTDashboardThemeEngine.didChange,
            object: dashboardThemeEngine
        )
        setupMusicDashboard()
    }

    // EN: Keep the first-use hint on PTools' current async instruction surface.
    // ES: Mantiene la ayuda inicial en la API asíncrona actual de instrucciones de PTools.
    // 中文：首次使用提示统一迁移到 PTools 当前的异步引导 API。
    @objc private func introductionSceneDidActivate(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              scene === viewIfLoaded?.window?.windowScene else { return }
        scheduleIntroductionIfNeeded()
    }

    private func scheduleIntroductionIfNeeded() {
        guard introductionNewsPending, introductionTask == nil, ownsIntroduction else { return }
        let id = UUID()
        introductionID = id
        introductionTask = Task { @MainActor [weak self] in
            defer {
                if self?.introductionID == id {
                    self?.introductionID = nil
                    self?.introductionTask = nil
                    self?.introductionStarted = false
                }
            }
            do { try await Task.sleep(nanoseconds: 500_000_000) }
            catch { return }
            guard !Task.isCancelled, let self, self.introductionID == id,
                  self.ownsIntroduction else { return }
            self.introductionStarted = true
            if PTMotoUserDefaultStruct.CoachFirst {
                await self.presentFirstUseInstruction()
            }
            guard !Task.isCancelled, self.introductionID == id, self.ownsIntroduction else { return }
            self.introductionNewsPending = false
            self.showWahtsnews()
        }
    }

    @MainActor
    private func presentFirstUseInstruction() async {
        let step = PTInstructionStep(
            id: "moto_info_first_use_connection",
            target: .view(bleConnectStatusLabel),
            content: .message(PTInstructionMessage(
                message: "If you first time to use this app tap here",
                nextTitle: "ok",
                skipTitle: nil
            )),
            spotlight: PTInstructionSpotlight(
                shape: .roundedRectangle(cornerRadius: 12),
                insets: UIEdgeInsets(top: -8, left: -8, bottom: -8, right: -8)
            ),
            placement: .automatic,
            advancePolicy: .nextButton,
            touchForwarding: .none,
            targetWaitPolicy: .wait(seconds: 2),
            isSkippable: false
        )
        let tour = PTInstructionTour(
            id: "moto_info_first_use",
            version: "1",
            steps: [step],
            presentationPolicy: .always
        )

        do {
            _ = try await presentInstructions(tour)
        } catch {
            PTLogger.warning("onboarding.tour.failed", category: .general)
        }
        PTMotoUserDefaultStruct.CoachFirst = false
    }

    @objc private func dashboardThemeDidChange(_ notification: Notification) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isViewVisible else { return }
                self.vehicleTwinCard.applyDashboardTheme(self.dashboardThemeEngine.tokens)
            }
            return
        }
        guard isViewVisible, let tokens = notification.userInfo?["tokens"] as? PTDashboardThemeTokens else { return }
        vehicleTwinCard.applyDashboardTheme(tokens)
    }

    private func setupMusicDashboard() {

        musicCancellable = PTMusicPlaybackManager.shared.$snapshot
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshot in
                self?.dashboardMusic.render(snapshot)
            }

        dashboardMusic.onPlayPause = {
            Task { @MainActor in
                try? await PTMusicPlaybackManager.shared.togglePlayPause()
            }
        }

        dashboardMusic.onNext = {
            Task { @MainActor in
                try? await PTMusicPlaybackManager.shared.next()
            }
        }

        dashboardMusic.onOpenPlayer = { [weak self] in
            guard let self else { return }

            PTMusicRouter.openPlayer(from: self)
        }
    }
    
    // EN: Apply the compact riding presentation whenever the system Focus filter changes.
    // ES: Aplica la presentación compacta de conducción cuando cambia el filtro Focus del sistema.
    // 中文：系统专注模式筛选条件变化时，刷新紧凑骑行界面。
    // EN: Hide only secondary controls in Riding Focus; the dashboard, OBD and connection status remain visible.
    // ES: Oculta solo los controles secundarios en Focus de conducción; el tablero, OBD y conexión siguen visibles.
    // 中文：骑行专注模式只隐藏次要控件，仪表盘、OBD 和连接状态始终保留。
    private func updateFocusDisplay() {
        guard isViewLoaded else { return }
        let compact = PTMotoFocusDisplayPreferences.isCompactDisplay
        let buttons = compact
            ? [dashboardButton, obdButton, bleConnectStatusLabel]
            : [dashboardButton, motionDeviceButton, obdButton, bleConnectStatusLabel]
        setCustomRightButtons(buttons: buttons, buttonSpacing: CGFloat.GlobalItemSpacing)
        globeItem.isHidden = compact
    }
    
    @objc private func appDidBecomeActive() {
        if PTVehicleConnectivityCoordinator.shared.connectOBDIfAllowed() {
            obdButton.startLoading(indicatorColor: .white)
        }
    }

    @objc private func garageDidChange() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.garageDidChange() }
            return
        }
        guard isViewVisible else { return }
        updateVehicleSummary()
    }

    private func updateVehicleSummary() {
        let vehicle = PTMotorcycleGarageStore.shared.currentVehicle
        let name = vehicle?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name?.isEmpty == false ? name : PTDashboardConfig.languageFunc(text: "garage_vehicle_name")
        if vehicleTitleLabel.text != title { vehicleTitleLabel.text = title }
        let dashboardState = PTDashboardConfig.shared.blueConnected
            ? PTDashboardConfig.languageFunc(text: "connect_success")
            : PTDashboardConfig.languageFunc(text: "ride_not_available")
        let obdState = PTMotoTelemetryManager.shared.isConnected
            ? PTDashboardConfig.languageFunc(text: "connect_success")
            : PTDashboardConfig.languageFunc(text: "ride_not_available")
        let status = "\(PTDashboardConfig.languageFunc(text: "casa_bluetooth_status")): \(dashboardState) · OBD: \(obdState)"
        if vehicleStatusLabel.text != status { vehicleStatusLabel.text = status }
    }
        
    @objc func handleAuthSuccess() {
        PTDashboardConfig.shared.blueConnected = true
        infoState.dashboardConnected = true
        updateVehicleSummary()
        PTMOTOParkingManager.shared.clearParkingSpot()
        PTProgressHUD.show(text: PTDashboardConfig.languageFunc(text: "connect_success")) {
            PTGCDManager.shared.runOnMain {
                self.bleConnectStatusLabel.isSelected = PTDashboardConfig.shared.blueConnected
                self.speedometer.playStartupSweep(duration: 1.5)
                self.speedometerReversed.playStartupSweep(duration: 1.5)
                self.bleConnectStatusLabel.stopLoading()
            }
        }
    }
    
    override func handleMotorcycleDisconnect() {
        super.handleMotorcycleDisconnect()
        infoState.resetDashboard()
        updateVehicleSummary()
        resetDashboardPresentation()
    }
    
    override func handleMotorcycleData(data: Any?) {
        super.handleMotorcycleData(data: data)
        guard isViewVisible else { return }
        if let data1 = data as? PTDashboardData1 {
            DispatchQueue.main.async {
                guard self.isViewVisible, PTDashboardConfig.shared.blueConnected else { return }
                self.infoState.dashboardConnected = true
                self.infoState.dataSource = "Dashboard"
                self.infoState.lastUpdateAt = Date()
                // EN: Render unavailable trip and odometer values as unavailable instead of numeric zero.
                // ES: Muestra como no disponibles los valores de viaje y odómetro no disponibles, en vez de cero.
                // 中文：小计和总里程不可用时显示不可用，不显示数字零。
                let unavailable = PTDashboardConfig.languageFunc(text: "ride_not_available")
                let newTripDesc = data1.tripAvailability.isAvailable
                    ? "\(PTDashboardConfig.shared.appShowMileageValueString(data1.tripKm))\(PTDashboardConfig.shared.appShowUniLabel)"
                    : unavailable
                let newOdoDesc = data1.odometerAvailability.isAvailable
                    ? "\(PTDashboardConfig.shared.appShowMileageValueString(data1.odoKm))\(PTDashboardConfig.shared.appShowUniLabel)"
                    : unavailable
                
                self.tripItem.configure(systemIcon: UIImage(systemName: "point.topleft.down.to.point.bottomright.curvepath") ?? UIImage(),
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_little_trip"),
                                           value: newTripDesc)
                self.odoItem.configure(systemIcon: UIImage(systemName: "speedometer")!,
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_odo_trip"),
                                           value: newOdoDesc)
                self.fuelModelView.viewModel = data1
            }
        } else if let data2 = data as? PTDashboardData2 {
            DispatchQueue.main.async {
                guard self.isViewVisible, PTDashboardConfig.shared.blueConnected else { return }
                self.infoState.dashboardConnected = true
                self.infoState.dataSource = "Dashboard"
                self.infoState.lastUpdateAt = Date()
                // EN: Only label a decoded Data2 field when its source byte is available.
                // ES: Solo etiqueta un campo Data2 decodificado cuando su byte de origen está disponible.
                // 中文：只有 Data2 源字节有效时，才把解码字段作为真实值显示。
                let unavailable = PTDashboardConfig.languageFunc(text: "ride_not_available")
                let newEngineDesc = data2.engineAvailability.isAvailable
                    ? PTDashboardLabels.engineStatusLabel(raw: data2.engineStatus)
                    : unavailable
                let newTempDesc = data2.outsideTemperatureAvailability.isAvailable
                    ? "\(data2.outsideTempC)°C"
                    : unavailable
                self.voltageLabel.modelSet = self.modelvoltageSet(
                    currentValue: data2.batteryVolt,
                    isAvailable: data2.batteryAvailability.isAvailable
                )
                
                self.engineItem.configure(systemIcon: UIImage(systemName: "engine.combustion") ?? UIImage(),
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_engine"),
                                           value: newEngineDesc)
                
                self.temItem.configure(systemIcon: UIImage(systemName: "thermometer") ?? UIImage(),
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_tem"),
                                           value: newTempDesc)
            }
        } else if let data3 = data as? PTDashboardData3 {
            DispatchQueue.main.async {
                guard self.isViewVisible, PTDashboardConfig.shared.blueConnected else { return }
                self.infoState.dashboardConnected = true
                self.infoState.dataSource = "Dashboard"
                self.infoState.lastUpdateAt = Date()
                // EN: Do not turn an unavailable maintenance distance or language into a false reading.
                // ES: No conviertas una distancia de mantenimiento o idioma no disponible en una lectura falsa.
                // 中文：保养距离或语言不可用时，不转换成虚假的有效读数。
                let unavailable = PTDashboardConfig.languageFunc(text: "ride_not_available")
                self.distToMaintenanceLabel.modelSet = self.distToMaintenancemodelSet(
                    max: PTDashboardConfig.shared.appShowMileage(PTMotorcycleGarageStore.shared.currentMaintenanceWarningDistanceKm),
                    current: data3.maintenanceDistanceAvailability.isAvailable
                        ? PTDashboardConfig.shared.appShowMileage(Double(data3.distToMaintenance))
                        : 0,
                    isAvailable: data3.maintenanceDistanceAvailability.isAvailable
                )
                
                self.fuelModelView.fuelTripModel = data3
                
                self.globeItem.configure(systemIcon: UIImage(.globe),
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_lan"),
                                           value: data3.languageAvailability.isAvailable ? data3.languageType.getTypeName() : unavailable)
                let dashboardColor = data3.configurationAvailability.isAvailable
                    ? data3.dashboardColor.getColor()
                    : PTDashboardConfig.shared.appMainColor
                self.fuelModelView.dataProgress.barColor = dashboardColor
                self.speedometer.progressColor = dashboardColor
                self.speedometerReversed.progressColor = dashboardColor
            }
        } else if let control = data as? PTDashboardControl,!PTMotoTelemetryManager.shared.isConnected {
            // EN: RPM remains on the legacy dashboard callback; speed is rendered by the unified resolver below.
            // ES: Las RPM siguen en el callback heredado; la velocidad la renderiza el resolvedor unificado.
            // 中文：转速仍由旧仪表回调处理，车速统一由下方 Resolver 渲染。
            DispatchQueue.main.async {
                guard self.isViewVisible, PTDashboardConfig.shared.blueConnected else { return }
                self.infoState.dashboardConnected = true
                self.infoState.dataSource = "Dashboard"
                self.infoState.lastUpdateAt = Date()
                if control.engineRpmAvailability.isAvailable {
                    if self.infoState.engineRpm != Double(control.engineRpm) {
                        self.infoState.engineRpm = Double(control.engineRpm)
                        self.speedometerReversed.updateSpeed(CGFloat(control.engineRpm))
                        self.speedometerReversed.applyShiftLightLogic(currentRpm: control.engineRpm)
                    }
                } else {
                    // EN: Reset the RPM pointer and shift light for an unavailable sample.
                    // ES: Restablece el indicador de RPM y la luz de cambio para una muestra no disponible.
                    // 中文：转速不可用时，重置转速指针和换挡灯。
                    if self.infoState.engineRpm != 0 {
                        self.infoState.engineRpm = 0
                        self.speedometerReversed.updateSpeed(0)
                        self.speedometerReversed.applyShiftLightLogic(currentRpm: 0)
                    }
                }
            }
        }
    }
    
    // MARK: - 界面布局
    private func setupUI() {
        view.backgroundColor = .black

        view.addSubview(telemetryScrollView)
        telemetryScrollView.snp.makeConstraints { make in
            make.left.right.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide)
            navigationTopConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
        }
        telemetryScrollView.addSubview(telemetryContentView)
        telemetryContentView.snp.makeConstraints { make in
            make.edges.equalTo(telemetryScrollView.contentLayoutGuide)
            make.width.equalTo(telemetryScrollView.frameLayoutGuide)
        }
        telemetryContentView.addSubviews([
            vehicleSummaryView,
            vehicleTwinCard,
            actionStack,
            speedometer,
            speedometerReversed,
            lightControl,
            fuelModelView,
            tripItem,
            odoItem,
            engineItem,
            temItem,
            globeItem,
            dashboardMusic
        ])

        vehicleSummaryView.snp.makeConstraints { make in
            make.left.right.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.top.equalToSuperview().offset(CGFloat.GlobalItemSpacing)
            make.height.greaterThanOrEqualTo(58)
        }
        vehicleTwinCard.snp.makeConstraints { make in
            make.left.right.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.top.equalTo(vehicleSummaryView.snp.bottom).offset(CGFloat.GlobalItemSpacing)
            make.height.equalTo(200)
        }
        actionStack.snp.makeConstraints { make in
            make.left.right.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.height.equalTo(54)
            make.top.equalTo(vehicleTwinCard.snp.bottom).offset(CGFloat.GlobalItemSpacing)
        }
        
        actionStack.addArrangedSubview(voltageLabel)
        actionStack.addArrangedSubview(distToMaintenanceLabel)
        actionStack.arrangedSubviews.forEach { value in
            value.snp.makeConstraints { make in
                make.size.equalTo(value.bounds.size)
                make.centerY.equalToSuperview()
            }
        }
        
        self.voltageLabel.modelSet = modelvoltageSet(currentValue: 0)
        self.distToMaintenanceLabel.modelSet = distToMaintenancemodelSet(max: PTDashboardConfig.shared.appShowMileage(PTMotorcycleGarageStore.shared.currentMaintenanceWarningDistanceKm), current: 0)

        speedometer.snp.makeConstraints { make in
            make.top.equalTo(self.actionStack.snp.bottom).offset(CGFloat.GlobalItemSpacing)
            make.left.equalToSuperview().inset(CGFloat.GlobalItemSpacing)
            make.right.equalTo(self.telemetryContentView.snp.centerX).offset(-(CGFloat.GlobalItemSpacing / 2))
            make.height.equalTo(self.speedometer.snp.width)
        }
        speedometer.layoutIfNeeded()
        speedometer.viewCorner(radius: speedometer.bounds.size.height / 2)
        
        speedometerReversed.snp.makeConstraints { make in
            make.top.height.equalTo(self.speedometer)
            make.right.equalToSuperview().inset(CGFloat.GlobalItemSpacing)
            make.left.equalTo(self.telemetryContentView.snp.centerX).offset(CGFloat.GlobalItemSpacing / 2)
        }
        speedometerReversed.layoutIfNeeded()
        speedometerReversed.viewCorner(radius: speedometerReversed.bounds.size.height / 2)
                                
        lightControl.snp.makeConstraints { make in
            make.left.right.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.height.equalTo(44)
            make.top.equalTo(self.speedometer.snp.bottom)
            make.centerX.equalToSuperview()
        }
        
        fuelModelView.snp.makeConstraints { make in
            make.left.right.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.top.equalTo(self.lightControl.snp.bottom)
            make.height.equalTo(70)
        }
        
        tripItem.snp.makeConstraints { make in
            make.left.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.height.equalTo(60)
            make.right.equalTo(self.telemetryContentView.snp.centerX).offset(-(CGFloat.GlobalItemSpacing / 2))
            make.top.equalTo(self.fuelModelView.snp.bottom)
        }
        
        odoItem.snp.makeConstraints { make in
            make.right.equalToSuperview().inset(PTAppBaseConfig.share.defaultViewSpace)
            make.height.equalTo(self.tripItem)
            make.left.equalTo(self.telemetryContentView.snp.centerX).offset((CGFloat.GlobalItemSpacing / 2))
            make.top.equalTo(self.tripItem)
        }
        
        engineItem.snp.makeConstraints { make in
            make.height.left.right.equalTo(self.tripItem)
            make.top.equalTo(self.tripItem.snp.bottom).offset(CGFloat.GlobalItemSpacing)
        }
        
        temItem.snp.makeConstraints { make in
            make.height.equalTo(self.tripItem)
            make.right.left.equalTo(self.odoItem)
            make.top.equalTo(self.engineItem)
        }
        
        globeItem.snp.makeConstraints { make in
            make.height.left.right.equalTo(self.tripItem)
            make.top.equalTo(self.temItem.snp.bottom).offset(CGFloat.GlobalItemSpacing)
        }
        
        dashboardMusic.snp.makeConstraints { make in
            make.left.equalTo(self.tripItem)
            make.right.equalTo(self.odoItem)
            make.top.equalTo(self.globeItem.snp.bottom).offset(CGFloat.GlobalItemSpacing)
            make.height.greaterThanOrEqualTo(118)
            make.bottom.equalToSuperview().inset(CGFloat.kTabbarHeight_Total + CGFloat.GlobalItemSpacing)
        }
            
        if isFirstLoad {
            isFirstLoad.toggle()
            PTGCDManager.shared.delayOnMain(time: 1) { [weak self] in
                guard let self,
                      let tab = self.tabBarController as? PTMotoBaseTabbarController else { return }
                tab.dashBoardReload()
            }
        }
        
        pt_observerLanguage { [weak self] in
            guard let self, self.vcDidLoad else { return }
            guard PTDashboardConfig.shared.blueConnected else {
                self.resetDashboardPresentation()
                return
            }
                let latestData1 = PTBluetoothServerManager.shared.latestData1
                let latestData2 = PTBluetoothServerManager.shared.latestData2
                let latestData3 = PTBluetoothServerManager.shared.latestData3
                let unavailable = PTDashboardConfig.languageFunc(text: "ride_not_available")
                self.voltageLabel.modelSet = self.modelvoltageSet(
                    currentValue: latestData2?.batteryVolt ?? 0,
                    isAvailable: latestData2?.batteryAvailability.isAvailable ?? false
                )
                self.distToMaintenanceLabel.modelSet = self.distToMaintenancemodelSet(
                    max: PTDashboardConfig.shared.appShowMileage(PTMotorcycleGarageStore.shared.currentMaintenanceWarningDistanceKm),
                    current: PTDashboardConfig.shared.appShowMileage(Double(latestData3?.distToMaintenance ?? 0)),
                    isAvailable: latestData3?.maintenanceDistanceAvailability.isAvailable ?? false
                )
                
                self.tripItem.configure(systemIcon: UIImage(systemName: "point.topleft.down.to.point.bottomright.curvepath") ?? UIImage(),
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_little_trip"),
                                           value: latestData1?.tripAvailability.isAvailable == true
                                                ? "\(PTDashboardConfig.shared.appShowMileageValueString(latestData1?.tripKm ?? 0))\(PTDashboardConfig.shared.appShowUniLabel)"
                                                : unavailable)
                
                self.odoItem.configure(systemIcon: UIImage(systemName: "speedometer")!,
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_odo_trip"),
                                           value: latestData1?.odometerAvailability.isAvailable == true
                                                ? "\(PTDashboardConfig.shared.appShowMileageValueString(latestData1?.odoKm ?? 0))\(PTDashboardConfig.shared.appShowUniLabel)"
                                                : unavailable)
                
                var engineStatus = "-"
                if let engineStatusValue = latestData2?.engineStatus,
                   latestData2?.engineAvailability.isAvailable == true {
                    engineStatus = PTDashboardLabels.engineStatusLabel(raw: engineStatusValue)
                }
                self.engineItem.configure(systemIcon: UIImage(systemName: "engine.combustion") ?? UIImage(),
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_engine"),
                                           value: engineStatus)
                
                self.temItem.configure(systemIcon: UIImage(systemName: "thermometer") ?? UIImage(),
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_tem"),
                                           value: latestData2?.outsideTemperatureAvailability.isAvailable == true
                                                ? "\(latestData2?.outsideTempC ?? 0)°C"
                                                : unavailable)
                
                self.globeItem.configure(systemIcon: UIImage(.globe),
                                           iconColor: PTDashboardConfig.shared.appMainColor,
                                           title: PTDashboardConfig.languageFunc(text: "casa_card_lan"),
                                           value: latestData3?.languageAvailability.isAvailable == true
                                                ? latestData3?.languageType.getTypeName() ?? PTConfigLanguage.english.getTypeName()
                                                : unavailable)
        }
        
        setupDeveloperGesture()
        
        if !PTDashboardConfig.shared.blueConnected {
            PTMotion.shared.calibrateZeroPoint()
            PTTripManager.shared.handleConnect()
        }
    }
    
    func modelvoltageSet(currentValue: Double, isAvailable: Bool = true) -> PTMainProgressViewModel {
        let modelvoltage = PTMainProgressViewModel()
        modelvoltage.name = PTDashboardConfig.languageFunc(text: "casa_batt")
        modelvoltage.currentValue = currentValue
        modelvoltage.maxValue = 14.5
        modelvoltage.uni = "V"
        modelvoltage.isValueAvailable = isAvailable
        return modelvoltage
    }
    
    func distToMaintenancemodelSet(max: Double, current: Double, isAvailable: Bool = true) -> PTMainProgressViewModel {
        let distToMaintenancemodel = PTMainProgressViewModel()
        distToMaintenancemodel.name = PTDashboardConfig.languageFunc(text: "casa_dist_to_maintenance")
        distToMaintenancemodel.currentValue = current
        distToMaintenancemodel.maxValue = max
        distToMaintenancemodel.uni = PTDashboardConfig.shared.appShowUniLabel
        distToMaintenancemodel.isValueAvailable = isAvailable
        return distToMaintenancemodel
    }

    // EN: Clear live dashboard values without touching persisted garage history or parking data.
    // ES: Limpia los valores vivos del tablero sin tocar el historial persistido del garaje ni el estacionamiento.
    // 中文：清空仪表盘实时值，但不修改车库历史数据和停车数据。
    private func resetDashboardPresentation() {
        let reset = { [weak self] in
            guard let self else { return }
            let unavailable = PTDashboardConfig.languageFunc(text: "ride_not_available")
            // EN: Make the disconnect barrier synchronous before queued telemetry closures can run.
            // ES: Haz que la barrera de desconexión sea síncrona antes de ejecutar cierres de telemetría encolados.
            // 中文：在排队的遥测闭包执行前，同步建立断连屏障。
            PTDashboardConfig.shared.blueConnected = false
            self.infoState.resetDashboard()
            self.bleConnectStatusLabel.isSelected = false
            self.updateVehicleSummary()
            self.obdButton.stopLoading()
            self.vehicleTwinCard.reset()
            self.voltageLabel.modelSet = self.modelvoltageSet(currentValue: 0, isAvailable: false)
            self.distToMaintenanceLabel.modelSet = self.distToMaintenancemodelSet(
                max: PTDashboardConfig.shared.appShowMileage(PTMotorcycleGarageStore.shared.currentMaintenanceWarningDistanceKm),
                current: 0,
                isAvailable: false
            )
            self.fuelModelView.viewModel = nil
            self.fuelModelView.fuelTripModel = nil
            self.tripItem.configure(
                systemIcon: UIImage(systemName: "point.topleft.down.to.point.bottomright.curvepath") ?? UIImage(),
                iconColor: PTDashboardConfig.shared.appMainColor,
                title: PTDashboardConfig.languageFunc(text: "casa_card_little_trip"),
                value: unavailable
            )
            self.odoItem.configure(
                systemIcon: UIImage(systemName: "speedometer")!,
                iconColor: PTDashboardConfig.shared.appMainColor,
                title: PTDashboardConfig.languageFunc(text: "casa_card_odo_trip"),
                value: unavailable
            )
            self.engineItem.configure(
                systemIcon: UIImage(systemName: "engine.combustion") ?? UIImage(),
                iconColor: PTDashboardConfig.shared.appMainColor,
                title: PTDashboardConfig.languageFunc(text: "casa_card_engine"),
                value: unavailable
            )
            self.temItem.configure(
                systemIcon: UIImage(systemName: "thermometer") ?? UIImage(),
                iconColor: PTDashboardConfig.shared.appMainColor,
                title: PTDashboardConfig.languageFunc(text: "casa_card_tem"),
                value: unavailable
            )
            self.globeItem.configure(
                systemIcon: UIImage(.globe),
                iconColor: PTDashboardConfig.shared.appMainColor,
                title: PTDashboardConfig.languageFunc(text: "casa_card_lan"),
                value: unavailable
            )
            self.fuelModelView.dataProgress.barColor = PTDashboardConfig.shared.appMainColor
            self.voltageLabel.dataProgress.barColor = PTDashboardConfig.shared.appMainColor
            self.distToMaintenanceLabel.dataProgress.barColor = PTDashboardConfig.shared.appMainColor
            self.speedometer.progressColor = PTDashboardConfig.shared.appMainColor
            self.speedometer.needleColor = PTDashboardConfig.shared.appMainColor
            self.speedometerReversed.progressColor = PTDashboardConfig.shared.appMainColor
            self.speedometerReversed.needleColor = PTDashboardConfig.shared.appMainColor
            self.lightControl.resetForDisconnectedState()

            // EN: Keep OBD gauges alive if OBD is still the active source of live values.
            // ES: Conserva los indicadores OBD si OBD sigue siendo la fuente activa de valores en vivo.
            // 中文：如果 OBD 仍在线，保留 OBD 提供的实时仪表数据。
            if !PTMotoTelemetryManager.shared.isConnected {
                self.speedometer.resetForDisconnectedState()
                self.speedometerReversed.resetForDisconnectedState()
            }
        }
        if Thread.isMainThread {
            reset()
        } else {
            DispatchQueue.main.async(execute: reset)
        }
    }

    // EN: Replay only the current dashboard cache after returning to the screen.
    // ES: Reproduce solo la caché actual del tablero al volver a la pantalla.
    // 中文：返回页面时只回放当前仪表盘缓存，避免显示过期界面状态。
    private func syncDashboardPresentationFromCache() {
        guard PTDashboardConfig.shared.blueConnected else {
            resetDashboardPresentation()
            return
        }
        if let data1 = PTBluetoothServerManager.shared.latestData1 {
            handleMotorcycleData(data: data1)
        }
        if let data2 = PTBluetoothServerManager.shared.latestData2 {
            handleMotorcycleData(data: data2)
        }
        if let data3 = PTBluetoothServerManager.shared.latestData3 {
            handleMotorcycleData(data: data3)
        }
        if let control = PTBluetoothServerManager.shared.latestControl,
           !PTMotoTelemetryManager.shared.isConnected {
            handleMotorcycleData(data: control)
        }
    }
            
    // MARK: - 状态回调
    @objc func dashBoardReload() {
        PTGCDManager.shared.runOnMain {
            guard PTDashboardConfig.shared.blueConnected else {
                self.resetDashboardPresentation()
                return
            }
            let data3 = PTBluetoothServerManager.shared.latestData3
            self.distToMaintenanceLabel.modelSet = self.distToMaintenancemodelSet(
                max: PTDashboardConfig.shared.appShowMileage(PTMotorcycleGarageStore.shared.currentMaintenanceWarningDistanceKm),
                current: PTDashboardConfig.shared.appShowMileage(Double(data3?.distToMaintenance ?? 0)),
                isAvailable: data3?.maintenanceDistanceAvailability.isAvailable ?? false
            )
            self.speedometer.unitLabel.text = PTDashboardConfig.shared.appShowUniLabel
            self.speedometer.maxSpeed = PTDashboardConfig.shared.appUniIsMetric ? 180 : 110
            self.speedometer.progressColor = PTDashboardConfig.shared.appMainColor
            self.speedometer.needleColor = PTDashboardConfig.shared.appMainColor
            self.speedometerReversed.progressColor = PTDashboardConfig.shared.appMainColor
            self.speedometerReversed.needleColor = PTDashboardConfig.shared.appMainColor
            self.voltageLabel.dataProgress.barColor = PTDashboardConfig.shared.appMainColor
            self.distToMaintenanceLabel.dataProgress.barColor = PTDashboardConfig.shared.appMainColor
        }
    }
}

extension PTMotoInfoViewController {
    func vehicleTelemetryDidUpdate(_ snapshot: PTUnifiedVehicleTelemetrySnapshot) {
        guard isViewVisible else { return }
        vehicleTwinCard.update(
            snapshot: PTVehicleTwinStateMapper.make(
                unified: snapshot,
                connection: PTVehicleConnectivityCoordinator.shared.snapshot,
                control: PTVehicleConnectivityCoordinator.shared.snapshot.dashboard.state == .connected
                    ? PTBluetoothServerManager.shared.latestControl
                    : nil
            )
        )
        let projection = PTVehicleTelemetryProjections.dashboard(from: snapshot)
        if let speed = projection.speedKmh {
            infoState.speedKmh = speed
            infoState.dataSource = projection.value(for: .speed)?.source.rawValue ?? "unified"
            infoState.lastUpdateAt = snapshot.updatedAt
            speedometer.updateSpeed(
                CGFloat(PTDashboardConfig.shared.appShowMileage(speed)),
                animated: snapshot.mode == .live
            )
        } else if infoState.speedKmh != nil {
            // EN: Clear stale speed without turning unavailable into a numeric zero in the model.
            // ES: Limpia la velocidad obsoleta sin convertir la ausencia en cero numérico en el modelo.
            // 中文：清除过期车速，模型中不把不可用误写成数字零。
            infoState.speedKmh = nil
            speedometer.updateSpeed(0, animated: false)
        }
    }
}

extension PTMotoInfoViewController {

    private func setupDeveloperGesture() {
        // 创建长按手势识别器，绑定触发事件
        let longPressGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleDeveloperGesture(_:)))
        
        // 🚨 核心配置 1：强制要求 4 根手指同时按下
        longPressGesture.numberOfTouchesRequired = 4
        
        // 🚨 核心配置 2：至少长按 1.5 秒才会触发，完美避开日常操作
        longPressGesture.minimumPressDuration = 1.5
        
        // 将手势添加到最底层的 view 上
        view.addGestureRecognizer(longPressGesture)
    }
    
    @objc private func handleDeveloperGesture(_ gesture: UILongPressGestureRecognizer) {
        // UILongPressGestureRecognizer 在其生命周期内会触发多次（began, changed, ended 等）
        // 我们只需要在它刚判定成功 (.began) 时执行一次即可
        if gesture.state == .began {
            PTLogger.debug("developer.presentation.requested", category: .ui)
            
            // 给出厚重的物理震动反馈 (Heavy 级别能穿透机车手套的触感)
            let impact = UIImpactFeedbackGenerator(style: .heavy)
            impact.prepare()
            impact.impactOccurred()
            
            // 调用嗅探器的纯动画展示方法
            if !PTMotoUserDefaultStruct.BleTestDataGet {
                if let scene = PTWindowSceneDelegate.sceneDelegate() as? SceneDelegate {
                    scene.showDeveloperSniffer()
                    PTMotoUserDefaultStruct.BleTestDataGet = true
                }
            }
        }
    }
}

extension PTMotoInfoViewController {
    func showWahtsnews() {
        let showOption:PTWhatsNewsPresentationOption = .always
        if PTWhatsNews.shouldPresent(with: showOption) {
            self.showWhatNews()
        }
    }
    
    func showWhatNews() {
        let titleItem = PTWhatsNewsTitleItem(title: PTDashboardConfig.languageFunc(text: "Whats news!!!!!!!!!!"))
        let welcomeString = PTDashboardConfig.languageFunc(text: "Welcome to \(kAppName!)")
        let item1 = PTWhatsNewsItem()
        item1.newsImage = "🎉".emojiToImage(emojiFont: .appfont(size: 34))
        item1.title = welcomeString
        
        let item2 = PTWhatsNewsItem()
        item2.newsImage = "🏍️".emojiToImage(emojiFont: .appfont(size: 34))
        item2.title = "Moto"
        item2.subTitle = "The same regular functions as the official APP"
        
        let item3 = PTWhatsNewsItem()
        item3.newsImage = "🗺️".emojiToImage(emojiFont: .appfont(size: 34))
        item3.title = "Navigation"
        item3.subTitle = "Replace the official APP's navigation with the brand-new navigation SDK."
        
        let item4 = PTWhatsNewsItem()
        item4.newsImage = "📈".emojiToImage(emojiFont: .appfont(size: 34))
        item4.title = "Data"
        item4.subTitle = "Collect the riding data of motorcycles and present it in a visual form. And it will also be synchronized to one's own iCloud."
        
        let item5 = PTWhatsNewsItem()
        item5.newsImage = "📞".emojiToImage(emojiFont: .appfont(size: 34))
        item5.title = "PTT"
        item5.subTitle = "When there are other car enthusiasts traveling with you and also using the app, and if there is no signal in your area, you can use the PTT function to communicate."


        let iKnowItem = PTWhatsNewsIKnowItem(title:PTDashboardConfig.languageFunc(text: "I Known"))
        let view = PTWhatsNewsViewController(titleItem: titleItem,iKnowItem: iKnowItem,newsItem: [item1,item2,item3,item4,item5])
        view.whatsNewsShow(vc: self)
        view.iKnowTapHandler = { }
    }
}

extension PTMotoInfoViewController:PTMotoTelemetryDelegate {
    func telemetryManager(_ manager: PTMotoTelemetryManager, didChangeConnectionState isConnected: Bool) {
        PTGCDManager.shared.runOnMain {
            guard self.isViewVisible else { return }
            self.infoState.obdConnected = isConnected
            self.updateVehicleSummary()
            // EN: CAN capture is an explicit developer action; connecting OBD must not start it implicitly.
            // ES: La captura CAN es una acción explícita del desarrollador; conectar OBD no debe iniciarla implícitamente.
            // 中文：CAN 抓包必须由开发者明确操作，连接 OBD 不再隐式启动抓包。
            if !isConnected,
               !PTDashboardConfig.shared.blueConnected {
                self.speedometer.resetForDisconnectedState()
                self.speedometerReversed.resetForDisconnectedState()
            }
            self.obdButton.isSelected = isConnected
            self.obdButton.stopLoading()
        }
    }
    
    func telemetryManager(_ manager: PTMotoTelemetryManager, didUpdateMeasurements measurements: [String: Any]) {
        PTGCDManager.shared.runOnMain {
            guard self.isViewVisible else { return }
            if let rpm = measurements[OBDCommand.mode1(.rpm).properties.command] as? Double {
                self.infoState.engineRpm = rpm
                self.speedometerReversed.updateSpeed(CGFloat(rpm))
                self.speedometerReversed.applyShiftLightLogic(currentRpm: Int(rpm))
            }
        }
    }
    
    func telemetryManager(_ manager: PTMotoTelemetryManager, didDiscoverSupportedCommands commands: [String]) { }
}

extension PTMotoInfoViewController:PTMotionDelegate {
    func motionManager(_ manager: PooTools.PTMotion, didUpdateData data: PooTools.PTMotionData) { }
    
    func motionManager(_ manager: PTMotion, didChangeDataSource source: PTMotionDataSource) {
        let isAirPods: Bool
        switch source {
        case .iphone:
            isAirPods = false
        case .airpods:
            isAirPods = true
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.motionDeviceButton.isSelected = isAirPods
            }
        }
    }
}

extension PTMotoInfoViewController:UITextFieldDelegate {}
