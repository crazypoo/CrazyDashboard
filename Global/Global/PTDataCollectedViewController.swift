//
//  PTDataCollectedViewController.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 24/7/2026.
//

import UIKit
import PooTools
import SnapKit

private final class PTTripHistoryRowBox: NSObject {
    let report: PTTripReport
    let historyRevision: UInt64
    init(_ report: PTTripReport, historyRevision: UInt64) {
        self.report = report
        self.historyRevision = historyRevision
    }
}

class PTDataCollectedViewController: PTMotoBaseViewController {

    lazy var appLogo:UIImageView = {
        let view = UIImageView()
        view.image = UIImage(named: "app_inside_logo")
        view.bounds = .init(origin: .zero, size: .init(width: 108.adapter, height: PTAppBaseConfig.share.navBarButtonSize))
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = false
        return view
    }()

    var listEmptyConfig:PTEmptyDataViewConfig!
    private var snapshotRequestsInFlight = Set<String>()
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
            cell.configure(report: report, historyRevision: box.historyRevision)
            cell.trashAction = { [weak owner] in
                Task { @MainActor [weak owner] in
                    owner?.requestDeleteTrip(reportID: report.id, vehicleID: report.vehicleID)
                }
            }

            // 处理 GPX 导出交互
            cell.gpxExportAction = { [weak owner, weak cell] (gpxFileName, senderView) in
                guard let owner, owner.canPresentHistoryShare else { return }
                owner.shareGeneration &+= 1
                let generation = owner.shareGeneration
                PTiCloudFileManager.shared.fetchCloudFileIfNeeded(fileName: gpxFileName) { [weak owner, weak cell, weak senderView] localURL in
                    DispatchQueue.main.async {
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
                            PTProgressHUD.show(text: PTDashboardConfig.languageFunc(text: "alert_title"))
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
            }

            // 处理地图图片丢失时的静默重绘 (非常关键)
            cell.requestMapSnapshotAction = { [weak owner] gpxFileName in
                let key = report.id + "|" + gpxFileName
                guard let owner,
                      owner.snapshotRequestsInFlight.count < 4,
                      owner.snapshotRequestsInFlight.insert(key).inserted else {
                    return
                }

                PTiCloudFileManager.shared.fetchCloudFileIfNeeded(fileName: gpxFileName) { [weak owner] localGpxURL in
                    guard let localGpxURL else {
                        DispatchQueue.main.async { owner?.snapshotRequestsInFlight.remove(key) }
                        return
                    }

                    // EN: Parse the route away from the main thread before creating the map snapshot.
                    // ES: Analizamos la ruta fuera del hilo principal antes de crear la instantánea del mapa.
                    // 中文：先在后台解析轨迹，再回主线程创建地图快照。
                    DispatchQueue.global(qos: .utility).async {
                        let coordinates = PTGPXParser().parse(fileURL: localGpxURL)
                        DispatchQueue.main.async { [weak owner] in
                            guard let owner else { return }
                            guard owner.viewIfLoaded?.window != nil,
                                  PTTripManager.shared.historyReport(id: report.id)?.gpxFileName == gpxFileName else {
                                owner.snapshotRequestsInFlight.remove(key)
                                return
                            }
                            PTRouteSnapshotManager.shared.generateAndSaveSnapshot(coordinates: coordinates, gpxFileName: gpxFileName, reviewEvents: report.reviewEvents) { [weak owner] newURL in
                                DispatchQueue.main.async {
                                    guard let owner else { return }
                                    owner.snapshotRequestsInFlight.remove(key)
                                    guard newURL != nil, owner.viewIfLoaded?.window != nil,
                                          PTTripManager.shared.historyReport(id: report.id)?.gpxFileName == gpxFileName,
                                          let row = owner.detailCollection.getAllRows(in: 0).first(where: { $0.diffId == report.id })
                                    else { return }
                                    owner.detailCollection.reloadRows([row], in: 0)
                                }
                            }
                        }
                    }
                }
            }

            // EN: Open the synchronized offline replay when the route thumbnail is tapped.
            // ES: Abre la reproducción offline sincronizada al tocar la miniatura de la ruta.
            // 中文：点击路线缩略图时打开同步的离线回放页面。
            cell.mapImageTapAction = { [weak owner, report] in
                guard let owner else { return }
                Task { @MainActor in
                    guard owner.viewIfLoaded?.window != nil,
                          let latest = PTTripManager.shared.historyReport(id: report.id),
                          latest.vehicleID == report.vehicleID else { return }
                    owner.presentReplay(for: latest)
                }
            }
            return cell
        }
        // EN: Open the stable report snapshot when the summary card is selected.
        // ES: Abre la instantánea estable del informe al seleccionar la tarjeta de resumen.
        // 中文：选中摘要卡片时打开稳定的行程报告快照。
        view.collectionDidSelect = { [weak self] _, section, indexPath in
            guard let self, let rows = section.rows, rows.indices.contains(indexPath.row),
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

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        setLeftButtons(views: [appLogo])
        listSet()
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        shareGeneration &+= 1
    }

    private var canPresentHistoryShare: Bool {
        guard let window = viewIfLoaded?.window,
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
            make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total)
        }
        listSet()
    }

    @objc private func handleTripHistoryLoaded() {
        guard isViewLoaded else { return }
        setEmptyConfig(empty: PTTripManager.shared.isHistoryLoading ? .Loading : .Empty)
        listSet()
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
        let replayViewController = PTRideReplayViewController(report: report)
        let navigationController = PTBaseNavControl(rootViewController: replayViewController)
        present(navigationController, animated: true)
    }
}
