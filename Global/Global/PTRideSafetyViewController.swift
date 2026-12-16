//
//  PTRideSafetyViewController.swift
//  CrazyDashboard
//
//  EN: Read-only security history and controlled fleet point sharing for riders.
//  ES: Historial de seguridad de solo lectura y compartición controlada de puntos para pilotos.
//  中文：面向骑手的只读安全历史和受控车队点位分享页面。
//

import CoreLocation
import CoreMotion
import UIKit
import PooTools
import SnapKit

@MainActor
final class PTRideSafetyViewController: PTMotoBaseViewController {
    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let motionManager = CMMotionManager()
    private var calibrationSamples: [(roll: Double, pitch: Double, yaw: Double)] = []
    private var calibrationWorkItem: DispatchWorkItem?
    private var isCalibratingMount = false
    private var mountTipViewController: UIViewController?
    private var calibrationID: UUID?
    private var exportTask: Task<Void, Never>?
    private var exportID: UUID?
    private var navigationTopConstraint: Constraint?
    private var lastNavigationTopInset: CGFloat?

    private var ownsPage: Bool {
        navigationController?.topViewController === self &&
        viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive &&
        !isMovingFromParent && !isBeingDismissed
    }

    private var ownsPresentation: Bool {
        ownsPage && presentedViewController == nil
    }

