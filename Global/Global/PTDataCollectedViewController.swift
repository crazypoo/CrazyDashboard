//
//  PTDataCollectedViewController.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 24/7/2026.
//

import UIKit
import PooTools
import SnapKit
import CoreLocation

private final class PTTripHistoryRowBox: NSObject {
    let report: PTTripReport
    let historyRevision: UInt64
    init(_ report: PTTripReport, historyRevision: UInt64) {
        self.report = report
        self.historyRevision = historyRevision
    }
}

@MainActor
class PTDataCollectedViewController: PTMotoBaseViewController {
    private var navigationTopConstraint: Constraint?
    private var lastNavigationTopInset: CGFloat?


    lazy var appLogo:UIImageView = {
        let view = UIImageView()
        view.image = UIImage(named: "app_inside_logo")
        view.bounds = .init(origin: .zero, size: .init(width: 108.adapter, height: PTAppBaseConfig.share.navBarButtonSize))
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = false
        return view
    }()

    var listEmptyConfig:PTEmptyDataViewConfig!
    private var snapshotRequestsInFlight: [String: UUID] = [:]
    private var snapshotReadTasks: [String: Task<Void, Never>] = [:]
    private struct ThumbnailRequest {
        let reportID: String
        let vehicleID: UUID?
        let fileName: String
    }
    private var pendingThumbnails: [ThumbnailRequest] = []
    private var failedThumbnailKeys = Set<String>()
    private var firstLoadSkeleton: PTCollectionSkeletonRequestToken?
    private var shareTask: Task<Void, Never>?
    private var historyVisible = false
    private var retryThumbnailsOnAppearance = false
    private var shareGeneration: UInt64 = 0
    private var contentRevision = 0
    private var renderedHistoryRevision: UInt64?
    private var renderedLanguage: String?
    private var renderedMetric: Bool?
    lazy var detailCollection:PTCollectionView = {
        let collectionConfig = PTDashboardConfig.baseCollectionConfig(emptyConfig:self.listEmptyConfig)
        collectionConfig.viewType = .Custom
        collectionConfig.footerRefresh = false
        collectionConfig.topRefresh = false

        let view = PTCollectionView(viewConfig: collectionConfig)
        view.registerClassCells(classs: [PTTripDataCell.ID:PTTripDataCell.self])
        view.customerLayout = { sectionIndex,section in
            let itemHeight:CGFloat = 220
            return UICollectionView.girdCollectionLayout(data: section.rows, itemHeight: itemHeight,cellRowCount: 1,originalX: PTAppBaseConfig.share.defaultViewSpace,cellTrailingSpace: CGFloat.GlobalItemSpacing)
        }
        view.indexPathSwipe = { sModel,indexPath in
            return false
        }
        view.swipeRightHandler = { [weak self] collectionView,sectionModel,indexPath in
            guard let rows = sectionModel.rows, rows.indices.contains(indexPath.row),
                  let box = rows[indexPath.row].dataModel as? PTTripHistoryRowBox else { return [] }
            let deleteAction = PTSwipeAction(name: PTDashboardConfig.languageFunc(text: "Delete"),image: nil, nameColor:.white,nameFont:.appfont(size: 14), backgroundColor: .systemRed) { sender in
                self?.requestDeleteTrip(reportID: box.report.id, vehicleID: box.report.vehicleID)
            }
            return [deleteAction]
        }
        view.cellInCollection = { [weak self] collectionView, sectionModel, indexPath in
            guard let owner = self,
                  let rows = sectionModel.rows, rows.indices.contains(indexPath.row),
                  let box = rows[indexPath.row].dataModel as? PTTripHistoryRowBox else {
                return nil
            }
            let itemRow = rows[indexPath.row]
            let getCell = collectionView.dequeueReusableCell(withReuseIdentifier: itemRow.ID, for: indexPath)
            guard let cell = getCell as? PTTripDataCell else { return nil }

            let report = box.report
            cell.trashAction = { [weak owner] in
                Task { @MainActor [weak owner] in
                    owner?.requestDeleteTrip(reportID: report.id, vehicleID: report.vehicleID)
                }
            }

            // 处理 GPX 导出交互
            cell.gpxExportAction = { [weak owner, weak cell] (gpxFileName, senderView) in
                guard let owner, owner.canPresentHistoryShare else { return }
                owner.shareTask?.cancel()
                owner.shareGeneration &+= 1
                let generation = owner.shareGeneration
                owner.shareTask = Task { @MainActor [weak owner, weak cell, weak senderView] in
                    let localURL = try? await PTDataPersistenceActor.shared.ensureLocalFileURL(fileName: gpxFileName, downloadTimeout: 8)
                    guard !Task.isCancelled else { return }
                    if owner?.shareGeneration == generation { owner?.shareTask = nil }
                    guard let owner, owner.shareGeneration == generation,
                              owner.canPresentHistoryShare,
                              let senderView, cell?.cellModel?.id == report.id,
                              let window = owner.viewIfLoaded?.window,
                              senderView.window === window,
                              window.windowScene?.activationState == .foregroundActive,
                              owner.presentedViewController == nil,
                              let latest = PTTripManager.shared.historyReport(id: report.id),
                              latest.vehicleID == report.vehicleID,
                              latest.gpxFileName == gpxFileName else { return }
                        // Consume the generation before either terminal presentation.
                        owner.shareGeneration &+= 1
                        guard let url = localURL else {
                            PTProgressHUD.show(text: PTDashboardConfig.languageFunc(text: "alert_title"), in: owner.view)
                            return
                        }
                        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                        if let popover = activityVC.popoverPresentationController {
                            popover.sourceView = senderView
                            popover.sourceRect = senderView.bounds
                        }
                        owner.present(activityVC, animated: true, completion: nil)
                }
            }

            // Missing thumbnails are regenerable presentation data, not ride recording.
            cell.requestMapSnapshotAction = { [weak owner] gpxFileName in
                owner?.requestHistoryThumbnail(report: report, gpxFileName: gpxFileName)
            }

            // EN: Open the synchronized offline replay when the route thumbnail is tapped.
            // ES: Abre la reproducción offline sincronizada al tocar la miniatura de la ruta.
            // 中文：点击路线缩略图时打开同步的离线回放页面。
            cell.mapImageTapAction = { [weak owner, weak cell, report] in
                Task { @MainActor [weak owner, weak cell] in
                    guard let owner, owner.canPresentHistoryShare,
                          cell?.cellModel?.id == report.id,
                          cell?.window === owner.viewIfLoaded?.window,
                          let latest = PTTripManager.shared.historyReport(id: report.id),
                          latest.vehicleID == report.vehicleID else { return }
                    owner.presentReplay(for: latest)
                }
            }
            cell.configure(report: report, historyRevision: box.historyRevision)
            return cell
        }
        view.collectionWillDisplay = { _, cell, _, _ in
            (cell as? PTTripDataCell)?.resumePresentation()
        }
        view.collectionDidEndDisplay = { [weak self] _, cell, _, _ in
            guard let self, let cell = cell as? PTTripDataCell else { return }
            // A delayed end-display notification may refer to a cell already
            // rebound by a diffable move or reconfiguration.
            guard !self.detailCollection.contentCollectionView.visibleCells.contains(where: { $0 === cell }) else { return }
            cell.suspendPresentation()
            guard let reportID = cell.cellModel?.id else { return }
            // Another visible cell can still own the same thumbnail during a move.
            guard !self.detailCollection.contentCollectionView.visibleCells.contains(where: {
                ($0 as? PTTripDataCell)?.cellModel?.id == reportID
            }) else { return }
            self.cancelHistoryThumbnails(for: reportID)
        }
        // EN: Open the stable report snapshot when the summary card is selected.
        // ES: Abre la instantánea estable del informe al seleccionar la tarjeta de resumen.
        // 中文：选中摘要卡片时打开稳定的行程报告快照。
        view.collectionDidSelect = { [weak self] _, section, indexPath in
            guard let self, self.canPresentHistoryShare,
                  let rows = section.rows, rows.indices.contains(indexPath.row),
                  let box = rows[indexPath.row].dataModel as? PTTripHistoryRowBox else { return }
            let manager = PTTripManager.shared
            guard let report = manager.historyReport(id: box.report.id),
                  report.vehicleID == box.report.vehicleID else { return }
            let reports = manager.historyReports(vehicleID: report.vehicleID)
            let analysis = PTRideAnalysisViewController(report: report, comparisonPool: reports)
            self.navigationController?.pushViewController(analysis, animated: true)
        }
        return view
    }()

