//
//  PTMotoAlarmCenterViewController.swift
//  CrazyDashboard
//
//  EN: A small explicit alarm center for departure, maintenance, parking and ride breaks.
//  ES: Un centro pequeño y explícito para salida, mantenimiento, estacionamiento y descansos.
//  中文：用于出发、保养、停车和骑行休息提醒的简洁主动式提醒中心。
//

import UIKit
import PooTools
import SnapKit

@MainActor
final class PTMotoAlarmCenterViewController: PTMotoBaseViewController {
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let store = PTMotoAlarmCoordinator.shared
    private var observer: NSObjectProtocol?
    private var appearanceGeneration: UInt64 = 0
    private var pageVisible = false
    private var permissionRequestID: UUID?
    private var pendingErrorKey: String?
    private var navigationTop: NSLayoutConstraint?
    private var presentationTask: Task<Void, Never>?
    private var presentationID: UUID?

    private var ownsPresentation: Bool {
        pageVisible && navigationController?.topViewController === self &&
        viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive &&
        presentedViewController == nil
    }

    // Confirmed operations may finish under an alert dismissal or a system
    // permission prompt. Only the initiating navigation owner may issue one.
    private var ownsAction: Bool {
        pageVisible && navigationController?.topViewController === self &&
        viewIfLoaded?.window != nil
    }

    var highlightedAlarmID: UUID?

    init(highlightedAlarmID: UUID? = nil) {
        self.highlightedAlarmID = highlightedAlarmID
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        pt_Title = localized("alarm_center_title")
        view.backgroundColor = .black
        configureLayout()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        pageVisible = true
        appearanceGeneration &+= 1
        let generation = appearanceGeneration
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(
            forName: PTMotoAlarmCoordinator.didChangeNotification, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.appearanceGeneration == generation, self.pageVisible else { return }
                self.refreshContent()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(alarmSceneDidActivate(_:)),
                                               name: UIScene.didActivateNotification, object: nil)
        store.bootstrap()
        refreshContent()
    }

    @objc private func alarmSceneDidActivate(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              scene === viewIfLoaded?.window?.windowScene else { return }
        presentPendingError()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentPendingError()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pageVisible = false
        appearanceGeneration &+= 1
        NotificationCenter.default.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            pendingErrorKey = nil
            presentationID = nil
            presentationTask?.cancel()
            presentationTask = nil
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        highlightedAlarmID = nil
    }

    @MainActor deinit {
        NotificationCenter.default.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
        presentationTask?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              let navigationTop else { return }
        let target = max(inset, view.safeAreaInsets.top) + 16
        if abs(navigationTop.constant - target) > 0.5 { navigationTop.constant = target }
    }

