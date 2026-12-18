//
//  PTVehicleTwinViewController.swift
//  CrazyDashboard
//
//  EN: Full-screen UIKit presentation of the read-only XP400 2D/3D Digital Twin.
//  ES: Presentación UIKit a pantalla completa del Digital Twin 2D/3D de XP400 de solo lectura.
//  中文：只读 XP400 2D/3D 数字孪生的全屏 UIKit 页面。
//

import UIKit
import UniformTypeIdentifiers
import PooTools
import SnapKit

@MainActor
final class PTVehicleTwinViewController: PTMotoBaseViewController, UIDocumentPickerDelegate {
    private let store = PTVehicleTwinStore()
    private let twin2DView = PTXP400TwinView()
    private let twin3DView = PTXP400Twin3DView()
    private let twinContainer = UIView()
    private let statusLabel = UILabel()
    private let freshnessLabel = UILabel()
    private let modeHintLabel = UILabel()
    private let displayModeControl = UISegmentedControl()
    private let cameraControl = UISegmentedControl()
    private let metricsStack = UIStackView()
    private var metricLabels: [String: (title: UILabel, value: UILabel)] = [:]
    private var metricRows: [UIStackView] = []
    private var navigationTop: Constraint?
    private var lastNavigationInset: CGFloat?
    private var isPresentingTwin = false
    private var roadImpactHideTask: Task<Void, Never>?
    private let healthSummaryLabel = UILabel()
    private let roadSurfaceLabel = UILabel()
    private let intelligenceSummaryLabel = UILabel()
    private let intelligenceSummaryRequestOwner = UUID()
    private var intelligenceRequestVehicleID: UUID?
    private var intelligenceRequestGeneration: UInt64 = 0
    private var displayedIntelligenceVehicleID: UUID?
    private var displayedIntelligenceSummary: PTVehicleIntelligenceSummary?

    private var selectedMode: PTVehicleTwinDisplayMode = .automatic
    private var currentSnapshot = PTVehicleTwinSnapshot.empty
    private var replaySource: PTReplayVehicleStateSource?
    private enum TraceSelection: Equatable { case replay, inspect }
    private var traceSelection: TraceSelection = .replay
    private weak var tracePicker: UIDocumentPickerViewController?
    private var traceLoadTask: Task<Void, Never>?
    private var traceLoadGeneration: UInt64 = 0
    private var roadSurfaceImpactID: UUID?
    private let dashboardEngineOwner = UUID()
    private let dashboardContextEngine = PTDashboardContextEngine.shared
    private let dashboardThemeEngine = PTDashboardThemeEngine.shared

    lazy var stopButton:PTBaseButton = {
        let view = PTBaseButton(type:.custom)
        view.setImage(UIImage(.stop.fill).withTintColor(.white, renderingMode: .alwaysOriginal), for: .normal)
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.addActionHandlers(handler: { [weak self] _ in
            self?.stopReplayTapped()
        })
        return view
    }()
    
    lazy var importButton:PTBaseButton = {
        let view = PTBaseButton(type:.custom)
        view.setImage(UIImage(.square.andArrowDownFill).withTintColor(.white, renderingMode: .alwaysOriginal), for: .normal)
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.menu = UIMenu(children: [
            UIAction(title: PTTraceInspectionCopy.text("导入并回放", "匯入並回放", "Import and replay", "Importar y reproducir"),
                     image: UIImage(systemName: "play.fill")) { [weak self] _ in
                self?.chooseTrace(.replay)
            },
            UIAction(title: PTTraceInspectionCopy.text("离线查看摘要", "離線檢視摘要", "Inspect offline summary", "Ver resumen sin conexión"),
                     image: UIImage(systemName: "list.bullet.rectangle")) { [weak self] _ in
                self?.chooseTrace(.inspect)
            }
        ])
        view.showsMenuAsPrimaryAction = true
        view.accessibilityLabel = "CrazyTrace"
        return view
    }()
    