    private func requestHistoryThumbnail(report: PTTripReport, gpxFileName: String) {
        let key = report.id + "|" + gpxFileName
        guard historyVisible else {
            retryThumbnailsOnAppearance = true
            return
        }
        guard !failedThumbnailKeys.contains(key),
              let latest = PTTripManager.shared.historyReport(id: report.id),
              latest.vehicleID == report.vehicleID, latest.gpxFileName == gpxFileName else { return }
        let hasActiveRequest = snapshotRequestsInFlight[key] != nil
        let isCancelledRead = snapshotReadTasks[key]?.isCancelled == true
        // Reappearance can precede the completion of a cancelled GPX read.
        // Keep its physical slot occupied but queue renewed visible demand.
        if hasActiveRequest && !isCancelledRead { return }
        if hasActiveRequest || snapshotRequestsInFlight.count >= 4 {
            guard !pendingThumbnails.contains(where: { $0.reportID == report.id && $0.fileName == gpxFileName }) else { return }
            // Queue only visible list work. Keep no full report/trace copies.
            if pendingThumbnails.count >= 24 { pendingThumbnails.removeFirst() }
            pendingThumbnails.append(.init(reportID: report.id, vehicleID: report.vehicleID, fileName: gpxFileName))
            return
        }
        let requestID = UUID()
        snapshotRequestsInFlight[key] = requestID
        snapshotReadTasks[key] = Task { @MainActor [weak self] in
            var handedOff = false
            defer {
                if !handedOff {
                    if !Task.isCancelled { self?.rememberThumbnailFailure(key) }
                    self?.finishHistoryThumbnail(key: key, requestID: requestID)
                }
            }
            guard !Task.isCancelled,
                  let url = try? await PTDataPersistenceActor.shared.ensureLocalFileURL(fileName: gpxFileName, downloadTimeout: 8),
                  !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) {
                guard !Task.isCancelled else { return [CLLocationCoordinate2D]() }
                let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
                guard let before = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: keys),
                      before.isRegularFile == true, let size = before.fileSize,
                      let modified = before.contentModificationDate else { return [] }
                let coordinates = PTGPXParser().parse(fileURL: url)
                guard !Task.isCancelled,
                      let after = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: keys),
                      after.isRegularFile == true,
                      after.contentModificationDate == modified,
                      after.fileSize == size else { return [] }
                return coordinates
            }
            let coordinates = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self, self.historyVisible,
                  self.snapshotRequestsInFlight[key] == requestID,
                  let latest = PTTripManager.shared.historyReport(id: report.id),
                  latest.vehicleID == report.vehicleID, latest.gpxFileName == gpxFileName,
                  coordinates.count > 1 else { return }
            self.snapshotReadTasks[key] = nil
            handedOff = true
            PTRouteSnapshotManager.shared.generateCancellableSnapshot(coordinates: coordinates, gpxFileName: gpxFileName,
                reviewEvents: latest.reviewEvents, token: requestID) { [weak self] newURL in
                DispatchQueue.main.async {
                    guard let self, self.snapshotRequestsInFlight[key] == requestID else { return }
                    if newURL == nil { self.rememberThumbnailFailure(key) }
                    self.finishHistoryThumbnail(key: key, requestID: requestID)
                    guard newURL != nil else { return }
                    guard self.historyVisible else {
                        self.retryThumbnailsOnAppearance = true
                        return
                    }
                    guard let latest = PTTripManager.shared.historyReport(id: report.id),
                          latest.vehicleID == report.vehicleID, latest.gpxFileName == gpxFileName,
                          self.detailCollection.contentCollectionView.visibleCells.contains(where: {
                              ($0 as? PTTripDataCell)?.cellModel?.id == report.id
                          }),
                          let row = self.detailCollection.getAllRows(in: 0).first(where: { $0.diffId == report.id })
                    else { return }
                    self.detailCollection.reloadRows([row], in: 0)
                }
            }
        }
    }

    private func cancelHistoryThumbnails(for reportID: String? = nil) {
        if let reportID {
            pendingThumbnails.removeAll { $0.reportID == reportID }
        } else {
            pendingThumbnails.removeAll()
        }
        let keys = snapshotRequestsInFlight.keys.filter { key in
            reportID.map { key.hasPrefix($0 + "|") } ?? true
        }
        for key in keys {
            if let task = snapshotReadTasks[key] {
                // Preserve the read slot until its worker actually exits.
                task.cancel()
            } else if let id = snapshotRequestsInFlight.removeValue(forKey: key) {
                PTRouteSnapshotManager.shared.cancelSnapshotRequest(id)
            }
        }
        drainPendingThumbnails()
    }

    private func rememberThumbnailFailure(_ key: String) {
        if failedThumbnailKeys.count >= 128 { failedThumbnailKeys.removeAll() }
        failedThumbnailKeys.insert(key)
    }

    private func drainPendingThumbnails() {
        guard historyVisible else { return }
        while snapshotRequestsInFlight.count < 4,
              let index = pendingThumbnails.firstIndex(where: {
                  snapshotRequestsInFlight[$0.reportID + "|" + $0.fileName] == nil
              }) {
            // Skip requests still draining their cancelled worker. Requeueing
            // such a request here would otherwise spin the main actor.
            let next = pendingThumbnails.remove(at: index)
            guard let report = PTTripManager.shared.historyReport(id: next.reportID),
                  report.vehicleID == next.vehicleID, report.gpxFileName == next.fileName,
                  detailCollection.contentCollectionView.visibleCells.contains(where: {
                      ($0 as? PTTripDataCell)?.cellModel?.id == next.reportID
                  }) else { continue }
            requestHistoryThumbnail(report: report, gpxFileName: next.fileName)
        }
    }

    private func finishHistoryThumbnail(key: String, requestID: UUID) {
        guard snapshotRequestsInFlight[key] == requestID else { return }
        snapshotReadTasks[key] = nil
        snapshotRequestsInFlight[key] = nil
        drainPendingThumbnails()
        // A cancelled read retains its slot until its worker actually returns.
        if historyVisible, retryThumbnailsOnAppearance, snapshotReadTasks.isEmpty {
            retryThumbnailsOnAppearance = false
            renderedHistoryRevision = nil
            listSet()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        historyVisible = true
        failedThumbnailKeys.removeAll()
        setLeftButtons(views: [appLogo])
        if retryThumbnailsOnAppearance, snapshotReadTasks.isEmpty {
            retryThumbnailsOnAppearance = false
            renderedHistoryRevision = nil
        }
        listSet()
        updateFirstLoadPresentation()
        for case let cell as PTTripDataCell in detailCollection.contentCollectionView.visibleCells {
            cell.resumePresentation()
        }
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        historyVisible = false
        pendingThumbnails.removeAll()
        if let token = firstLoadSkeleton {
            detailCollection.hideSkeleton(requestToken: token)
            firstLoadSkeleton = nil
        }
        for case let cell as PTTripDataCell in detailCollection.contentCollectionView.visibleCells {
            cell.suspendPresentation()
        }
        shareGeneration &+= 1
        shareTask?.cancel()
        shareTask = nil
        if !snapshotRequestsInFlight.isEmpty { retryThumbnailsOnAppearance = true }
        cancelHistoryThumbnails()
    }

    @MainActor deinit {
        shareTask?.cancel()
        for task in snapshotReadTasks.values { task.cancel() }
        for (key, id) in snapshotRequestsInFlight where snapshotReadTasks[key] == nil {
            PTRouteSnapshotManager.shared.cancelSnapshotRequest(id)
        }
        NotificationCenter.default.removeObserver(self)
    }

    private var canPresentHistoryShare: Bool {
        guard historyVisible, let window = viewIfLoaded?.window,
              window.windowScene?.activationState == .foregroundActive,
              presentedViewController == nil,
              !isBeingDismissed, !isMovingFromParent else { return false }
        if let navigationController, navigationController.topViewController !== self { return false }
        if let tabBarController {
            let selected = tabBarController.selectedViewController
            if selected !== self && selected !== navigationController { return false }
        }
        return true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let measured = PTNavigationBarManager.shared.measuredNavigationTopInset(
                  in: view, navigationController: navigationController
              ) else { return }
        let inset = measured
        guard lastNavigationTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastNavigationTopInset = inset
        navigationTopConstraint?.update(inset: inset)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // EN: Reload once asynchronous history restoration finishes.
        // ES: Recarga la lista cuando termina la restauración asíncrona del historial.
        // 中文：异步历史恢复完成后刷新列表。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleTripHistoryLoaded),
            name: MotorcycleTripHistoryLoaded,
            object: nil
        )

        view.backgroundColor = .black
        
        setEmptyConfig(empty: PTTripManager.shared.isHistoryLoading ? .Loading : .Empty)
        let collectionInset:CGFloat = CGFloat.kTabbarHeight_Total
        detailCollection.contentCollectionView.contentInsetAdjustmentBehavior = .never
        detailCollection.contentCollectionView.contentInset.bottom = collectionInset
        detailCollection.contentCollectionView.verticalScrollIndicatorInsets.bottom = collectionInset

        view.addSubviews([detailCollection])
        detailCollection.snp.makeConstraints { make in
            make.left.right.bottom.equalToSuperview()
            navigationTopConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
        }
        listSet()
    }

    @objc private func handleTripHistoryLoaded() {
        guard isViewLoaded else { return }
        setEmptyConfig(empty: PTTripManager.shared.isHistoryLoading ? .Loading : .Empty)
        listSet()
        updateFirstLoadPresentation()
    }

    private func updateFirstLoadPresentation() {
        let manager = PTTripManager.shared
        if historyVisible, manager.isHistoryLoading, manager.tripHistory.isEmpty {
            guard firstLoadSkeleton == nil else { return }
            let config = PTCollectionSkeletonConfiguration(
                layout: .init(itemHeight: 220, verticalSpacing: CGFloat.GlobalItemSpacing,
                              columnCount: 1, contentInsets: .init(top: 8, leading: 16, bottom: 8, trailing: 16),
                              cornerRadius: 16),
                appearance: .init(baseColor: UIColor(white: 0.12, alpha: 1),
                                  highlightColor: UIColor(white: 0.22, alpha: 1)),
                animation: .init(style: UIAccessibility.isReduceMotionEnabled ? .none : .shimmer),
                content: .card, itemCountMode: .fillViewport(),
                showDelay: 0.12, accessibilityLabel: PTDashboardConfig.languageFunc(text: "alert_loading"))
            firstLoadSkeleton = detailCollection.beginSkeletonSession(configuration: config)
        } else if let token = firstLoadSkeleton {
            detailCollection.hideSkeleton(requestToken: token)
            firstLoadSkeleton = nil
        }
    }

    func listSet(finishTask:PTCollectionCallback? = nil) {
        let manager = PTTripManager.shared
        let language = PTDashboardConfig.selectedLanguageIdentifier
        let metric = PTDashboardConfig.shared.appUniIsMetric
        // Avoid an entire diffable snapshot for an unchanged history/locale/unit.
        // A caller requesting completion still gets the original apply contract.
        if finishTask == nil, renderedHistoryRevision == manager.tripHistoryRevision,
           renderedLanguage == language, renderedMetric == metric { return }
        let signpost = PTPerformanceMonitor.shared.begin("TripListPrepare")
        defer { PTPerformanceMonitor.shared.end("TripListPrepare", identifier: signpost) }
        let metrics = PTOrdinaryPerformanceMetrics.shared
        let measurement = metrics.begin(.tripListPreparation)
        defer { metrics.end(measurement) }
        renderedHistoryRevision = manager.tripHistoryRevision
        renderedLanguage = language
        renderedMetric = metric
        var sections = [PTSection]()
        contentRevision &+= 1
        let rowsTrip = manager.tripHistory.map { value in
            PTRows(ID: PTTripDataCell.ID, diffId: value.id,
                   diffHash: contentRevision, dataModel: PTTripHistoryRowBox(value, historyRevision: manager.tripHistoryRevision))
        }
        let sectionTrip = PTSection(identifier: "trip.history", rows: rowsTrip)
        sections.append(sectionTrip)
        detailCollection.showCollectionDetail(collectionData: sections,finishTask: finishTask)
        updateFirstLoadPresentation()
    }

    // EN: Confirm deletion by stable report ID so equal timestamps and reused index paths cannot remove the wrong ride.
    // ES: Confirma el borrado mediante el ID estable para que fechas iguales y celdas reutilizadas no eliminen otra ruta.
    // 中文：使用稳定报告 ID 确认删除，避免相同时间戳或复用索引误删其他骑行记录。
    private func requestDeleteTrip(reportID: String, vehicleID: UUID?) {
        guard let selected = PTTripManager.shared.historyReport(id: reportID),
              selected.vehicleID == vehicleID else { return }
        UIAlertController.base_alertVC(
            title: PTDashboardConfig.languageFunc(text: "Delete") + "?",
            okBtns: [PTDashboardConfig.languageFunc(text: "button_confirm")],
            cancelBtn: PTDashboardConfig.languageFunc(text: "button_cancel"),
            showIn: self,
            moreBtn: { [weak self] _, _ in
                guard let self,
                      let report = PTTripManager.shared.historyReport(id: reportID),
                      report.vehicleID == vehicleID else { return }
                PTTripManager.shared.deleteTrip(report)
                self.listSet()
            }
        )
    }

    override func handleMotorcycleDisconnect() {
        super.handleMotorcycleDisconnect()
        // The history is a persistent business list; disconnect does not erase it.
        listSet()
    }
    
    func setEmptyConfig(empty:PTCollectionEmptyType) {
        self.listEmptyConfig = PTDashboardConfig.setEmptyConfig(empty: empty) { [weak self] in
            PTGCDManager.shared.runOnMain { [weak self] in
                self?.renderedHistoryRevision = nil
                self?.listSet()
            }
        }
        detailCollection.viewConfig.emptyViewConfig = self.listEmptyConfig
        detailCollection.reloadEmptyConfig()
    }

    // EN: Present replay as a separate read-only screen so history deletion stays unchanged.
    // ES: Presenta la reproducción en una pantalla de solo lectura para no alterar el borrado del historial.
    // 中文：以独立只读页面展示回放，不改变现有历史删除流程。
    private func presentReplay(for report: PTTripReport) {
        guard canPresentHistoryShare else { return }
        let replayViewController = PTRideReplayViewController(report: report)
        let navigationController = PTBaseNavControl(rootViewController: replayViewController)
        present(navigationController, animated: true)
    }
}