    func refreshContent() {
        guard isViewLoaded, pageVisible else { return }
        contentStack.arrangedSubviews.forEach {
            contentStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let capabilityText: String
        switch store.capability {
        case .alarmKit:
            capabilityText = localized("alarm_capability_alarmkit")
        case .notificationFallback:
            capabilityText = localized("alarm_capability_notification")
        case .unavailable:
            capabilityText = localized("alarm_capability_unavailable")
        }
        let permissionButton = makeButton(
            title: localized("alarm_request_permission"),
            color: PTDashboardConfig.shared.appMainColor
        ) { [weak self] in
            self?.requestPermission()
        }
        permissionButton.isEnabled = permissionRequestID == nil
        contentStack.addArrangedSubview(makeCard(
            title: localized("alarm_capability_title"),
            body: capabilityText,
            buttons: [permissionButton]
        ))

        let actionButtons = [
            makeButton(title: localized("alarm_add_departure"), color: PTDashboardConfig.shared.appMainColor) { [weak self] in
                self?.presentDeparturePicker()
            },
            makeButton(title: localized("alarm_add_parking"), color: .systemOrange) { [weak self] in
                self?.presentDurationOptions(kind: .parking)
            },
            makeButton(title: localized("alarm_add_ride_break"), color: .systemGreen) { [weak self] in
                self?.presentDurationOptions(kind: .rideBreak)
            }
        ]
        contentStack.addArrangedSubview(makeCard(
            title: localized("alarm_actions_title"),
            body: localized("alarm_actions_hint"),
            buttons: actionButtons
        ))

        let vehicle = PTMotorcycleGarageStore.shared.currentVehicle
        let maintenanceButtons = (vehicle?.maintenanceRecords ?? []).prefix(20).map { record in
            let existing = store.records.first { $0.maintenanceRecordID == record.id }
            return makeButton(
                title: existing == nil
                    ? localized("alarm_set_maintenance")
                    : localized("alarm_cancel_maintenance"),
                color: existing == nil ? .systemOrange : .systemRed
            ) { [weak self] in
                guard let self else { return }
                if let existing {
                    Task { @MainActor [weak self] in
                        await self?.store.cancel(id: existing.id)
                        self?.refreshContent()
                    }
                } else if let vehicle {
                    self.presentMaintenancePicker(record: record, vehicle: vehicle)
                }
            }
        }
        let maintenanceBody: String
        if let vehicle, !vehicle.maintenanceRecords.isEmpty {
            maintenanceBody = vehicle.maintenanceRecords.prefix(20).map { record in
                let date = record.dueDate.map { formattedDate($0) } ?? localized("alarm_no_due_date")
                return "\(record.title) · \(date)"
            }.joined(separator: "\n")
        } else {
            maintenanceBody = localized("alarm_no_maintenance_records")
        }
        contentStack.addArrangedSubview(makeCard(
            title: localized("alarm_maintenance_title"),
            body: maintenanceBody,
            buttons: maintenanceButtons
        ))

        if store.records.isEmpty {
            contentStack.addArrangedSubview(makeCard(
                title: localized("alarm_scheduled_title"),
                body: localized("alarm_no_scheduled")
            ))
        } else {
            for record in store.records {
                contentStack.addArrangedSubview(makeAlarmCard(record))
            }
        }
    }

    private func requestPermission() {
        guard ownsPresentation, permissionRequestID == nil else { return }
        let id = UUID()
        permissionRequestID = id
        refreshContent()
        let store = self.store
        // The system permission request belongs to the shared coordinator.
        // Do not cancel it when its own prompt covers this page.
        Task { @MainActor [weak self] in
            _ = await store.requestAuthorization()
            guard let self, self.permissionRequestID == id else { return }
            self.permissionRequestID = nil
            guard self.pageVisible else { return }
            self.refreshContent()
        }
    }

    private func configureLayout() {
        contentStack.axis = .vertical
        contentStack.spacing = 12
        contentStack.alignment = .fill

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false

        let top = scrollView.topAnchor.constraint(equalTo: view.topAnchor, constant: CGFloat.kNavBarHeight_Total + 16)
        navigationTop = top
        NSLayoutConstraint.activate([
            top,
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
    }

    private func makeAlarmCard(_ record: PTMotoAlarmRecord) -> UIView {
        let vehicleName = record.vehicleID.flatMap { PTMotorcycleGarageStore.shared.vehicle(id: $0)?.name }
            ?? localized("garage_vehicle_default_name")
        let delivery = record.delivery == .alarmKit
            ? localized("alarm_delivery_alarmkit")
            : localized("alarm_delivery_notification")
        let state = localized("alarm_state_\(record.state.rawValue)")
        let body = [
            vehicleName,
            "\(localized("alarm_delivery_label")): \(delivery)",
            "\(localized("alarm_state_label")): \(state)",
            "\(localized("alarm_time_label")): \(formattedDate(record.fireDate))"
        ].joined(separator: "\n")

        var buttons: [UIButton] = []
        if record.delivery == .alarmKit, record.isCountdown {
            let canResume = record.state == .paused
            buttons.append(makeButton(
                title: localized(canResume ? "alarm_resume" : "alarm_pause"),
                color: PTDashboardConfig.shared.appMainColor
            ) { [weak self] in
                do {
                    if canResume {
                        try self?.store.resume(id: record.id)
                    } else {
                        try self?.store.pause(id: record.id)
                    }
                    self?.refreshContent()
                } catch {
                    self?.showError(error)
                }
            })
        }
        buttons.append(makeButton(
            title: localized("alarm_cancel"),
            color: .systemRed
        ) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.store.cancel(id: record.id)
                self?.refreshContent()
            }
        })

        let card = makeCard(title: record.title, body: body, buttons: buttons)
        if highlightedAlarmID == record.id {
            card.layer.borderColor = UIColor.systemYellow.cgColor
            card.layer.borderWidth = 2
        }
        return card
    }

    private func presentDeparturePicker() {
        presentDatePicker(
            initialDate: Date().addingTimeInterval(60 * 60),
            titleFieldEnabled: true
        ) { [weak self] date, title in
            Task { @MainActor [weak self] in
                do {
                    _ = try await self?.store.scheduleDeparture(at: date, title: title)
                    self?.refreshContent()
                } catch {
                    self?.showError(error)
                }
            }
        }
    }

    private func presentMaintenancePicker(
        record: PTGarageMaintenanceRecord,
        vehicle: PTMotorcycleProfile
    ) {
        let initialDate = record.dueDate ?? Date().addingTimeInterval(24 * 60 * 60)
        presentDatePicker(initialDate: initialDate, titleFieldEnabled: false) { [weak self] date, _ in
            Task { @MainActor [weak self] in
                do {
                    _ = try await self?.store.scheduleMaintenance(
                        recordID: record.id,
                        vehicleID: vehicle.id,
                        at: date
                    )
                    self?.refreshContent()
                } catch {
                    self?.showError(error)
                }
            }
        }
    }

    private func presentDatePicker(
        initialDate: Date,
        titleFieldEnabled: Bool,
        onSelect: @escaping @MainActor (Date, String?) -> Void
    ) {
        guard ownsPresentation else { return }
        let picker = PTMotoAlarmDatePickerViewController(
            initialDate: initialDate,
            titleFieldEnabled: titleFieldEnabled,
            onSelect: { [weak self] date, title in
                guard let self,
                      self.navigationController?.topViewController === self,
                      self.viewIfLoaded?.window != nil else { return }
                onSelect(date, title)
            }
        )
        let navigationController = UINavigationController(rootViewController: picker)
        navigationController.modalPresentationStyle = .pageSheet
        present(navigationController, animated: true)
    }

    private func presentDurationOptions(kind: PTMotoAlarmKind) {
        guard ownsPresentation else { return }
        let title = kind == .parking
            ? localized("alarm_parking_title")
            : localized("alarm_ride_break_title")
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        let presets = kind == .parking ? [30, 60, 120] : [60, 90, 120]
        for minutes in presets {
            alert.addAction(UIAlertAction(
                title: PTDashboardConfig.language(key: "alarm_duration_minutes", minutes),
                style: .default
            ) { [weak self, weak alert] _ in
                self?.afterAlertDismisses(alert) { [weak self] in
                    self?.startTimer(kind: kind, minutes: minutes)
                }
            })
        }
        alert.addAction(UIAlertAction(title: localized("alarm_custom_minutes"), style: .default) { [weak self, weak alert] _ in
            self?.afterAlertDismisses(alert) { [weak self] in
                self?.presentCustomDuration(kind: kind)
            }
        })
        alert.addAction(UIAlertAction(title: localized("button_cancel"), style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = view.bounds
        }
        present(alert, animated: true)
    }

    private func afterAlertDismisses(_ source: UIAlertController?, action: @escaping @MainActor () -> Void) {
        guard presentationTask == nil else { return }
        let id = UUID()
        presentationID = id
        presentationTask = Task { @MainActor [weak self, weak source] in
            defer {
                if self?.presentationID == id {
                    self?.presentationID = nil
                    self?.presentationTask = nil
                }
            }
            for _ in 0..<40 {
                guard !Task.isCancelled, self?.presentationID == id,
                      self?.navigationController?.topViewController === self,
                      self?.viewIfLoaded?.window != nil else { return }
                guard let presented = self?.presentedViewController else {
                    guard self?.ownsPresentation == true else { return }
                    action()
                    return
                }
                guard presented === source else { return }
                do { try await Task.sleep(nanoseconds: 25_000_000) }
                catch { return }
            }
        }
    }

    private func presentCustomDuration(kind: PTMotoAlarmKind) {
        guard ownsPresentation else { return }
        let alert = UIAlertController(
            title: localized("alarm_custom_minutes"),
            message: localized("alarm_custom_minutes_hint"),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.keyboardType = .numberPad
            field.placeholder = "90"
        }
        alert.addAction(UIAlertAction(title: localized("button_cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: localized("button_confirm"), style: .default) { [weak self, weak alert] _ in
            let minutes = Int(alert?.textFields?.first?.text ?? "")
            self?.afterAlertDismisses(alert) { [weak self] in
                guard let minutes else {
                    self?.showError(PTMotoAlarmError.invalidDuration)
                    return
                }
                self?.startTimer(kind: kind, minutes: minutes)
            }
        })
        present(alert, animated: true)
    }

    private func startTimer(kind: PTMotoAlarmKind, minutes: Int) {
        guard ownsAction else { return }
        // Convert before multiplication; coordinator retains the exact
        // existing duration limits and rejects out-of-range values.
        let duration = TimeInterval(minutes) * 60
        Task { @MainActor [weak self] in
            do {
                if kind == .parking {
                    _ = try await self?.store.startParkingTimer(duration: duration)
                } else {
                    _ = try await self?.store.startRideBreakTimer(duration: duration)
                }
                self?.refreshContent()
            } catch {
                self?.showError(error)
            }
        }
    }

    private func makeCard(title: String, body: String? = nil, buttons: [UIButton] = []) -> UIView {
        let card = UIView()
        card.backgroundColor = UIColor(white: 0.1, alpha: 1)
        card.layer.cornerRadius = 14
        card.layer.borderWidth = 1
        card.layer.borderColor = PTDashboardConfig.shared.appMainColor.withAlphaComponent(0.35).cgColor

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.textColor = PTDashboardConfig.shared.appMainColor
        titleLabel.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .monospacedSystemFont(ofSize: 16, weight: .bold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.accessibilityTraits.insert(.header)
        titleLabel.numberOfLines = 0
        stack.addArrangedSubview(titleLabel)

        if let body, !body.isEmpty {
            let bodyLabel = UILabel()
            bodyLabel.text = body
            bodyLabel.textColor = .systemGray2
            bodyLabel.font = .preferredFont(forTextStyle: .body)
            bodyLabel.adjustsFontForContentSizeCategory = true
            bodyLabel.numberOfLines = 0
            stack.addArrangedSubview(bodyLabel)
        }
        buttons.forEach { stack.addArrangedSubview($0) }
        return card
    }

    private func makeButton(
        title: String,
        color: UIColor,
        action: @escaping @MainActor () -> Void
    ) -> UIButton {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.filled()
        configuration.title = title
        configuration.baseBackgroundColor = color
        configuration.baseForegroundColor = .white
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 12, bottom: 9, trailing: 12)
        button.configuration = configuration
        button.titleLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { [weak self] _ in
            guard self?.ownsPresentation == true else { return }
            action()
        }, for: .touchUpInside)
        return button
    }

    private func localized(_ key: String) -> String {
        PTDashboardConfig.languageFunc(text: key)
    }

    private func formattedDate(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private func showError(_ error: Error) {
        let key: String
        switch error as? PTMotoAlarmError {
        case .invalidDate:
            key = "alarm_invalid_date"
        case .invalidDuration:
            key = "alarm_invalid_duration"
        case .notAuthorized:
            key = "alarm_not_authorized"
        case .notSupported:
            key = "alarm_not_supported"
        case .notFound:
            key = "alarm_not_found"
        default:
            key = "alarm_schedule_failed"
        }
        guard navigationController?.topViewController === self, viewIfLoaded?.window != nil else { return }
        pendingErrorKey = key
        presentPendingError()
    }

    private func presentPendingError() {
        guard ownsPresentation, let key = pendingErrorKey else { return }
        pendingErrorKey = nil
        let alert = UIAlertController(
            title: localized("alarm_center_title"),
            message: localized(key),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: localized("button_confirm"), style: .default))
        present(alert, animated: true)
    }
}

@MainActor
private final class PTMotoAlarmDatePickerViewController: PTMotoBaseViewController {
    private let initialDate: Date
    private let titleFieldEnabled: Bool
    private let onSelect: @MainActor (Date, String?) -> Void
    private let datePicker = UIDatePicker()
    private let titleField = UITextField()
    private var didConfirm = false
    
    lazy var confirmButton:PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.titleLabel?.font = .appfont(size: 16)
        view.setTitleColor(.white, for: .normal)
        view.setTitle(localized("button_confirm"), for: .normal)
        view.bounds = .init(origin: .zero, size: .init(width: view.sizeFor().width, height: PTAppBaseConfig.share.navBarButtonSize))
        view.addActionHandlers(handler: { [weak self] _ in
            self?.confirm()
        })
        return view
    }()
    
    init(
        initialDate: Date,
        titleFieldEnabled: Bool,
        onSelect: @escaping @MainActor (Date, String?) -> Void
    ) {
        self.initialDate = initialDate
        self.titleFieldEnabled = titleFieldEnabled
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        setCustomRightButtons(buttons: [confirmButton])
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        pt_Title = localized("alarm_choose_time")
        view.backgroundColor = .black

        datePicker.tintColor = .white
        datePicker.datePickerMode = .dateAndTime
        datePicker.preferredDatePickerStyle = .wheels
        datePicker.minimumDate = Date(timeIntervalSinceNow: 60)
        datePicker.date = max(initialDate, datePicker.minimumDate ?? Date())
        datePicker.translatesAutoresizingMaskIntoConstraints = false

        titleField.placeholder = localized("alarm_departure_title_optional")
        titleField.textColor = .white
        titleField.tintColor = PTDashboardConfig.shared.appMainColor
        titleField.borderStyle = .roundedRect
        titleField.font = .preferredFont(forTextStyle: .body)
        titleField.adjustsFontForContentSizeCategory = true
        titleField.accessibilityLabel = titleField.placeholder
        titleField.isHidden = !titleFieldEnabled
        titleField.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [datePicker, titleField])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24)
        ])
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }

    @objc private func confirm() {
        guard !didConfirm, viewIfLoaded?.window != nil, !isBeingDismissed else { return }
        didConfirm = true
        confirmButton.isEnabled = false
        let title = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss(animated: true) { [date = datePicker.date, title, onSelect] in
            onSelect(date, title)
        }
    }

    private func localized(_ key: String) -> String {
        PTDashboardConfig.languageFunc(text: key)
    }
}