    override func viewDidLoad() {
        super.viewDidLoad()
        pt_Title = PTDashboardConfig.languageFunc(text: "Vehicle Twin")
        selectedMode = PTVehicleTwinDisplayPreferences.shared.mode
        setupUI()
        PTVehicleHealthRepository.shared.start()
        PTRoadSurfaceRepository.shared.start()
        PTVehicleIntelligenceRepository.shared.start()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(healthRepositoryDidChange),
            name: PTVehicleHealthRepository.didChange,
            object: PTVehicleHealthRepository.shared
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(roadSurfaceImpactDidDetect(_:)),
            name: PTRoadSurfaceRepository.impactDidDetect,
            object: PTRoadSurfaceRepository.shared
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dashboardContextDidChange(_:)),
            name: PTDashboardContextEngine.didChange,
            object: dashboardContextEngine
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dashboardThemeDidChange(_:)),
            name: PTDashboardThemeEngine.didChange,
            object: dashboardThemeEngine
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(vehicleIntelligenceDidChange),
            name: PTVehicleIntelligenceRepository.didChange,
            object: PTVehicleIntelligenceRepository.shared
        )
        store.onChange = { [weak self] snapshot in
            self?.render(snapshot)
        }
        render(store.snapshot)
        applyDashboardContext(dashboardContextEngine.snapshot)
        applyDashboardTheme(dashboardThemeEngine.tokens)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        dashboardContextEngine.acquire(owner: dashboardEngineOwner)
        dashboardThemeEngine.acquire(owner: dashboardEngineOwner)
        applyDashboardContext(dashboardContextEngine.snapshot)
        applyDashboardTheme(dashboardThemeEngine.tokens)
        isPresentingTwin = true
        store.start()
        store.refresh()
        render(store.snapshot)
        setCustomRightButtons(buttons: [importButton,stopButton], buttonSpacing: CGFloat.GlobalItemSpacing)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isPresentingTwin = false
        intelligenceRequestGeneration &+= 1
        intelligenceRequestVehicleID = nil
        PTVehicleIntelligenceRepository.shared.cancelSummaryRequest(owner: intelligenceSummaryRequestOwner)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            cancelTraceLoad()
            tracePicker = nil
        }
        twin3DView.setPresentationActive(false)
        roadImpactHideTask?.cancel()
        roadImpactHideTask = nil
        roadSurfaceImpactID = nil
        roadSurfaceLabel.isHidden = true
        dashboardContextEngine.release(owner: dashboardEngineOwner)
        dashboardThemeEngine.release(owner: dashboardEngineOwner)
        store.stop()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let navigationController,
           let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController) {
            let target = max(inset, view.safeAreaInsets.top)
            if lastNavigationInset.map({ abs($0 - target) > 0.5 }) ?? true {
                lastNavigationInset = target
                navigationTop?.update(inset: target)
            }
        }
        let vertical = traitCollection.preferredContentSizeCategory.isAccessibilityCategory || view.bounds.width < 340
        for row in metricRows {
            let axis: NSLayoutConstraint.Axis = vertical ? .vertical : .horizontal
            if row.axis != axis {
                row.axis = axis
                row.alignment = vertical ? .fill : .center
                if let value = row.arrangedSubviews.last as? UILabel {
                    value.textAlignment = vertical ? .natural : .right
                }
            }
        }
    }

    override func handleMotorcycleDisconnect() {
        super.handleMotorcycleDisconnect()
        store.refresh()
    }

    override func handleMotorcycleConnect() {
        super.handleMotorcycleConnect()
        store.refresh()
    }

    private func setupUI() {
        view.backgroundColor = .black

        statusLabel.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .appfont(size: 15, bold: true))
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .white
        statusLabel.numberOfLines = 0
        freshnessLabel.font = .preferredFont(forTextStyle: .caption1)
        freshnessLabel.adjustsFontForContentSizeCategory = true
        freshnessLabel.numberOfLines = 0
        freshnessLabel.textColor = .lightGray

        let header = UIStackView(arrangedSubviews: [statusLabel, freshnessLabel])
        header.axis = .vertical
        header.spacing = 4

        displayModeControl.removeAllSegments()
        PTVehicleTwinDisplayMode.allCases.enumerated().forEach { index, mode in
            displayModeControl.insertSegment(
                withTitle: PTVehicleTwinCopy.text(mode.localizationKey),
                at: index,
                animated: false
            )
        }
        displayModeControl.selectedSegmentIndex = index(for: selectedMode)
        displayModeControl.selectedSegmentTintColor = PTDashboardConfig.shared.appMainColor
        displayModeControl.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .normal)
        displayModeControl.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        displayModeControl.addTarget(self, action: #selector(displayModeChanged), for: .valueChanged)

        cameraControl.removeAllSegments()
        PTVehicleTwin3DCameraPreset.allCases.enumerated().forEach { index, preset in
            cameraControl.insertSegment(
                withTitle: PTVehicleTwinCopy.text(preset.localizationKey),
                at: index,
                animated: false
            )
        }
        cameraControl.selectedSegmentIndex = index(for: .follow)
        cameraControl.selectedSegmentTintColor = PTDashboardConfig.shared.appMainColor
        cameraControl.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .normal)
        cameraControl.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        cameraControl.addTarget(self, action: #selector(cameraChanged), for: .valueChanged)

        modeHintLabel.font = .preferredFont(forTextStyle: .caption2)
        modeHintLabel.adjustsFontForContentSizeCategory = true
        modeHintLabel.textColor = .systemOrange
        modeHintLabel.numberOfLines = 0

        twin2DView.backgroundColor = UIColor(white: 0.08, alpha: 1)
        twin2DView.layer.cornerRadius = 18

        twin3DView.setPresentationActive(false)
        twin3DView.onFallbackSuggested = { [weak self] reason in
            self?.modeHintLabel.text = PTVehicleTwinCopy.text(reason.localizationKey)
        }

        twinContainer.backgroundColor = UIColor(white: 0.08, alpha: 1)
        twinContainer.layer.cornerRadius = 18
        twinContainer.clipsToBounds = true
        twinContainer.addSubview(twin2DView)
        twinContainer.addSubview(twin3DView)
        twin2DView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        twin3DView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        metricsStack.axis = .vertical
        metricsStack.spacing = 8
        metricsStack.distribution = .fill

        healthSummaryLabel.font = .preferredFont(forTextStyle: .footnote)
        healthSummaryLabel.adjustsFontForContentSizeCategory = true
        healthSummaryLabel.textColor = .systemGray2
        healthSummaryLabel.numberOfLines = 0

        roadSurfaceLabel.font = .preferredFont(forTextStyle: .headline)
        roadSurfaceLabel.adjustsFontForContentSizeCategory = true
        roadSurfaceLabel.textColor = .systemOrange
        roadSurfaceLabel.numberOfLines = 0
        roadSurfaceLabel.isHidden = true

        intelligenceSummaryLabel.font = .preferredFont(forTextStyle: .footnote)
        intelligenceSummaryLabel.adjustsFontForContentSizeCategory = true
        intelligenceSummaryLabel.textColor = .systemGray2
        intelligenceSummaryLabel.numberOfLines = 0

        let scrollView = UIScrollView()
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        let contentView = UIView()
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)
        contentView.addSubview(header)
        contentView.addSubview(displayModeControl)
        contentView.addSubview(cameraControl)
        contentView.addSubview(modeHintLabel)
        contentView.addSubview(twinContainer)
        contentView.addSubview(metricsStack)
        contentView.addSubview(healthSummaryLabel)
        contentView.addSubview(roadSurfaceLabel)
        contentView.addSubview(intelligenceSummaryLabel)

        scrollView.snp.makeConstraints { make in
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide)
            navigationTop = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom)
        }
        contentView.snp.makeConstraints { make in
            make.edges.equalTo(scrollView.contentLayoutGuide)
            make.width.equalTo(scrollView.frameLayoutGuide)
        }
        header.snp.makeConstraints { make in
            make.top.left.right.equalToSuperview().inset(16)
        }
        displayModeControl.snp.makeConstraints { make in
            make.top.equalTo(header.snp.bottom).offset(12)
            make.left.right.equalToSuperview().inset(16)
            make.height.greaterThanOrEqualTo(44)
        }
        cameraControl.snp.makeConstraints { make in
            make.top.equalTo(displayModeControl.snp.bottom).offset(8)
            make.left.right.equalTo(displayModeControl)
            make.height.greaterThanOrEqualTo(44)
        }
        modeHintLabel.snp.makeConstraints { make in
            make.top.equalTo(cameraControl.snp.bottom).offset(5)
            make.left.right.equalTo(displayModeControl)
        }
        twinContainer.snp.makeConstraints { make in
            make.top.equalTo(modeHintLabel.snp.bottom).offset(8)
            make.left.right.equalToSuperview().inset(16)
            make.height.equalTo(280)
        }
        metricsStack.snp.makeConstraints { make in
            make.top.equalTo(twinContainer.snp.bottom).offset(14)
            make.left.right.equalToSuperview().inset(16)
        }
        healthSummaryLabel.snp.makeConstraints { make in
            make.top.equalTo(metricsStack.snp.bottom).offset(12)
            make.left.right.equalTo(metricsStack)
        }
        roadSurfaceLabel.snp.makeConstraints { make in
            make.top.equalTo(healthSummaryLabel.snp.bottom).offset(8)
            make.left.right.equalTo(metricsStack)
        }
        intelligenceSummaryLabel.snp.makeConstraints { make in
            make.top.equalTo(roadSurfaceLabel.snp.bottom).offset(8)
            make.left.right.equalTo(metricsStack)
            make.bottom.equalToSuperview().inset(24)
        }
        rebuildMetricRows()
    }

    @objc private func displayModeChanged() {
        guard displayModeControl.selectedSegmentIndex >= 0,
              displayModeControl.selectedSegmentIndex < PTVehicleTwinDisplayMode.allCases.count else { return }
        selectedMode = PTVehicleTwinDisplayMode.allCases[displayModeControl.selectedSegmentIndex]
        PTVehicleTwinDisplayPreferences.shared.mode = selectedMode
        render(currentSnapshot)
    }

    @objc private func cameraChanged() {
        guard cameraControl.selectedSegmentIndex >= 0,
              cameraControl.selectedSegmentIndex < PTVehicleTwin3DCameraPreset.allCases.count else { return }
        let preset = PTVehicleTwin3DCameraPreset.allCases[cameraControl.selectedSegmentIndex]
        twin3DView.setCameraPreset(preset)
    }

    @objc private func healthRepositoryDidChange() {
        refreshHealthSummary()
        refreshVehicleIntelligenceSummary()
    }

    @objc private func vehicleIntelligenceDidChange() {
        refreshVehicleIntelligenceSummary()
    }

    @objc private func dashboardContextDidChange(_ notification: Notification) {
        guard let snapshot = notification.userInfo?["snapshot"] as? PTDashboardContextSnapshot else { return }
        applyDashboardContext(snapshot)
    }

    @objc private func dashboardThemeDidChange(_ notification: Notification) {
        guard let tokens = notification.userInfo?["tokens"] as? PTDashboardThemeTokens else { return }
        applyDashboardTheme(tokens)
    }

    // EN: Twin theme changes stay below vehicle-state semantics and warning presentation.
    // ES: Los cambios de tema del Twin quedan por debajo de la semántica del vehículo y las alertas.
    // 中文：Twin 主题变化始终低于车辆状态语义和警告展示。
    private func applyDashboardTheme(_ tokens: PTDashboardThemeTokens) {
        twin2DView.applyDashboardTheme(tokens)
        twin3DView.applyDashboardTheme(tokens)
        if twinContainer.backgroundColor != tokens.backgroundColor {
            twinContainer.backgroundColor = tokens.backgroundColor
        }
    }

    // EN: Twin remains visible while its size and emphasis follow the shared dashboard policy.
    // ES: El Twin permanece visible mientras su tamaño y énfasis siguen la política común del tablero.
    // 中文：Twin 始终保留，只根据统一仪表盘策略调整尺寸和强调程度。
    private func applyDashboardContext(_ snapshot: PTDashboardContextSnapshot) {
        let presentation = snapshot.presentation(for: .vehicleTwin)
        twin2DView.applyDashboardPresentation(presentation)
        twin3DView.applyDashboardPresentation(presentation)
        let healthPresentation = snapshot.presentation(for: .health)
        if healthSummaryLabel.isHidden == healthPresentation.isVisible {
            healthSummaryLabel.isHidden = !healthPresentation.isVisible
        }
        let alpha: CGFloat = presentation.isEmphasized ? 1 : 0.96
        if twinContainer.alpha != alpha { twinContainer.alpha = alpha }
        let label = "Vehicle Twin · \(snapshot.primaryContext.rawValue)"
        if twinContainer.accessibilityLabel != label { twinContainer.accessibilityLabel = label }
    }

    // EN: Show the latest read-only road impact briefly without opening a vehicle command path.
    // ES: Muestra brevemente el último impacto de carretera de solo lectura sin abrir comandos del vehículo.
    // 中文：短暂显示最新的只读道路冲击提示，不会打开任何车辆指令通道。
    @objc private func roadSurfaceImpactDidDetect(_ notification: Notification) {
        guard isPresentingTwin, let segment = notification.userInfo?["segment"] as? PTRoadSurfaceSegment else { return }
        roadImpactHideTask?.cancel()
        roadSurfaceImpactID = segment.id
        roadSurfaceLabel.text = "\(PTDashboardConfig.languageFunc(text: "road_surface_impact")) · \(String(format: "%.2f G", segment.maxVerticalImpactG))"
        roadSurfaceLabel.isHidden = false
        let expectedID = segment.id
        roadImpactHideTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, self.isPresentingTwin, self.roadSurfaceImpactID == expectedID else { return }
            self.roadSurfaceLabel.isHidden = true
            self.roadImpactHideTask = nil
        }
    }

    // EN: Importing a trace only feeds the existing replay bridge; it never opens BLE or OBD.
    // ES: Importar una traza solo alimenta el puente de reproducción existente; nunca abre BLE ni OBD.
    // 中文：导入 Trace 只进入现有回放桥接器，不会打开 BLE 或 OBD。
    private func chooseTrace(_ selection: TraceSelection) {
        guard isPresentingTwin, traceLoadTask == nil, presentedViewController == nil,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
        let traceType = UTType(filenameExtension: "crazytrace") ?? .package
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: selection == .replay ? [traceType, .data] : [traceType, .folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        traceSelection = selection
        tracePicker = picker
        present(picker, animated: true)
    }

    @MainActor deinit {
        PTVehicleIntelligenceRepository.shared.cancelSummaryRequest(owner: intelligenceSummaryRequestOwner)
        traceLoadTask?.cancel()
        roadImpactHideTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    private func cancelTraceLoad() {
        traceLoadGeneration &+= 1
        traceLoadTask?.cancel()
        traceLoadTask = nil
    }

    @objc private func stopReplayTapped() {
        cancelTraceLoad()
        replaySource?.stop()
        replaySource = nil
        store.refresh()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if tracePicker === controller { tracePicker = nil }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard tracePicker === controller, let url = urls.first,
              let navigationController, navigationController.topViewController === self else { return }
        tracePicker = nil
        if traceSelection == .inspect {
            let inspector = PTTraceSummaryViewController(url: url)
            // The picker can still be completing its dismissal when the
            // delegate fires. Transition only through this page's owner.
            let presentSummary = { [weak self, weak navigationController] in
                guard let self, let navigationController,
                      navigationController.topViewController === self,
                      self.viewIfLoaded?.window != nil,
                      self.presentedViewController == nil else { return }
                navigationController.pushViewController(inspector, animated: true)
            }
            if presentedViewController === controller {
                controller.dismiss(animated: true, completion: presentSummary)
            } else if let transition = controller.transitionCoordinator, transition.isAnimated {
                transition.animate(alongsideTransition: nil) { _ in presentSummary() }
            } else {
                presentSummary()
            }
            return
        }
        cancelTraceLoad()
        let generation = traceLoadGeneration
        traceLoadTask = Task { @MainActor [weak self] in
            defer {
                if self?.traceLoadGeneration == generation { self?.traceLoadTask = nil }
            }
            do {
                let document = try await PTCrazyTraceRecorder.loadForInspection(from: url)
                guard !Task.isCancelled, let self, self.traceLoadGeneration == generation,
                      self.navigationController?.topViewController === self,
                      self.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
                let source = PTReplayVehicleStateSource(document: document)
                self.replaySource = source
                source.start()
            } catch {
                guard !Task.isCancelled, let self, self.traceLoadGeneration == generation,
                      self.navigationController?.topViewController === self,
                      self.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
                      self.presentedViewController == nil else { return }
                self.showReplayError(error)
            }
        }
    }

    private func showReplayError(_ error: Error) {
        let alert = UIAlertController(
            title: PTDashboardConfig.languageFunc(text: "Replay Error"),
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "button_confirm"),
            style: .default
        ))
        present(alert, animated: true)
    }

    private func render(_ snapshot: PTVehicleTwinSnapshot) {
        currentSnapshot = snapshot
        guard isPresentingTwin else { return }
        let signpost = PTPerformanceMonitor.shared.begin("TwinPresentation")
        defer { PTPerformanceMonitor.shared.end("TwinPresentation", identifier: signpost) }
        twin3DView.refreshFallbackState()

        let effectiveMode: PTVehicleTwinDisplayMode = selectedMode == .twoD || twin3DView.shouldFallbackTo2D
            ? .twoD
            : .threeD
        if effectiveMode == .threeD {
            twin3DView.isHidden = false
            twin2DView.isHidden = true
            twin3DView.setPresentationActive(true)
            twin3DView.update(snapshot: snapshot)
        } else {
            twin3DView.setPresentationActive(false)
            twin3DView.isHidden = true
            twin2DView.isHidden = false
            twin2DView.update(snapshot: snapshot)
        }
        let hideCamera = effectiveMode != .threeD
        if cameraControl.isHidden != hideCamera { cameraControl.isHidden = hideCamera }
        let modeHint: String
        if effectiveMode == .twoD,
           selectedMode != .twoD,
           let reason = twin3DView.fallbackReason {
            modeHint = PTVehicleTwinCopy.text(reason.localizationKey)
        } else if selectedMode == .twoD {
            modeHint = PTVehicleTwinCopy.text(.modeTwoD)
        } else {
            modeHint = ""
        }
        setText(modeHintLabel, modeHint)

        let dashboard = snapshot.dashboardConnected
            ? PTDashboardConfig.languageFunc(text: "Dashboard") + " " + PTDashboardConfig.languageFunc(text: "connect_success")
            : PTDashboardConfig.languageFunc(text: "Dashboard") + " " + PTDashboardConfig.languageFunc(text: "ride_not_available")
        let obd = snapshot.obdConnected
            ? "OBD " + PTDashboardConfig.languageFunc(text: "connect_success")
            : "OBD " + PTDashboardConfig.languageFunc(text: "ride_not_available")
        let status = "\(dashboard) · \(obd)"
        if statusLabel.text != status { statusLabel.text = status }
        let freshness = "\(PTDashboardConfig.languageFunc(text: "State")): \(freshnessText(snapshot.freshness))"
        if freshnessLabel.text != freshness { freshnessLabel.text = freshness }
        rebuildMetricRows(snapshot: snapshot)
        refreshHealthSummary()
        refreshVehicleIntelligenceSummary()
    }

    // EN: The health summary is auxiliary context and never replaces live twin metrics.
    // ES: El resumen de salud es contexto auxiliar y nunca sustituye las métricas vivas del gemelo.
    // 中文：健康摘要只是辅助信息，不会替换数字孪生的实时指标。
    private func refreshHealthSummary() {
        guard let vehicleID = PTVehicleConnectivityCoordinator.shared.dashboardGarageVehicleID
                ?? PTMotorcycleGarageStore.shared.selectedVehicleID else {
            setText(healthSummaryLabel, PTDashboardConfig.languageFunc(text: "Unavailable"))
            return
        }
        let summary = PTVehicleHealthRepository.shared.summary(for: vehicleID, includeSynthetic: true)
        let battery = summary.battery.latest.map { String(format: "%.2f V", $0) } ?? "--"
        let dtc = summary.latestConfirmedDTCCount.map(String.init) ?? "--"
        let maintenance = summary.latestMaintenanceDistanceKm.map {
            "\(String(format: "%.0f", $0)) \(PTDashboardConfig.shared.appShowUniLabel)"
        } ?? "--"
        let ride = summary.lastRideDistanceKm.map {
            "\(String(format: "%.1f", $0)) \(PTDashboardConfig.shared.appShowUniLabel)"
        } ?? "--"
        setText(healthSummaryLabel, [
            "\(PTDashboardConfig.languageFunc(text: "vehicle_health_timeline")) · \(freshnessText(currentSnapshot.freshness))",
            "\(PTDashboardConfig.languageFunc(text: "obd_diagnostic_battery")): \(battery)  ·  DTC: \(dtc)",
            "\(PTDashboardConfig.languageFunc(text: "garage_maintenance")): \(maintenance)  ·  \(PTDashboardConfig.languageFunc(text: "ride_analysis_history")): \(ride)"
        ].joined(separator: "\n"))
    }

    private func setText(_ label: UILabel, _ text: String) {
        if label.text != text { label.text = text }
    }

    // EN: The Twin receives concise, evidence-backed context without turning the renderer into a fault animation.
    // ES: El Twin recibe contexto breve y respaldado por evidencia sin convertir el renderizador en una animación de avería.
    // 中文：Twin 只接收简洁且有证据的上下文，不把渲染器变成故障动画。
    private func refreshVehicleIntelligenceSummary() {
        guard isPresentingTwin else { return }
        guard let vehicleID = PTVehicleConnectivityCoordinator.shared.dashboardGarageVehicleID
                ?? PTMotorcycleGarageStore.shared.selectedVehicleID else {
            intelligenceRequestGeneration &+= 1
            intelligenceRequestVehicleID = nil
            PTVehicleIntelligenceRepository.shared.cancelSummaryRequest(owner: intelligenceSummaryRequestOwner)
            displayedIntelligenceVehicleID = nil
            displayedIntelligenceSummary = nil
            setText(intelligenceSummaryLabel, PTDashboardConfig.languageFunc(text: "vehicle_intelligence_no_evidence"))
            return
        }

        let repository = PTVehicleIntelligenceRepository.shared
        if let cached = repository.cachedSummary(for: vehicleID) {
            repository.cancelSummaryRequest(owner: intelligenceSummaryRequestOwner)
            intelligenceRequestGeneration &+= 1
            intelligenceRequestVehicleID = nil
            applyVehicleIntelligenceSummary(cached, vehicleID: vehicleID)
            return
        }

        if displayedIntelligenceVehicleID != vehicleID {
            displayedIntelligenceVehicleID = nil
            displayedIntelligenceSummary = nil
            setText(intelligenceSummaryLabel, PTDashboardConfig.languageFunc(text: "vehicle_intelligence_no_evidence"))
        } else if displayedIntelligenceSummary?.insights.contains(where: {
            $0.expiresAt.map { $0 <= Date() } == true
        }) == true {
            displayedIntelligenceVehicleID = nil
            displayedIntelligenceSummary = nil
            setText(intelligenceSummaryLabel, PTDashboardConfig.languageFunc(text: "vehicle_intelligence_no_evidence"))
        }

        if let requestedVehicleID = intelligenceRequestVehicleID,
           requestedVehicleID != vehicleID {
            repository.cancelSummaryRequest(owner: intelligenceSummaryRequestOwner)
            intelligenceRequestVehicleID = nil
        }
        guard intelligenceRequestVehicleID != vehicleID else { return }
        intelligenceRequestGeneration &+= 1
        let requestGeneration = intelligenceRequestGeneration
        intelligenceRequestVehicleID = vehicleID
        repository.requestSummary(
            for: vehicleID,
            owner: intelligenceSummaryRequestOwner
        ) { [weak self] summary in
            guard let self,
                  self.intelligenceRequestGeneration == requestGeneration,
                  self.intelligenceRequestVehicleID == vehicleID else { return }
            self.intelligenceRequestVehicleID = nil
            let currentVehicleID = PTVehicleConnectivityCoordinator.shared.dashboardGarageVehicleID
                ?? PTMotorcycleGarageStore.shared.selectedVehicleID
            guard self.isPresentingTwin, currentVehicleID == vehicleID else { return }
            self.applyVehicleIntelligenceSummary(summary, vehicleID: vehicleID)
        }
    }

    private func applyVehicleIntelligenceSummary(
        _ summary: PTVehicleIntelligenceSummary?,
        vehicleID: UUID
    ) {
        guard let summary else {
            displayedIntelligenceVehicleID = nil
            displayedIntelligenceSummary = nil
            setText(intelligenceSummaryLabel, PTDashboardConfig.languageFunc(text: "vehicle_intelligence_no_evidence"))
            return
        }
        guard displayedIntelligenceVehicleID != vehicleID || displayedIntelligenceSummary != summary else {
            return
        }
        displayedIntelligenceVehicleID = vehicleID
        displayedIntelligenceSummary = summary

        let presentation = PTVehicleTwinIntelligenceAdapter.make(from: summary)
        let title = PTDashboardConfig.languageFunc(text: "vehicle_intelligence_summary")
        let state = PTDashboardConfig.languageFunc(text: intelligenceStateKey(presentation.state))
        var lines = ["\(title) · \(state)"]
        if presentation.evidenceCount > 0 {
            lines.append("\(PTDashboardConfig.languageFunc(text: "vehicle_intelligence_evidence")): \(presentation.evidenceCount)")
        }
        if let remaining = presentation.maintenanceRemainingKm,
           !presentation.insights.contains(where: { $0.kind == .maintenance }) {
            let maintenanceTitle = PTDashboardConfig.languageFunc(text: "garage_maintenance")
            if remaining <= 0 {
                lines.append("\(maintenanceTitle): \(PTDashboardConfig.languageFunc(text: "maintenance_need_msg"))")
            } else {
                let distance = PTDashboardConfig.shared.appShowMileageValueString(remaining)
                    + PTDashboardConfig.shared.appShowUniLabel
                lines.append("\(maintenanceTitle): \(distance)")
            }
        }
        let details = presentation.insights.map(intelligenceDetail)
        if details.isEmpty && lines.count == 1 {
            lines.append(PTDashboardConfig.languageFunc(text: "vehicle_intelligence_no_evidence"))
        } else {
            lines.append(contentsOf: details)
        }
        setText(intelligenceSummaryLabel, lines.joined(separator: "\n"))
    }

    private func intelligenceStateKey(_ state: PTVehicleIntelligenceSeverity) -> String {
        switch state {
        case .unknown: return "vehicle_intelligence_unknown"
        case .healthy: return "vehicle_intelligence_healthy"
        case .observe: return "vehicle_intelligence_observe"
        case .attention: return "vehicle_intelligence_attention"
        case .critical: return "vehicle_intelligence_critical"
        }
    }

    private func intelligenceDetail(_ insight: PTVehicleIntelligenceInsight) -> String {
        let title = PTDashboardConfig.languageFunc(text: insight.titleKey)
        let evidence = "\(PTDashboardConfig.languageFunc(text: "vehicle_intelligence_evidence")) \(insight.sampleCount)"
        switch insight.kind {
        case .batteryTrend:
            let latest = String(format: "%.2f V", insight.primaryValue ?? 0)
            return "\(title): \(latest) · \(evidence)"
        case .batteryLow:
            return PTDashboardConfig.language(key: "batt_warning_msg", insight.primaryValue ?? 0)
        case .engineBaseline:
            let average = String(format: "%.0f", insight.primaryValue ?? 0)
            let peak = String(format: "%.0f", insight.secondaryValue ?? 0)
            return "\(title): \(average)–\(peak) \(RPMUnit) · \(evidence)"
        case .confirmedDTC, .pendingDTC:
            let count = Int(exactly: (insight.primaryValue ?? 0).rounded(.towardZero))
            return "\(title): \(count.map(String.init) ?? "--") · \(evidence)"
        case .maintenance:
            let remaining = insight.primaryValue ?? 0
            guard remaining > 0 else {
                return "\(title): \(PTDashboardConfig.languageFunc(text: "maintenance_need_msg"))"
            }
            let displayedDistance = PTDashboardConfig.shared.appShowMileageValueString(remaining)
                + PTDashboardConfig.shared.appShowUniLabel
            return PTDashboardConfig.language(key: "maintenance_warning_msg", displayedDistance)
        case .lastRide:
            let distance = PTDashboardConfig.shared.appShowMileage(insight.primaryValue ?? 0)
            let speed = PTDashboardConfig.shared.appShowMileage(insight.secondaryValue ?? 0)
            return "\(title): \(String(format: "%.1f", distance)) \(PTDashboardConfig.shared.appShowUniLabel) · \(String(format: "%.1f", speed)) \(PTDashboardConfig.shared.appShowUniLabel)/h"
        case .rideReview:
            return "\(title) · \(evidence)"
        case .roadSummary:
            let impact = String(format: "%.2f G", insight.primaryValue ?? 0)
            return "\(title): \(impact) · \(evidence)"
        case .absWarning:
            return PTDashboardConfig.languageFunc(text: "vehicle_intelligence_abs_warning")
        }
    }

    private func index(for mode: PTVehicleTwinDisplayMode) -> Int {
        PTVehicleTwinDisplayMode.allCases.firstIndex(of: mode) ?? 0
    }

    private func index(for preset: PTVehicleTwin3DCameraPreset) -> Int {
        PTVehicleTwin3DCameraPreset.allCases.firstIndex(of: preset) ?? 0
    }

    private func rebuildMetricRows(snapshot: PTVehicleTwinSnapshot? = nil) {
        let snapshot = snapshot ?? .empty
        updateMetricRow(
            title: "Speed",
            value: metricText(snapshot.speedKmh) { value in
                "\(String(format: "%.1f", PTDashboardConfig.shared.appShowMileage(value))) \(PTDashboardConfig.shared.appShowUniLabel)"
            }
        )
        updateMetricRow(
            title: "RPM",
            value: metricText(snapshot.rpm) { value in "\(String(format: "%.0f", value)) \(RPMUnit)" }
        )
        updateMetricRow(
            title: "Fuel",
            value: metricText(snapshot.fuelPercent) { value in "\(String(format: "%.0f", value))%" }
        )
        updateMetricRow(
            title: "Voltage",
            value: metricText(snapshot.voltage) { value in "\(String(format: "%.2f", value)) V" }
        )
        updateMetricRow(
            title: "Engine",
            value: statusText(snapshot.engineState?.value.rawValue)
        )
        updateMetricRow(
            title: "TCS / ABS",
            value: "\(statusText(snapshot.tcsState?.value.rawValue)) / \(statusText(snapshot.absState?.value.rawValue))"
        )
        updateMetricRow(
            title: "Motion",
            value: motionText(snapshot)
        )
        updateMetricRow(
            title: "Stand / Light",
            value: "\(standText(snapshot.kickstandDown?.value)) / \(lightText(snapshot))"
        )
    }

    private func updateMetricRow(title: String, value: String) {
        let localizedTitle = PTDashboardConfig.languageFunc(text: title)
        if let labels = metricLabels[title] {
            if labels.title.text != localizedTitle { labels.title.text = localizedTitle }
            if labels.value.text != value { labels.value.text = value }
            return
        }
        let titleLabel = UILabel()
        titleLabel.text = localizedTitle
        titleLabel.textColor = .lightGray
        titleLabel.font = .preferredFont(forTextStyle: .footnote)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        let valueLabel = UILabel()
        valueLabel.text = value
        valueLabel.textColor = .white
        valueLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .appfont(size: 14, bold: true))
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.numberOfLines = 0
        valueLabel.textAlignment = .right
        let row = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.distribution = .fill
        row.spacing = 12
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        row.backgroundColor = UIColor(white: 0.12, alpha: 1)
        row.layer.cornerRadius = 10
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        metricRows.append(row)
        metricLabels[title] = (titleLabel, valueLabel)
        metricsStack.addArrangedSubview(row)
    }

    private func metricText<Value>(_ metric: PTVehicleTwinMetric<Value>?, transform: (Value) -> String) -> String {
        guard let metric, metric.freshness != .unavailable else { return "--" }
        let value = transform(metric.value)
        switch metric.freshness {
        case .fresh:
            return value
        case .aging:
            return "~" + value
        case .stale:
            return "? " + value
        case .unavailable:
            return "--"
        }
    }

    private func statusText(_ rawValue: String?) -> String {
        guard let rawValue else { return "--" }
        return PTDashboardConfig.languageFunc(text: rawValue)
    }

    private func freshnessText(_ freshness: PTVehicleTwinFreshness) -> String {
        switch freshness {
        case .fresh:
            return PTDashboardConfig.languageFunc(text: "Live")
        case .aging:
            return PTDashboardConfig.languageFunc(text: "Updating")
        case .stale:
            return PTDashboardConfig.languageFunc(text: "Stale")
        case .unavailable:
            return PTDashboardConfig.languageFunc(text: "Unavailable")
        }
    }

    private func standText(_ value: Bool?) -> String {
        guard let value else { return "--" }
        return PTDashboardConfig.languageFunc(text: value ? "Down" : "Up")
    }

    private func lightText(_ snapshot: PTVehicleTwinSnapshot) -> String {
        if snapshot.highBeamOn?.value == true {
            return PTDashboardConfig.languageFunc(text: "High")
        }
        if snapshot.lowBeamOn?.value == true {
            return PTDashboardConfig.languageFunc(text: "Low")
        }
        return PTDashboardConfig.languageFunc(text: "Off")
    }

    private func motionText(_ snapshot: PTVehicleTwinSnapshot) -> String {
        let lean = snapshot.leanDegrees.map { String(format: "L %.1f°", $0.value) } ?? "L --"
        let pitch = snapshot.pitchDegrees.map { String(format: "P %.1f°", $0.value) } ?? "P --"
        let g = snapshot.lateralG.map { String(format: "G %.2f", $0.value) } ?? "G --"
        return "\(lean) · \(pitch) · \(g)"
    }
}