    lazy var export : PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.titleLabel?.font = .appfont(size: 14)
        view.setTitleColor(.white, for: .normal)
        view.setTitle(PTDashboardConfig.languageFunc(text: "safety_export"), for: .normal)
        view.bounds = .init(origin: .zero, size: .init(width: view.sizeFor().width + 20, height: PTAppBaseConfig.share.navBarButtonSize))
        view.addActionHandlers(handler: { [weak self] _ in
            self?.exportAction()
        })
        return view
    }()
        
    override func viewDidLoad() {
        super.viewDidLoad()
        pt_Title = PTDashboardConfig.languageFunc(text: "ride_safety_center")
        view.backgroundColor = .black
        configureLayout()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        setCustomRightButtons(buttons: [export])
        reloadContent()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelCalibration()
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            exportID = nil
            exportTask?.cancel()
            exportTask = nil
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              lastNavigationTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastNavigationTopInset = inset
        navigationTopConstraint?.update(inset: inset)
    }

    private func configureLayout() {
        stackView.axis = .vertical
        stackView.spacing = 12
        stackView.alignment = .fill
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false

        view.addSubview(scrollView)
        scrollView.snp.makeConstraints { make in
            make.left.right.equalToSuperview().inset(16)
            navigationTopConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom).inset(16)
        }
        scrollView.addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
    }

    // EN: Rebuilding a small bounded stack keeps the safety screen deterministic and easy to audit.
    // ES: Reconstruir una pila pequeña y limitada mantiene la pantalla determinista y fácil de auditar.
    // 中文：重建一个有界的小型栈，让安全页面保持确定且易于审计。
    private func reloadContent() {
        PTSecurityEventTimelineStore.shared.purgeExpired()
        PTRideSharedPointStore.shared.purgeExpired()
        if let mountTipViewController {
            mountTipViewController.willMove(toParent: nil)
            mountTipViewController.view.removeFromSuperview()
            mountTipViewController.removeFromParent()
            self.mountTipViewController = nil
        }
        stackView.arrangedSubviews.forEach {
            stackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let events = PTSecurityEventTimelineStore.shared.events
        let eventLines = events.prefix(20).map { event in
            let date = DateFormatter.localizedString(
                from: event.timestamp,
                dateStyle: .short,
                timeStyle: .short
            )
            let coordinate = event.coordinate.map {
                String(format: " (%.4f, %.4f)", $0.latitude, $0.longitude)
            } ?? ""
            let acknowledgement = event.isAcknowledged
                ? PTDashboardConfig.languageFunc(text: "safety_acknowledged")
                : ""
            return "[\(date)] \(event.message)\(coordinate) \(acknowledgement)"
        }
        var timelineButtons: [UIButton] = []
        if let latestEvent = events.first, !latestEvent.isAcknowledged {
            let acknowledgeButton = makeButton(
                title: PTDashboardConfig.languageFunc(text: "safety_acknowledge_latest"),
                color: .systemOrange
            ) { [weak self] in
                _ = PTSecurityEventTimelineStore.shared.acknowledge(id: latestEvent.id)
                self?.reloadContent()
            }
            timelineButtons.append(acknowledgeButton)
        }
        let clearButton = makeButton(
            title: PTDashboardConfig.languageFunc(text: "safety_clear_timeline"),
            color: .systemRed
        ) { [weak self] in
            self?.confirmClearTimeline()
        }
        timelineButtons.append(clearButton)
        stackView.addArrangedSubview(makeCard(
            title: PTDashboardConfig.languageFunc(text: "safety_timeline"),
            body: eventLines.isEmpty
                ? PTDashboardConfig.languageFunc(text: "safety_no_events")
                : eventLines.joined(separator: "\n"),
            buttons: timelineButtons
        ))

        // EN: LiDAR is an explicit foreground tool and is never started by loading the safety page.
        // ES: LiDAR es una herramienta explícita en primer plano y nunca se inicia al cargar seguridad.
        // 中文：LiDAR 是用户主动开启的前台工具，进入安全中心时绝不自动启动。
        let lidarButton = makeButton(
            title: PTDashboardConfig.languageFunc(text: "lidar_open_mounted"),
            color: PTDashboardConfig.shared.appMainColor
        ) { [weak self] in
            self?.navigationController?.pushViewController(
                PTLiDARAssistViewController(mode: .mountedLowSpeed),
                animated: true
            )
        }
        stackView.addArrangedSubview(makeCard(
            title: PTDashboardConfig.languageFunc(text: "lidar_title"),
            body: PTDashboardConfig.languageFunc(text: "lidar_mounted_hint"),
            buttons: [lidarButton]
        ))

        let vehicleID = PTMotorcycleGarageStore.shared.selectedVehicleID
        let calibration = PTMountCalibrationStore.shared.calibration(for: vehicleID)
        let calibrationBody: String
        if let calibration {
            calibrationBody = "\(PTDashboardConfig.languageFunc(text: "ride_mount_calibration_hint"))\n"
                + String(format: "R %.2f° · P %.2f° · Y %.2f°", calibration.rollOffset, calibration.pitchOffset, calibration.yawOffset)
        } else {
            calibrationBody = PTDashboardConfig.languageFunc(text: "ride_mount_calibration_hint")
        }
        let calibrationButton = makeButton(
            title: PTDashboardConfig.languageFunc(
                text: isCalibratingMount ? "ride_mount_calibration_running" : "ride_mount_calibration_start"
            ),
            color: isCalibratingMount ? .systemGray : PTDashboardConfig.shared.appMainColor
        ) { [weak self] in
            self?.startMountCalibration()
        }
        calibrationButton.isEnabled = !isCalibratingMount
        stackView.addArrangedSubview(makeCard(
            title: PTDashboardConfig.languageFunc(text: "ride_mount_calibration"),
            body: calibrationBody,
            buttons: [calibrationButton]
        ))

        // EN: Let TipKit teach the calibration workflow without adding a permanent instruction page.
        // ES: Deja que TipKit explique la calibración sin añadir una página de instrucciones permanente.
        // 中文：使用 TipKit 引导校准流程，不增加永久说明页面。
        if #available(iOS 17.0, *) {
            let tipViewController = PTTipKitHintFactory.makeViewController(PTMountCalibrationTip())
            addChild(tipViewController)
            tipViewController.view.setContentHuggingPriority(.required, for: .vertical)
            tipViewController.view.setContentCompressionResistancePriority(.required, for: .vertical)
            tipViewController.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
            stackView.addArrangedSubview(tipViewController.view)
            tipViewController.didMove(toParent: self)
            mountTipViewController = tipViewController
        }

        let antiTheftSnapshot = PTAntiTheftManager.shared.snapshot
        let antiTheftButton = makeButton(
            title: PTDashboardConfig.languageFunc(
                text: antiTheftSnapshot.isEnabled ? "security_disable_monitoring" : "security_enable_monitoring"
            ),
            color: antiTheftSnapshot.isEnabled ? .systemOrange : .systemGreen
        ) { [weak self] in
            let enable = !PTAntiTheftManager.shared.isMonitoringEnabled
            if enable {
                PTNotificationCenter.requestAuthorization()
            }
            PTAntiTheftManager.shared.setMonitoringEnabled(enable)
            self?.reloadContent()
        }
        stackView.addArrangedSubview(makeCard(
            title: PTDashboardConfig.languageFunc(text: "security_anti_theft"),
            body: "\(PTDashboardConfig.languageFunc(text: "security_monitoring_state")): \(securityStateTitle(antiTheftSnapshot.state))\n\(PTDashboardConfig.languageFunc(text: "security_monitoring_hint"))",
            buttons: [antiTheftButton]
        ))

        let points = PTRideSharedPointStore.shared.points
        let pointLines = points.prefix(20).map { point in
            let coordinate = String(format: "%.4f, %.4f", point.coordinate.latitude, point.coordinate.longitude)
            return "\(point.title) · \(coordinate)\n\(point.address.isEmpty ? point.note : point.address)"
        }
        let shareParkingButton = makeButton(
            title: PTDashboardConfig.languageFunc(text: "safety_share_parking"),
            color: PTDashboardConfig.shared.appMainColor
        ) { [weak self] in
            guard PTRideSharedPointStore.shared.shareParking() else {
                self?.showMessage(PTDashboardConfig.languageFunc(text: "safety_share_unavailable"))
                return
            }
            self?.reloadContent()
        }
        let shareHazardButton = makeButton(
            title: PTDashboardConfig.languageFunc(text: "safety_share_hazard"),
            color: .systemOrange
        ) { [weak self] in
            self?.presentHazardChoices()
        }
        stackView.addArrangedSubview(makeCard(
            title: PTDashboardConfig.languageFunc(text: "safety_fleet_points"),
            body: pointLines.isEmpty
                ? PTDashboardConfig.languageFunc(text: "safety_no_points")
                : pointLines.joined(separator: "\n\n"),
            buttons: [shareParkingButton, shareHazardButton]
        ))

        for point in points.prefix(20) {
            let removeButton = makeButton(
                title: PTDashboardConfig.languageFunc(text: "safety_remove_point"),
                color: .systemRed
            ) { [weak self] in
                _ = PTRideSharedPointStore.shared.remove(id: point.id)
                self?.reloadContent()
            }
            stackView.addArrangedSubview(makeCard(
                title: point.title,
                body: point.note.isEmpty
                    ? String(format: "%.5f, %.5f", point.coordinate.latitude, point.coordinate.longitude)
                    : point.note,
                buttons: [removeButton]
            ))
        }
    }

    private func makeCard(title: String, body: String, buttons: [UIButton]) -> UIView {
        let card = UIView()
        card.backgroundColor = UIColor(white: 0.1, alpha: 1)
        card.layer.cornerRadius = 14
        card.layer.borderWidth = 1
        card.layer.borderColor = PTDashboardConfig.shared.appMainColor.withAlphaComponent(0.35).cgColor

        let content = UIStackView()
        content.axis = .vertical
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.textColor = PTDashboardConfig.shared.appMainColor
        titleLabel.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .monospacedSystemFont(ofSize: 16, weight: .bold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits.insert(.header)
        content.addArrangedSubview(titleLabel)

        let bodyLabel = UILabel()
        bodyLabel.text = body
        bodyLabel.textColor = .white
        bodyLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        bodyLabel.adjustsFontForContentSizeCategory = true
        bodyLabel.numberOfLines = 0
        content.addArrangedSubview(bodyLabel)

        buttons.forEach { content.addArrangedSubview($0) }
        return card
    }

    private func makeButton(title: String, color: UIColor, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = color.withAlphaComponent(0.8)
        button.layer.cornerRadius = 8
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.textAlignment = .center
        button.addAction(UIAction { [weak self] _ in
            guard self?.ownsPresentation == true else { return }
            action()
        }, for: .touchUpInside)
        return button
    }

    // EN: State text is localized at the UI boundary so the manager remains a state machine.
    // ES: El texto del estado se localiza en el límite de la UI para que el gestor siga siendo una máquina de estados.
    // 中文：状态文本在 UI 边界本地化，管理器只负责状态机逻辑。
    private func securityStateTitle(_ state: PTAntiTheftMonitoringState) -> String {
        PTDashboardConfig.languageFunc(text: "security_state_\(state.rawValue)")
    }

    private func presentHazardChoices() {
        guard ownsPresentation else { return }
        let alert = UIAlertController(
            title: PTDashboardConfig.languageFunc(text: "safety_share_hazard"),
            message: PTDashboardConfig.languageFunc(text: "safety_share_hazard_hint"),
            preferredStyle: .actionSheet
        )
        let choices: [(PTRideSharedPointKind, String)] = [
            (.roadblock, "safety_hazard_roadblock"),
            (.slippery, "safety_hazard_slippery"),
            (.construction, "safety_hazard_construction"),
            (.fuel, "safety_hazard_fuel"),
            (.meeting, "safety_hazard_meeting")
        ]
        choices.forEach { kind, key in
            alert.addAction(UIAlertAction(
                title: PTDashboardConfig.languageFunc(text: key),
                style: .default
            ) { [weak self] _ in
                guard self?.ownsPage == true else { return }
                let title = PTDashboardConfig.languageFunc(text: key)
                guard PTRideSharedPointStore.shared.shareHazard(kind: kind, title: title) else {
                    self?.showMessage(PTDashboardConfig.languageFunc(text: "safety_share_unavailable"))
                    return
                }
                self?.reloadContent()
            })
        }
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "button_cancel"),
            style: .cancel
        ))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(alert, animated: true)
    }

    private func confirmClearTimeline() {
        guard ownsPresentation else { return }
        let alert = UIAlertController(
            title: PTDashboardConfig.languageFunc(text: "safety_clear_timeline"),
            message: PTDashboardConfig.languageFunc(text: "safety_clear_timeline_hint"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "safety_clear_timeline"),
            style: .destructive
        ) { [weak self] _ in
            guard self?.ownsPage == true else { return }
            PTSecurityEventTimelineStore.shared.clear()
            self?.reloadContent()
        })
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "button_cancel"),
            style: .cancel
        ))
        present(alert, animated: true)
    }

    @objc private func exportAction() {
        guard ownsPresentation, exportTask == nil else { return }
        let alert = UIAlertController(
            title: PTDashboardConfig.languageFunc(text: "safety_export"),
            message: PTDashboardConfig.languageFunc(text: "safety_export_hint"),
            preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "safety_export_timeline"),
            style: .default
        ) { [weak self] _ in
            guard let self, self.ownsPage else { return }
            let events = PTSecurityEventTimelineStore.shared.events
            self.shareExport(prefix: "ride-security", format: .json) {
                try PTSecurityEventTimelineStore.exportJSONData(events: events)
            }
        })
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "safety_export_points"),
            style: .default
        ) { [weak self] _ in
            guard let self, self.ownsPage else { return }
            let points = PTRideSharedPointStore.shared.points
            self.shareExport(prefix: "ride-shared-points", format: .json) {
                try PTRideSharedPointStore.exportJSONData(points: points)
            }
        })
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "safety_export_csv"),
            style: .default
        ) { [weak self] _ in
            guard let self, self.ownsPage else { return }
            let events = PTSecurityEventTimelineStore.shared.events
            self.shareExport(prefix: "ride-security", format: .csv) {
                PTSecurityEventTimelineStore.exportCSVData(events: events)
            }
        })
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "button_cancel"),
            style: .cancel
        ))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(alert, animated: true)
    }

    private func shareExport(prefix: String, format: PTRideSafetyExportFormat,
                             makeData: @escaping @Sendable () throws -> Data) {
        guard ownsPage, exportTask == nil else { return }
        // The action captured only the existing bounded, immutable local
        // snapshot. Neither the store nor any UIKit object enters the worker.
        let id = UUID()
        exportID = id
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(id.uuidString).\(format.fileExtension)")
        exportTask = Task { @MainActor [weak self] in
            defer {
                if self?.exportID == id {
                    self?.exportTask = nil
                    self?.exportID = nil
                }
            }
            var handedOff = false
            defer { if !handedOff { try? FileManager.default.removeItem(at: url) } }
            do {
                let worker = Task.detached(priority: .utility) {
                    try Task.checkCancellation()
                    let data = try makeData()
                    try Task.checkCancellation()
                    try data.write(to: url, options: .atomic)
                    try Task.checkCancellation()
                }
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                // The action sheet may still be completing its dismissal.
                for _ in 0..<40 {
                    guard !Task.isCancelled, self?.exportID == id, self?.ownsPage == true else { return }
                    if self?.presentedViewController == nil { break }
                    try await Task.sleep(nanoseconds: 25_000_000)
                }
                guard !Task.isCancelled, let self, self.exportID == id, self.ownsPresentation else { return }
                let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                activity.completionWithItemsHandler = { _, _, _, _ in
                    try? FileManager.default.removeItem(at: url)
                }
                if let popover = activity.popoverPresentationController {
                    popover.sourceView = self.view
                    popover.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
                }
                handedOff = true
                self.present(activity, animated: true)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.exportID == id else { return }
                self.showMessage(error.localizedDescription)
            }
        }
    }

    private func showMessage(_ message: String) {
        guard ownsPresentation else { return }
        let alert = UIAlertController(title: PTDashboardConfig.languageFunc(text: "alert_title"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: PTDashboardConfig.languageFunc(text: "button_confirm"), style: .default))
        present(alert, animated: true)
    }

    // EN: Capture three seconds of device motion while parked and save the mean mount orientation per vehicle.
    // ES: Captura tres segundos de movimiento con la moto aparcada y guarda la orientación media por vehículo.
    // 中文：停车静止采集三秒设备姿态，并按车辆保存支架平均方向。
    private func startMountCalibration() {
        guard ownsPresentation, !isCalibratingMount else { return }
        guard let vehicleID = PTMotorcycleGarageStore.shared.selectedVehicleID else {
            showMessage(PTDashboardConfig.languageFunc(text: "ride_mount_calibration_no_vehicle"))
            return
        }
        guard motionManager.isDeviceMotionAvailable else {
            showMessage(PTDashboardConfig.languageFunc(text: "ride_mount_calibration_unavailable"))
            return
        }

        cancelCalibration()
        let id = UUID()
        calibrationID = id
        isCalibratingMount = true
        reloadContent()

        motionManager.deviceMotionUpdateInterval = 0.05
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: OperationQueue.main) { [weak self] motion, _ in
            guard let motion else { return }
            // CoreMotion delivers on OperationQueue.main; transfer only
            // finite orientation values, never the observation object.
            let roll = motion.attitude.roll
            let pitch = motion.attitude.pitch
            let yaw = motion.attitude.yaw
            MainActor.assumeIsolated {
                guard let self, self.calibrationID == id,
                      self.isCalibratingMount, roll.isFinite, pitch.isFinite, yaw.isFinite else { return }
                self.calibrationSamples.append((roll: roll, pitch: pitch, yaw: yaw))
            }
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.finishMountCalibration(for: vehicleID, id: id)
        }
        calibrationWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: workItem)
    }

    private func cancelCalibration() {
        calibrationID = nil
        calibrationWorkItem?.cancel()
        calibrationWorkItem = nil
        motionManager.stopDeviceMotionUpdates()
        calibrationSamples.removeAll(keepingCapacity: true)
        isCalibratingMount = false
    }

    private func finishMountCalibration(for vehicleID: UUID, id: UUID) {
        guard calibrationID == id else { return }
        let samples = calibrationSamples
        cancelCalibration()
        // Keep the original three-second sample and arithmetic mean
        // algorithm; never save a canceled or different vehicle's draft.
        guard ownsPresentation, PTMotorcycleGarageStore.shared.selectedVehicleID == vehicleID else {
            if ownsPage { reloadContent() }
            return
        }
        guard samples.count >= 10 else {
            reloadContent()
            showMessage(PTDashboardConfig.languageFunc(text: "ride_mount_calibration_unavailable"))
            return
        }

        let count = Double(samples.count)
        let calibration = PTMountCalibration(
            rollOffset: samples.reduce(0) { $0 + $1.roll } / count,
            pitchOffset: samples.reduce(0) { $0 + $1.pitch } / count,
            yawOffset: samples.reduce(0) { $0 + $1.yaw } / count
        )
        _ = PTMountCalibrationStore.shared.save(calibration, for: vehicleID)
        calibrationSamples.removeAll(keepingCapacity: true)
        reloadContent()
        showMessage(PTDashboardConfig.languageFunc(text: "ride_mount_calibration_saved"))
    }

    @MainActor deinit {
        exportTask?.cancel()
        calibrationWorkItem?.cancel()
        motionManager.stopDeviceMotionUpdates()
    }
}
