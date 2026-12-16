//
//  PTRideReplayViewController.swift
//  CrazyDashboard
//
//  EN: Map-based offline ride replay with synchronized telemetry and events.
//  ES: Reproducción offline basada en mapa con telemetría y eventos sincronizados.
//  中文：基于地图的离线骑行回放，同时同步遥测数据和事件。
//

import UIKit
import SnapKit
import AMapNaviKit
import PooTools

@MainActor
final class PTRideReplayViewController: PTMotoBaseViewController,
                                         MAMapViewDelegate,
                                         UITableViewDataSource,
                                         UITableViewDelegate {
    private let report: PTTripReport
    private let initialTimestamp: Date?
    private let comparisonReport: PTTripReport?
    private var session: PTRideReplaySession?
    private var ghostSession: PTRideGhostSession?
    private var player: PTRideReplayPlayer?
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0
    private var pageVisible = false
    private var currentEventIndex: Int?
    private let eventPageSize = 100
    private var displayedEventCount = 0
    private var eventPageTask: Task<Void, Never>?
    private var eventPageID: UUID?
    private var routeOverlay: MAPolyline?
    private var ghostRouteOverlay: MAPolyline?
    private var eventAnnotations: [MAPointAnnotation] = []
    private var hasConfiguredMap = false
    private var isGhostVisible = true

    private lazy var mapView: MAMapView = {
        let view = PTGlobalMapManager.shared.makeMapView()
        view.delegate = self
        view.showsUserLocation = false
        view.userTrackingMode = .none
        view.showsCompass = false
        view.showsScale = false
        view.isShowTraffic = false
        view.logoEnable = false
        return view
    }()

    private let replayAnnotation = MAPointAnnotation()
    private let ghostAnnotation = MAPointAnnotation()
    private let summaryLabel = UILabel()
    private let stateLabel = UILabel()
    private let timeLabel = UILabel()
    private let speedValueLabel = UILabel()
    private let rpmValueLabel = UILabel()
    private let leanValueLabel = UILabel()
    private let gValueLabel = UILabel()
    private let progressSlider = UISlider()
    private let playButton = UIButton(type: .system)
    private let previousButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let photosButton = UIButton(type: .system)
    private let eventsTitleLabel = UILabel()
    private let eventsTableView = UITableView(frame: .zero, style: .insetGrouped)
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let ghostStatusLabel = UILabel()
    private let ghostButton = UIButton(type: .system)
    private let currentTwinView = PTXP400TwinView()
    private let historicalTwinView = PTXP400TwinView()
    private let twinCompareStack = UIStackView()

    init(report: PTTripReport,
         initialTimestamp: Date? = nil,
         comparisonReport: PTTripReport? = nil) {
        self.report = report
        self.initialTimestamp = initialTimestamp
        self.comparisonReport = comparisonReport
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        pt_Title = PTDashboardConfig.languageFunc(text: "ride_replay_title")
        view.backgroundColor = .black
        configureLabels()
        configureControls()
        configureLayout()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        pageVisible = true
        if session == nil, loadTask == nil { loadReplay() }
        else { player?.pause() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let row = eventsTableView.indexPathsForVisibleRows?.map(\.row).max() {
            scheduleEventPage(near: row)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        player?.pause()
        pageVisible = false
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        eventPageTask?.cancel()
        eventPageTask = nil
        eventPageID = nil
        activityIndicator.stopAnimating()
    }

    deinit {
        loadTask?.cancel()
        eventPageTask?.cancel()
    }

    private func configureLabels() {
        summaryLabel.textColor = .lightGray
        summaryLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        summaryLabel.numberOfLines = 2

        stateLabel.textColor = PTDashboardConfig.shared.appMainColor
        stateLabel.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .bold)

        timeLabel.textColor = .white
        timeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        timeLabel.textAlignment = .center

        [speedValueLabel, rpmValueLabel, leanValueLabel, gValueLabel].forEach {
            $0.textColor = .white
            $0.font = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .bold)
            $0.textAlignment = .center
            $0.adjustsFontSizeToFitWidth = true
            $0.minimumScaleFactor = 0.7
        }

        eventsTitleLabel.text = PTDashboardConfig.languageFunc(text: "ride_replay_events")
        eventsTitleLabel.textColor = PTDashboardConfig.shared.appMainColor
        eventsTitleLabel.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .bold)

        ghostStatusLabel.textColor = .systemOrange
        ghostStatusLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        ghostStatusLabel.numberOfLines = 2

        configureControlButton(ghostButton, title: "👻", action: #selector(toggleGhost))
        ghostButton.accessibilityLabel = PTRideGhostCopy.text(
            isGhostVisible ? .disable : .enable
        )
        ghostButton.accessibilityHint = PTRideGhostCopy.text(.fallback)
        ghostButton.isHidden = comparisonReport == nil

        currentTwinView.configure(.xp400)
        historicalTwinView.configure(.xp400)
        twinCompareStack.axis = .horizontal
        twinCompareStack.spacing = 8
        twinCompareStack.distribution = .fillEqually
        twinCompareStack.addArrangedSubview(makeTwinColumn(
            title: PTRideGhostCopy.text(.current),
            view: currentTwinView
        ))
        twinCompareStack.addArrangedSubview(makeTwinColumn(
            title: PTRideGhostCopy.text(.historical),
            view: historicalTwinView
        ))
        twinCompareStack.isHidden = comparisonReport == nil
    }

    private func configureControls() {
        progressSlider.minimumValue = 0
        progressSlider.maximumValue = 1
        progressSlider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        progressSlider.minimumTrackTintColor = PTDashboardConfig.shared.appMainColor
        progressSlider.accessibilityIdentifier = "rideReplayProgress"

        configureControlButton(previousButton, title: "⏮", action: #selector(previousSample))
        configureControlButton(playButton, title: "▶︎", action: #selector(togglePlayback))
        configureControlButton(nextButton, title: "⏭", action: #selector(nextSample))
        configureControlButton(photosButton, title: "📷", action: #selector(openRidePhotos))
        photosButton.accessibilityLabel = PTDashboardConfig.languageFunc(text: "ride_replay_photos")
        playButton.accessibilityIdentifier = "rideReplayPlayPause"

        eventsTableView.dataSource = self
        eventsTableView.delegate = self
        eventsTableView.backgroundColor = .clear
        eventsTableView.separatorColor = UIColor.white.withAlphaComponent(0.12)
        eventsTableView.rowHeight = 50
        eventsTableView.tableFooterView = UIView(frame: .zero)
        eventsTableView.backgroundView = emptyEventsView()

        activityIndicator.color = PTDashboardConfig.shared.appMainColor
        activityIndicator.hidesWhenStopped = true
    }

    private func configureControlButton(_ button: UIButton,
                                         title: String,
                                         action: Selector) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 20, weight: .bold)
        button.backgroundColor = UIColor(white: 0.14, alpha: 1)
        button.layer.cornerRadius = 10
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func configureLayout() {
        view.addSubview(mapView)
        view.addSubview(summaryLabel)
        view.addSubview(stateLabel)

        let metrics = UIStackView(arrangedSubviews: [
            makeMetric(title: PTDashboardConfig.languageFunc(text: "ride_replay_speed"), valueLabel: speedValueLabel),
            makeMetric(title: PTDashboardConfig.languageFunc(text: "ride_replay_rpm"), valueLabel: rpmValueLabel),
            makeMetric(title: PTDashboardConfig.languageFunc(text: "ride_replay_lean"), valueLabel: leanValueLabel),
            makeMetric(title: PTDashboardConfig.languageFunc(text: "ride_replay_g_force"), valueLabel: gValueLabel)
        ])
        metrics.axis = .horizontal
        metrics.distribution = .fillEqually
        metrics.spacing = 8
        view.addSubview(metrics)

        view.addSubview(timeLabel)
        view.addSubview(progressSlider)

        let controls = UIStackView(arrangedSubviews: [previousButton, playButton, nextButton, photosButton, ghostButton])
        controls.axis = .horizontal
        controls.distribution = .fillEqually
        controls.spacing = 8
        view.addSubview(controls)

        view.addSubview(eventsTitleLabel)
        view.addSubview(eventsTableView)
        view.addSubview(activityIndicator)
        view.addSubview(ghostStatusLabel)
        view.addSubview(twinCompareStack)

        mapView.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide)
            make.left.right.equalToSuperview()
            make.height.equalTo(250)
        }
        summaryLabel.snp.makeConstraints { make in
            make.top.equalTo(mapView.snp.bottom).offset(8)
            make.left.right.equalToSuperview().inset(16)
        }
        stateLabel.snp.makeConstraints { make in
            make.top.equalTo(summaryLabel.snp.bottom).offset(4)
            make.left.right.equalTo(summaryLabel)
        }
        ghostStatusLabel.snp.makeConstraints { make in
            make.top.equalTo(stateLabel.snp.bottom).offset(4)
            make.left.right.equalTo(summaryLabel)
        }
        metrics.snp.makeConstraints { make in
            make.top.equalTo(ghostStatusLabel.snp.bottom).offset(8)
            make.left.right.equalToSuperview().inset(12)
            make.height.equalTo(56)
        }
        timeLabel.snp.makeConstraints { make in
            make.top.equalTo(metrics.snp.bottom).offset(8)
            make.left.right.equalToSuperview().inset(16)
            make.height.equalTo(20)
        }
        progressSlider.snp.makeConstraints { make in
            make.top.equalTo(timeLabel.snp.bottom).offset(2)
            make.left.right.equalToSuperview().inset(16)
        }
        controls.snp.makeConstraints { make in
            make.top.equalTo(progressSlider.snp.bottom).offset(6)
            make.left.right.equalToSuperview().inset(16)
            make.height.equalTo(38)
        }
        twinCompareStack.snp.makeConstraints { make in
            make.top.equalTo(controls.snp.bottom).offset(8)
            make.left.right.equalToSuperview().inset(16)
            make.height.equalTo(comparisonReport == nil ? 0 : 150)
        }
        eventsTitleLabel.snp.makeConstraints { make in
            make.top.equalTo(twinCompareStack.snp.bottom).offset(10)
            make.left.right.equalToSuperview().inset(16)
            make.height.equalTo(20)
        }
        eventsTableView.snp.makeConstraints { make in
            make.top.equalTo(eventsTitleLabel.snp.bottom)
            make.left.right.bottom.equalToSuperview()
        }
        activityIndicator.snp.makeConstraints { make in
            make.center.equalTo(mapView)
        }
    }

    private func makeMetric(title: String, valueLabel: UILabel) -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.textColor = .lightGray
        titleLabel.font = UIFont.monospacedSystemFont(ofSize: 10, weight: .medium)
        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true

        let stack = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        stack.axis = .vertical
        stack.spacing = 4
        stack.alignment = .fill
        return stack
    }

    // EN: Twin comparison stays compact so the event timeline remains usable on small screens.
    // ES: La comparación Twin es compacta para mantener utilizable la línea de eventos en pantallas pequeñas.
    // 中文：Twin 对比保持紧凑，确保小屏幕上的事件时间线仍然可操作。
    private func makeTwinColumn(title: String, view: UIView) -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.textColor = .lightGray
        titleLabel.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        titleLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [titleLabel, view])
        stack.axis = .vertical
        stack.spacing = 4
        return stack
    }

    // EN: Photos are attached to the stable trip ID and never alter replay telemetry.
    // ES: Las fotos se vinculan al ID estable del viaje y nunca alteran la telemetría reproducida.
    // 中文：照片绑定稳定的行程 ID，不会修改回放遥测数据。
    @objc private func openRidePhotos() {
        navigationController?.pushViewController(
            PTRidePhotoGalleryViewController(tripID: report.id),
            animated: true
        )
    }

    private func emptyEventsView() -> UIView {
        let label = UILabel()
        label.text = PTDashboardConfig.languageFunc(text: "ride_replay_no_events")
        label.textColor = .gray
        label.font = UIFont.systemFont(ofSize: 14)
        label.textAlignment = .center
        return label
    }

    private func loadReplay() {
        guard pageVisible else { return }
        activityIndicator.startAnimating()
        stateLabel.text = PTDashboardConfig.languageFunc(text: "ride_replay_loading")
        loadTask?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration
        let report = self.report
        let comparison = comparisonReport
        loadTask = Task { @MainActor [weak self] in
            let metrics = PTOrdinaryPerformanceMetrics.shared
            let measurement = metrics.begin(.offlineReplayPreparation)
            defer { metrics.end(measurement) }
            defer {
                if self?.loadGeneration == generation { self?.loadTask = nil }
            }
            do {
                let session = try await Self.loadSession(for: report)
                var ghostSession: PTRideGhostSession?
                if let comparison {
                    do {
                        let historical = try await Self.loadSession(for: comparison)
                        try Task.checkCancellation()
                        let worker = Task.detached(priority: .utility) { () -> PTRideGhostSession? in
                            guard !Task.isCancelled else { return nil }
                            let current = PTRideGhostRouteNormalizer.make(session: session)
                            guard !Task.isCancelled else { return nil }
                            let previous = PTRideGhostRouteNormalizer.make(session: historical)
                            guard !Task.isCancelled else { return nil }
                            return PTRideGhostSession(currentRoute: current, historicalRoute: previous)
                        }
                        ghostSession = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                    } catch {
                        try Task.checkCancellation()
                        // Missing comparison never blocks the current replay.
                    }
                }
                try Task.checkCancellation()
                guard let self, self.pageVisible, self.loadGeneration == generation else { return }
                self.apply(session: session, ghostSession: ghostSession)
            } catch {
                guard !Task.isCancelled, let self, self.pageVisible,
                      self.loadGeneration == generation else { return }
                self.activityIndicator.stopAnimating()
                self.stateLabel.text = self.localizedErrorMessage(error)
                self.eventsTableView.backgroundView = self.emptyEventsView()
            }
        }
    }

    private static func loadSession(for report: PTTripReport) async throws -> PTRideReplaySession {
        guard let gpxFileName = report.gpxFileName else {
            throw PTRideReplayError.missingTrack
        }
        let data = try await PTDataPersistenceActor.shared.readData(
            fileName: gpxFileName, restoreFromICloud: true
        )
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let points = try PTGPXParser.parseTrack(data: data)
            try Task.checkCancellation()
            let result = try PTRideReplayBuilder.makeSession(report: report, trackPoints: points)
            try Task.checkCancellation()
            return result
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    // EN: Localize replay failures while preserving unknown persistence errors for diagnostics.
    // ES: Localiza los fallos de reproducción y conserva los errores de persistencia desconocidos para diagnóstico.
    // 中文：本地化回放失败信息，同时保留未知持久化错误供诊断。
    private func localizedErrorMessage(_ error: Error) -> String {
        switch error {
        case PTRideReplayError.missingTrack:
            return PTDashboardConfig.languageFunc(text: "ride_replay_missing_track")
        case PTRideReplayError.invalidTrack:
            return PTDashboardConfig.languageFunc(text: "ride_replay_invalid_track")
        default:
            return error.localizedDescription
        }
    }

    private func apply(session: PTRideReplaySession, ghostSession: PTRideGhostSession?) {
        self.session = session
        self.ghostSession = ghostSession
        let player = PTRideReplayPlayer(session: session)
        player.onUpdate = { [weak self, weak player] sample, elapsed, progress in
            guard let self, let player, self.pageVisible, self.player === player else { return }
            self.render(sample: sample, elapsed: elapsed, progress: progress, isPlaying: player.isPlaying)
        }
        self.player = player
        configureMap(for: session, ghostSession: ghostSession)
        summaryLabel.text = summary(for: session)
        ghostButton.isEnabled = ghostSession?.availability == .ready
        ghostButton.accessibilityLabel = PTRideGhostCopy.text(isGhostVisible ? .disable : .enable)
        ghostStatusLabel.text = ghostStatusText(for: ghostSession?.availability ?? .noHistoricalRoute)
        ghostStatusLabel.textColor = ghostSession?.availability == .ready ? .systemGreen : .systemOrange
        currentEventIndex = nil
        displayedEventCount = min(eventPageSize, session.events.count)
        eventsTableView.reloadData()
        eventsTableView.backgroundView = session.events.isEmpty ? emptyEventsView() : nil
        activityIndicator.stopAnimating()
        // EN: Event links open the same replay at the selected event timestamp.
        // ES: Los enlaces de eventos abren la misma reproducción en la marca de tiempo seleccionada.
        // 中文：事件链接会在选定的事件时间点打开同一个回放页面。
        if let initialTimestamp {
            let elapsed = initialTimestamp.timeIntervalSince(session.startTime)
            player.seek(progress: session.progress(for: elapsed))
        } else {
            render(sample: player.currentSample, elapsed: 0, progress: 0, isPlaying: false)
        }
    }

    private func configureMap(for session: PTRideReplaySession,
                              ghostSession: PTRideGhostSession?) {
        guard let firstSample = session.samples.first else { return }
        routeOverlay = nil
        ghostRouteOverlay = nil
        if session.samples.count > 1 {
            var coordinates = session.samples.map(\.coordinate)
            if let polyline = MAPolyline(coordinates: &coordinates, count: UInt(coordinates.count)) {
                routeOverlay = polyline
                mapView.add(polyline)
            }
        }

        if let ghostSession,
           ghostSession.availability == .ready,
           ghostSession.historicalRoute.samples.count > 1 {
            var coordinates = ghostSession.historicalRoute.samples.map { $0.coordinate }
            if let polyline = MAPolyline(coordinates: &coordinates, count: UInt(coordinates.count)) {
                ghostRouteOverlay = polyline
                mapView.add(polyline)
            }
        }

        replayAnnotation.title = "PTRideReplayPosition"
        replayAnnotation.coordinate = firstSample.coordinate
        mapView.addAnnotation(replayAnnotation)

        if let ghostFirstSample = ghostSession?.historicalRoute.samples.first,
           ghostSession?.availability == .ready {
            ghostAnnotation.title = "PTRideGhostPosition"
            ghostAnnotation.coordinate = ghostFirstSample.coordinate
            mapView.addAnnotation(ghostAnnotation)
        }

        eventAnnotations = session.events.map { event in
            let annotation = MAPointAnnotation()
            annotation.coordinate = CLLocationCoordinate2D(latitude: event.latitude, longitude: event.longitude)
            annotation.title = "PTRideReplayEvent:\(event.kind.rawValue)"
            annotation.subtitle = event.titleKey
            return annotation
        }
        if !eventAnnotations.isEmpty {
            mapView.addAnnotations(eventAnnotations)
        }
        if let routeOverlay {
            var visibleRect = routeOverlay.boundingMapRect
            if let ghostRouteOverlay {
                visibleRect = MAMapRectUnion(visibleRect, ghostRouteOverlay.boundingMapRect)
            }
            mapView.setVisibleMapRect(
                visibleRect,
                edgePadding: UIEdgeInsets(top: 28, left: 28, bottom: 28, right: 28),
                animated: false
            )
        } else {
            mapView.setCenter(firstSample.coordinate, animated: false)
        }
        hasConfiguredMap = true
    }

    private func render(sample: PTRideReplaySample?,
                        elapsed: TimeInterval,
                        progress: Float,
                        isPlaying: Bool) {
        if progressSlider.value != progress { progressSlider.setValue(progress, animated: false) }
        let playTitle = isPlaying ? "❚❚" : "▶︎"
        if playButton.title(for: .normal) != playTitle { playButton.setTitle(playTitle, for: .normal) }
        let playbackState = PTDashboardConfig.languageFunc(text: isPlaying ? "ride_replay_playing" : "ride_replay_paused")
        setText(playbackState, on: stateLabel)
        if playButton.accessibilityValue != playbackState { playButton.accessibilityValue = playbackState }
        setText("\(formatDuration(elapsed)) / \(formatDuration(session?.duration ?? 0))", on: timeLabel)

        guard let sample else {
            for label in [speedValueLabel, rpmValueLabel, leanValueLabel, gValueLabel] {
                setText("-", on: label)
            }
            return
        }

        let unit = PTDashboardConfig.shared.appShowUniLabel
        setText("\(PTDashboardConfig.shared.appShowMileageValueString(sample.speedKmh)) \(unit)/h", on: speedValueLabel)
        setText("\(sample.rpm)", on: rpmValueLabel)
        setText(String(format: "%.1f°", sample.leanAngle), on: leanValueLabel)
        setText(String(format: "X %.2f · Y %.2f · Z %.2f", sample.gForceX, sample.gForceY, sample.gForceZ), on: gValueLabel)
        let coordinate = sample.coordinate
        if replayAnnotation.coordinate.latitude != coordinate.latitude ||
            replayAnnotation.coordinate.longitude != coordinate.longitude {
            replayAnnotation.coordinate = coordinate
        }

        renderGhost(at: elapsed)

        guard let session else { return }
        // Events are sorted by timestamp in PTRideReplaySession.init.
        // Upper bound preserves last(where:) including equal timestamps.
        var lower = 0
        var upper = session.events.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if session.events[middle].timestamp <= sample.timestamp { lower = middle + 1 }
            else { upper = middle }
        }
        let activeIndex = lower > 0 ? lower - 1 : nil
        if activeIndex != currentEventIndex {
            let previous = currentEventIndex
            currentEventIndex = activeIndex
            for path in eventsTableView.indexPathsForVisibleRows ?? []
                where path.row == previous || path.row == activeIndex {
                guard path.row < displayedEventCount,
                      let cell = eventsTableView.cellForRow(at: path) else { continue }
                updateEventHighlight(cell, selected: path.row == activeIndex)
            }
        }
        let samplePoint = MAMapPointForCoordinate(sample.coordinate)
        if hasConfiguredMap, !MAMapRectContainsPoint(mapView.visibleMapRect, samplePoint) {
            mapView.setCenter(sample.coordinate, animated: true)
        }
    }

    private func setText(_ text: String, on label: UILabel) {
        if label.text != text { label.text = text }
    }

    private func summary(for session: PTRideReplaySession) -> String {
        let distance = PTDashboardConfig.shared.appShowMileageValueString(session.report.distanceKm)
        let unit = PTDashboardConfig.shared.appShowUniLabel
        let eventText = PTDashboardConfig.language(key: "ride_replay_event_count", session.events.count)
        return "\(distance)\(unit) · \(formatDuration(session.duration)) · \(eventText)"
    }

    private func title(for event: PTRideReplayEvent) -> String {
        if event.kind == .dnaMarker {
            return PTDashboardConfig.languageFunc(text: event.titleKey)
        }
        guard event.kind == .review else {
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_offroad")
        }
        switch event.titleKey {
        case PTRideReviewEventType.hardBraking.rawValue:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_hard_braking")
        case PTRideReviewEventType.hardAcceleration.rawValue:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_hard_acceleration")
        case PTRideReviewEventType.heavyBump.rawValue:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_heavy_bump")
        case PTRideReviewEventType.highLean.rawValue:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_high_lean")
        case PTRideReviewEventType.suspectedSlip.rawValue:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_suspected_slip")
        default:
            return event.titleKey
        }
    }

    private func renderGhost(at elapsed: TimeInterval) {
        guard let ghostSession, comparisonReport != nil else {
            setText("", on: ghostStatusLabel)
            return
        }
        let comparison = ghostSession.comparison(at: elapsed)
        let status = ghostStatusText(for: comparison.availability)
        guard isGhostVisible, comparison.availability == .ready,
              let historicalSample = comparison.historicalSample else {
            setText(status, on: ghostStatusLabel)
            if ghostStatusLabel.textColor != .systemOrange { ghostStatusLabel.textColor = .systemOrange }
            if mapView.annotations.contains(where: { ($0 as AnyObject) === ghostAnnotation }) {
                mapView.removeAnnotation(ghostAnnotation)
            }
            if !twinCompareStack.isHidden { twinCompareStack.isHidden = true }
            return
        }

        let coordinate = historicalSample.coordinate
        if ghostAnnotation.coordinate.latitude != coordinate.latitude ||
            ghostAnnotation.coordinate.longitude != coordinate.longitude {
            ghostAnnotation.coordinate = coordinate
        }
        if !mapView.annotations.contains(where: { ($0 as AnyObject) === ghostAnnotation }) {
            mapView.addAnnotation(ghostAnnotation)
        }
        currentTwinView.update(snapshot: PTRideGhostTwinMapper.snapshot(for: sampleForTwin(at: elapsed)), animated: false)
        historicalTwinView.update(snapshot: PTRideGhostTwinMapper.snapshot(for: historicalSample), animated: false)
        twinCompareStack.isHidden = false

        let progress = Int(((comparison.currentProgress ?? 0) * 100).rounded())
        let timeDelta = comparison.timeDeltaSeconds ?? 0
        let speedDelta = comparison.speedDeltaKmh ?? 0
        let rpmDelta = comparison.rpmDelta ?? 0
        var statusParts = [
            status,
            "\(PTRideGhostCopy.text(.progress)) \(progress)%",
            "\(PTRideGhostCopy.text(.timeDelta)) \(signedSeconds(timeDelta))",
            "\(PTRideGhostCopy.text(.speedDelta)) \(signedNumber(speedDelta, suffix: " km/h"))",
            "\(PTRideGhostCopy.text(.rpmDelta)) \(signedNumber(Double(rpmDelta), suffix: " rpm"))"
        ]
        if let roadQuality = comparison.historicalRoadQuality,
           roadQuality != .unknown {
            statusParts.append(PTRideGhostCopy.roadSurfaceText(roadQuality))
        }
        setText(statusParts.joined(separator: " · "), on: ghostStatusLabel)
        if ghostStatusLabel.textColor != .systemGreen { ghostStatusLabel.textColor = .systemGreen }
    }

    private func sampleForTwin(at elapsed: TimeInterval) -> PTRideReplaySample {
        if let sample = session?.sample(at: elapsed) {
            return sample
        }
        return PTRideReplaySample(
            latitude: 0,
            longitude: 0,
            timestamp: report.startTime
        )
    }

    private func ghostStatusText(for availability: PTRideGhostAvailability) -> String {
        switch availability {
        case .ready:
            return PTRideGhostCopy.text(.ready)
        case .noCurrentRoute:
            return PTRideGhostCopy.text(.noCurrentRoute)
        case .noHistoricalRoute:
            return PTRideGhostCopy.text(.noHistoricalRoute)
        case .insufficientOverlap:
            return PTRideGhostCopy.text(.insufficientOverlap)
        case .outsideOverlap:
            return PTRideGhostCopy.text(.outsideOverlap)
        }
    }

    private func signedSeconds(_ value: TimeInterval) -> String {
        String(format: "%+.1fs", value)
    }

    private func signedNumber(_ value: Double, suffix: String) -> String {
        String(format: "%+.0f%@", value, suffix)
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let rounded = duration.rounded()
        guard rounded.isFinite, rounded < Double(Int64.max) else { return "--:--" }
        let totalSeconds = Int64(max(rounded, 0))
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        return hours > 0
            ? String(format: "%02lld:%02lld:%02lld", hours, minutes, seconds)
            : String(format: "%02lld:%02lld", minutes, seconds)
    }

    @objc private func sliderChanged() {
        player?.seek(progress: progressSlider.value)
    }

    @objc private func toggleGhost() {
        guard ghostSession?.availability == .ready else { return }
        isGhostVisible.toggle()
        ghostButton.accessibilityLabel = PTRideGhostCopy.text(isGhostVisible ? .disable : .enable)
        if !isGhostVisible {
            mapView.removeAnnotation(ghostAnnotation)
            twinCompareStack.isHidden = true
            ghostStatusLabel.text = PTRideGhostCopy.text(.fallback)
            ghostStatusLabel.textColor = .systemOrange
        } else {
            renderGhost(at: player?.elapsed ?? 0)
        }
    }

    @objc private func togglePlayback() {
        player?.togglePlayback()
    }

    @objc private func previousSample() {
        player?.stepBackward()
    }

    @objc private func nextSample() {
        player?.stepForward()
    }

    // MARK: - UITableViewDataSource

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        displayedEventCount
    }

    func tableView(_ tableView: UITableView,
                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ReplayEvent")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "ReplayEvent")
        guard let events = session?.events, events.indices.contains(indexPath.row) else {
            cell.textLabel?.text = nil
            cell.detailTextLabel?.text = nil
            cell.accessoryType = .none
            return cell
        }
        let event = events[indexPath.row]
        cell.backgroundColor = UIColor(white: 0.08, alpha: 1)
        cell.textLabel?.text = title(for: event)
        updateEventHighlight(cell, selected: indexPath.row == currentEventIndex)
        cell.textLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        cell.detailTextLabel?.text = "\(formatDate(event.timestamp)) · \(String(format: "%.4f, %.4f", event.latitude, event.longitude))"
        cell.detailTextLabel?.textColor = .lightGray
        return cell
    }

    private func updateEventHighlight(_ cell: UITableViewCell, selected: Bool) {
        cell.textLabel?.textColor = selected ? PTDashboardConfig.shared.appMainColor : .white
        cell.accessoryType = selected ? .checkmark : .none
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell,
                   forRowAt indexPath: IndexPath) {
        guard tableView === eventsTableView else { return }
        scheduleEventPage(near: indexPath.row)
    }

    private func scheduleEventPage(near row: Int) {
        guard pageVisible, eventPageTask == nil,
              let count = session?.events.count, displayedEventCount < count,
              row >= displayedEventCount - 10 else { return }
        let generation = loadGeneration
        let id = UUID()
        eventPageID = id
        // One pending mutation per page. Do not capture the full replay
        // session once for every visible cell during layout.
        eventPageTask = Task { @MainActor [weak self] in
            defer {
                if self?.eventPageID == id {
                    self?.eventPageID = nil
                    self?.eventPageTask = nil
                }
            }
            guard !Task.isCancelled, let self, self.pageVisible,
                  self.loadGeneration == generation,
                  self.eventPageID == id,
                  let count = self.session?.events.count,
                  row >= self.displayedEventCount - 10,
                  self.displayedEventCount < count else { return }
            let old = self.displayedEventCount
            let next = min(old + self.eventPageSize, count)
            self.displayedEventCount = next
            UIView.performWithoutAnimation {
                self.eventsTableView.insertRows(at: (old..<next).map { IndexPath(row: $0, section: 0) }, with: .none)
            }
        }
    }

    func tableView(_ tableView: UITableView,
                   didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard pageVisible, let session, let player,
              session.events.indices.contains(indexPath.row) else { return }
        let event = session.events[indexPath.row]
        let elapsed = event.timestamp.timeIntervalSince(session.startTime)
        let progress = session.progress(for: elapsed)
        player.seek(progress: progress)
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    // MARK: - MAMapViewDelegate

    func mapView(_ mapView: MAMapView!, rendererFor overlay: MAOverlay!) -> MAOverlayRenderer! {
        guard let polyline = overlay as? MAPolyline else { return nil }
        let renderer = MAPolylineRenderer(polyline: polyline)
        renderer?.lineWidth = 5
        renderer?.strokeColor = (polyline === ghostRouteOverlay)
            ? UIColor.systemPurple.withAlphaComponent(0.75)
            : PTDashboardConfig.shared.appMainColor
        return renderer
    }

    func mapView(_ mapView: MAMapView!, viewFor annotation: MAAnnotation!) -> MAAnnotationView! {
        if (annotation as AnyObject) === replayAnnotation {
            let identifier = "PTRideReplayPosition"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MAPinAnnotationView)
                ?? MAPinAnnotationView(annotation: annotation, reuseIdentifier: identifier)
            view?.annotation = annotation
            view?.pinColor = .red
            view?.animatesDrop = false
            view?.canShowCallout = false
            return view
        }

        if (annotation as AnyObject) === ghostAnnotation {
            let identifier = "PTRideGhostPosition"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MAPinAnnotationView)
                ?? MAPinAnnotationView(annotation: annotation, reuseIdentifier: identifier)
            view?.annotation = annotation
            view?.pinColor = .purple
            view?.animatesDrop = false
            view?.canShowCallout = false
            return view
        }

        guard let title = annotation.title as? String,
              title.hasPrefix("PTRideReplayEvent:") else { return nil }
        let identifier = "PTRideReplayEvent"
        let view = (mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MAPinAnnotationView)
            ?? MAPinAnnotationView(annotation: annotation, reuseIdentifier: identifier)
        view?.annotation = annotation
        view?.pinColor = title.hasSuffix("offRoad") ? .green : .purple
        view?.animatesDrop = false
        view?.canShowCallout = false
        return view
    }
}