// Explicit, read-only inspection of the user-selected package. It does not
// instantiate a replay source, surface protocol bytes or write/export data.
@MainActor
private enum PTTraceInspectionCopy {
    static func text(_ simplified: String, _ traditional: String, _ english: String, _ spanish: String) -> String {
        let language = PTDashboardConfig.selectedLanguageIdentifier
        if language.hasPrefix("zh-Hant") { return traditional }
        if language.hasPrefix("zh") { return simplified }
        if language.hasPrefix("es") { return spanish }
        return english
    }
}

@MainActor
private final class PTTraceSummaryViewController: PTMotoBaseViewController, UITableViewDataSource {
    private let url: URL
    private let pageSize = 32
    private var page: PTCrazyTraceSummaryPage?
    private var requestedOffset = 0
    private var generation: UInt64 = 0
    private var loadTask: Task<Void, Never>?
    private var visible = false
    private var failed = false
    private var sourceChanged = false
    private var topConstraint: Constraint?
    private var lastInset: CGFloat?
    private let table = UITableView(frame: .zero, style: .plain)
    private let stateLabel = UILabel()
    private let previous = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let retry = UIButton(type: .system)
    private let activity = UIActivityIndicatorView(style: .medium)

    init(url: URL) {
        self.url = url
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        pt_Title = "CrazyTrace"
        table.backgroundColor = .clear
        table.dataSource = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 56
        table.separatorColor = UIColor.white.withAlphaComponent(0.18)
        stateLabel.font = .preferredFont(forTextStyle: .footnote)
        stateLabel.adjustsFontForContentSizeCategory = true
        stateLabel.textColor = .white
        stateLabel.numberOfLines = 0
        stateLabel.textAlignment = .center
        activity.color = .white
        for (button, title, action) in [
            (previous, PTTraceInspectionCopy.text("上一页", "上一頁", "Previous", "Anterior"), #selector(previousPage)),
            (nextButton, PTTraceInspectionCopy.text("下一页", "下一頁", "Next", "Siguiente"), #selector(nextPage)),
            (retry, PTTraceInspectionCopy.text("重试", "重試", "Retry", "Reintentar"), #selector(retryPage))
        ] {
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.addTarget(self, action: action, for: .touchUpInside)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        let controls = UIStackView(arrangedSubviews: [previous, nextButton, retry])
        controls.axis = .horizontal
        controls.distribution = .fillEqually
        controls.spacing = 8
        let stack = UIStackView(arrangedSubviews: [stateLabel, activity, table, controls])
        stack.axis = .vertical
        stack.spacing = 8
        view.addSubview(stack)
        stack.snp.makeConstraints {
            topConstraint = $0.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total + 8).constraint
            $0.leading.trailing.equalToSuperview().inset(16)
            $0.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom)
        }
        updateState()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              lastInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastInset = inset
        topConstraint?.update(inset: inset + 8)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        if !failed && (page == nil || page?.offset != requestedOffset) { load(offset: requestedOffset) }
        else { updateState() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        activity.stopAnimating()
        activity.isHidden = true
    }

    @MainActor deinit { loadTask?.cancel() }

    @objc private func previousPage() {
        guard let page else { return }
        load(offset: max(0, page.offset - pageSize))
    }

    @objc private func nextPage() {
        guard let offset = page?.nextOffset else { return }
        load(offset: offset)
    }

    @objc private func retryPage() {
        if sourceChanged {
            page = nil
            requestedOffset = 0
            table.reloadData()
        }
        load(offset: requestedOffset)
    }

    private func load(offset: Int) {
        guard visible, loadTask == nil else { return }
        requestedOffset = offset
        generation &+= 1
        let expected = generation
        let url = self.url
        let limit = pageSize
        let previousIdentity = page.map { ($0.traceID, $0.timelineChecksum, $0.totalCount) }
        failed = false
        sourceChanged = false
        loadTask = Task { @MainActor [weak self] in
            do {
                let result = try await PTOrdinaryAttachmentIO.reports.perform {
                    try Task.checkCancellation()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let page = try PTCrazyTracePackageReader.readSummaryPage(from: url, offset: offset, limit: limit)
                    try Task.checkCancellation()
                    return page
                }
                guard !Task.isCancelled, let self, self.visible, self.generation == expected else { return }
                self.loadTask = nil
                if let previousIdentity,
                   previousIdentity.0 != result.traceID || previousIdentity.1 != result.timelineChecksum || previousIdentity.2 != result.totalCount {
                    self.sourceChanged = true
                    self.failed = true
                    self.page = nil
                } else {
                    self.page = result
                }
                self.table.reloadData()
                if !result.rows.isEmpty && !self.sourceChanged {
                    self.table.setContentOffset(.zero, animated: false)
                }
                self.updateState()
            } catch {
                guard !Task.isCancelled, let self, self.visible, self.generation == expected else { return }
                self.loadTask = nil
                self.failed = true
                self.updateState()
            }
        }
        updateState()
    }

    private func updateState() {
        let busy = loadTask != nil
        if busy { activity.startAnimating() } else { activity.stopAnimating() }
        activity.isHidden = !busy
        previous.isEnabled = !busy && !failed && (page?.offset ?? 0) > 0
        nextButton.isEnabled = !busy && !failed && page?.nextOffset != nil
        retry.isHidden = !failed
        retry.isEnabled = !busy
        if busy {
            stateLabel.text = PTTraceInspectionCopy.text("正在校验数据包…", "正在校驗資料包…", "Validating package…", "Validando paquete…")
        } else if sourceChanged {
            stateLabel.text = PTTraceInspectionCopy.text("数据包已变化，请从第一页重新查看。", "資料包已變更，請從第一頁重新檢視。", "Package changed. Retry from the first page.", "El paquete cambió. Vuelve a la primera página.")
        } else if failed {
            stateLabel.text = PTTraceInspectionCopy.text("无法读取或校验数据包，请重试。", "無法讀取或校驗資料包，請重試。", "Package could not be read or validated. Retry.", "No se pudo leer o validar el paquete. Reintenta.")
        } else if let page {
            let first = page.rows.isEmpty ? 0 : page.offset + 1
            stateLabel.text = "\(first)–\(page.offset + page.rows.count) / \(page.totalCount)"
        } else {
            stateLabel.text = nil
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        page?.rows.count ?? 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "TraceSummary") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "TraceSummary")
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        cell.textLabel?.font = .preferredFont(forTextStyle: .body)
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.textColor = .white
        cell.detailTextLabel?.font = .preferredFont(forTextStyle: .caption1)
        cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
        cell.detailTextLabel?.textColor = .lightGray
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.numberOfLines = 0
        cell.textLabel?.text = nil
        cell.detailTextLabel?.text = nil
        if let rows = page?.rows, rows.indices.contains(indexPath.row) {
            let row = rows[indexPath.row]
            cell.textLabel?.text = "#\(row.sequence) · \(row.domain)"
            cell.detailTextLabel?.text = String(format: "%.3f s", row.elapsed) + " · " + row.direction
        }
        return cell
    }
}
