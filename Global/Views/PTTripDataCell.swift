//
//  PTTripDataCell.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 24/7/2026.
//

import UIKit
import PooTools
import SnapKit
import AMapNaviKit
import ImageIO
import UniformTypeIdentifiers

class PTTripDataCell: PTBaseSwipeCell {
    static let ID = "PTTripDataCell"

    private static let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()
    private static let memoryWarningRegistration: UUID = PTMemoryWarningCoordinator.shared.register {
        thumbnailCache.removeAllObjects()
        Task { await PTRideDNAListSummaryCache.shared.removeAll() }
    }
    private var thumbnailTask: Task<Void, Never>?
    private var thumbnailRequestID = UUID()
    private var summaryTask: Task<Void, Never>?
    private var summaryRequestID = UUID()
    private var summaryHistoryRevision: UInt64 = 0
    private var presentationSuspended = false
    private var statLabels: [(value: UILabel, unit: UILabel)] = []
    private lazy var startFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f }()
    private lazy var endFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    
    static let MapHeight: CGFloat = 140
    
    // MARK: - 🪝 事件回调 (Closures) 彻底解耦
    /// 点击 GPX 导出按钮的回调 (传出 fileName 和触发的 View 供 iPad 气泡使用)
    var gpxExportAction: ((String, UIView) -> Void)?
    /// 图片彻底丢失，请求外部（ViewController）触发后台地图重绘机制
    var requestMapSnapshotAction: ((String) -> Void)?
    var trashAction: PTActionTask?
    var mapImageTapAction: PTActionTask?

    // MARK: - 📦 UI 组件
    
    // 标题时间
    lazy var timeTitleLabel: UILabel = {
        let label = UILabel()
        label.font = .appfont(size: 15,bold: true)
        label.textColor = .white
        label.adjustsFontSizeToFitWidth = true
        return label
    }()

    private lazy var reviewSummaryLabel: UILabel = {
        let label = UILabel()
        label.font = .appfont(size: 10, bold: true)
        label.textColor = .systemOrange
        label.adjustsFontSizeToFitWidth = true
        return label
    }()

    // EN: Keep the list card useful without duplicating the detailed analysis screen.
    // ES: Mantiene útil la tarjeta sin duplicar la pantalla de análisis detallado.
    // 中文：列表卡片保留关键 DNA 摘要，不重复完整分析页面。
    private lazy var dnaSummaryLabel: UILabel = {
        let label = UILabel()
        label.font = .appfont(size: 10, bold: true)
        label.textColor = PTDashboardConfig.shared.appMainColor
        label.numberOfLines = 2
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.75
        return label
    }()
    
    // 现代化数据网格容器
    private lazy var statsGridStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.distribution = .fillEqually
        return stack
    }()
    
    // 地图缩略图
    lazy var thumbnailImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.layer.cornerRadius = 8
        view.backgroundColor = UIColor(white: 0.15, alpha: 1.0) // 默认占位底色
        view.isUserInteractionEnabled = true
        
        let tap = UITapGestureRecognizer { [weak self] sender in
            self?.mapImageTapAction?()
        }
        view.addGestureRecognizer(tap)
        return view
    }()
    
    lazy var gpxButton: PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.setImage(UIImage(.square.andArrowUp).withTintColor(.white, renderingMode: .alwaysOriginal), for: .normal)
        view.addActionHandlers { [weak self] sender in
            guard let self = self, let gpx = self.cellModel?.gpxFileName else {
                if let owner = self?.window {
                    PTProgressHUD.show(text: PTDashboardConfig.languageFunc(text: "alert_title"), in: owner)
                }
                return
            }
            self.gpxExportAction?(gpx, sender)
        }
        view.layer.cornerRadius = 16
        view.clipsToBounds = true
        return view
    }()
    
    lazy var trashButton: PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.setImage(UIImage(.trash).withTintColor(.white, renderingMode: .alwaysOriginal), for: .normal)
        view.addActionHandlers { [weak self] sender in
            self?.trashAction?()
        }
        view.layer.cornerRadius = 16
        view.clipsToBounds = true
        return view
    }()
    
    // MARK: - 🔄 数据绑定
    func configure(report: PTTripReport, historyRevision: UInt64) {
        presentationSuspended = false
        summaryHistoryRevision = historyRevision
        cellModel = report
    }

    var cellModel: PTTripReport! {
        didSet {
            bindData()
        }
    }
    
    // MARK: - 🛠 初始化与布局
    public override init(frame: CGRect) {
        super.init(frame: frame)
        _ = Self.memoryWarningRegistration
        setupUI()
        setupConstraints()
        buildStatsGrid()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // EN: A new model binding cancels the previous thumbnail task; the base cell's reuse hook is not open to subclasses.
    // ES: Un nuevo modelo cancela la tarea anterior; el gancho de reutilización de la celda base no está abierto a subclases.
    // 中文：绑定新模型时取消旧缩略图任务；基础 Cell 的复用方法没有开放给外部子类重写。
    deinit {
        thumbnailTask?.cancel()
        summaryTask?.cancel()
    }
    
    func suspendPresentation() {
        guard !presentationSuspended else { return }
        presentationSuspended = true
        thumbnailRequestID = UUID()
        summaryRequestID = UUID()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        summaryTask?.cancel()
        summaryTask = nil
    }

    func resumePresentation() {
        guard presentationSuspended else { return }
        presentationSuspended = false
        bindData()
    }

    private func setupUI() {
        contentContainer.backgroundColor = UIColor(white: 0.08, alpha: 1.0)
        contentContainer.layer.cornerRadius = 16 // 现代化大圆角
        contentContainer.clipsToBounds = true
        
        contentContainer.addSubviews([
            timeTitleLabel,
            reviewSummaryLabel,
            dnaSummaryLabel,
            statsGridStackView,
            thumbnailImageView,
            gpxButton,
            trashButton
        ])
    }
    
    private func setupConstraints() {
        let margin: CGFloat = 16
        
        // 地图缩略图 (右上角)
        thumbnailImageView.snp.makeConstraints { make in
            make.top.right.equalToSuperview().inset(margin)
            make.size.equalTo(PTTripDataCell.MapHeight)
        }
        
        // 悬浮毛玻璃 GPX 按钮 (地图右下角，稍微内缩)
        gpxButton.snp.makeConstraints { make in
            make.right.bottom.equalTo(thumbnailImageView).inset(6)
            make.size.equalTo(32)
        }
        
        trashButton.snp.makeConstraints { make in
            make.right.top.equalTo(thumbnailImageView).inset(6)
            make.size.equalTo(gpxButton)
        }
        
        // 标题 (左上角)
        timeTitleLabel.snp.makeConstraints { make in
            make.top.left.equalToSuperview().inset(margin)
            make.right.equalTo(thumbnailImageView.snp.left).offset(-margin)
        }

        reviewSummaryLabel.snp.makeConstraints { make in
            make.top.equalTo(timeTitleLabel.snp.bottom).offset(4)
            make.left.right.equalTo(timeTitleLabel)
        }

        dnaSummaryLabel.snp.makeConstraints { make in
            make.top.equalTo(reviewSummaryLabel.snp.bottom).offset(3)
            make.left.right.equalTo(timeTitleLabel)
        }
        
        // 数据网格 (标题下方)
        statsGridStackView.snp.makeConstraints { make in
            make.top.equalTo(dnaSummaryLabel.snp.bottom).offset(8)
            make.left.equalToSuperview().inset(margin)
            make.right.equalTo(thumbnailImageView.snp.left).offset(-margin)
        }
        
        // EN: The list card is a compact summary; detailed charts live on the pushed analysis screen.
        // ES: La tarjeta es un resumen compacto; los gráficos detallados viven en la pantalla de análisis.
        // 中文：列表卡片只保留紧凑摘要，详细图表统一放到下一级分析页面。
        statsGridStackView.snp.makeConstraints { make in
            make.bottom.equalToSuperview().inset(margin)
        }
    }
    
    // MARK: - 🧠 数据绑定与更新逻辑
    private func bindData() {
        summaryTask?.cancel()
        summaryTask = nil
        summaryRequestID = UUID()
        // 时间标题
        guard cellModel != nil else {
            timeTitleLabel.text = nil
            reviewSummaryLabel.text = nil
            dnaSummaryLabel.text = nil
            for labels in statLabels { labels.value.text = nil; labels.unit.text = nil }
            loadThumbnailImage()
            return
        }
        let startTime = startFormatter.string(from: cellModel.startTime)
        let endTime = endFormatter.string(from: cellModel.endTime)
        timeTitleLabel.text = "🏁 \(startTime) -> \(endTime)"
        let reviewTitles = cellModel.reviewEvents.prefix(3).map { localizedReviewTitle(for: $0.type) }
        reviewSummaryLabel.text = reviewTitles.isEmpty
            ? PTDashboardConfig.languageFunc(text: "ride_analysis_no_events")
            : "\(PTDashboardConfig.languageFunc(text: "ride_analysis_review_prefix"))" + reviewTitles.joined(separator: " · ")

        dnaSummaryLabel.text = PTDashboardConfig.languageFunc(text: "alert_loading")
        let report = cellModel!
        let revision = summaryHistoryRevision
        let requestID = summaryRequestID
        summaryTask = Task { @MainActor [weak self] in
            let summary = await PTRideDNAListSummaryCache.shared.summary(report: report, historyRevision: revision)
            guard !Task.isCancelled, let self, self.summaryRequestID == requestID,
                  self.cellModel?.id == report.id else { return }
            self.summaryTask = nil
            guard let summary else {
                self.dnaSummaryLabel.text = nil
                return
            }
            let speed = summary.averageMovingSpeedKmh > 0
                ? "\(String(format: "%.1f", PTDashboardConfig.shared.appShowMileage(summary.averageMovingSpeedKmh))) \(PTDashboardConfig.shared.appShowUniLabel)/h"
                : PTDashboardConfig.languageFunc(text: "ride_dna_unknown")
            self.dnaSummaryLabel.text = "\(PTDashboardConfig.languageFunc(text: "ride_dna_pace")): \(speed) · \(PTDashboardConfig.languageFunc(text: "ride_dna_impact_count")): \(summary.impactCount)"
        }
        
        // 更新数据网格
        updateStatsGrid()
        
        // 处理地图图片 (极致的防御性加载)
        loadThumbnailImage()
    }
    
    // 🚀 构建现代化网格 UI
    private func buildStatsGrid() {
        guard statLabels.isEmpty else { return }
        let icons = [
            UIImage(systemName: "road.lanes") ?? UIImage(),
            UIImage(systemName: "gauge.with.dots.needle.100percent") ?? UIImage(),
            UIImage(systemName: "gauge.with.dots.needle.50percent") ?? UIImage(),
            UIImage(.arrow.counterclockwiseCircle),
            UIImage(systemName: "fuelpump") ?? UIImage()
        ]
        let items = icons.map { createStatItem(icon: $0, value: "", unit: "") }
        for views in [[items[0], items[1]], [items[2], items[3]], [items[4], UIView()]] {
            let row = UIStackView(arrangedSubviews: views)
            row.axis = .horizontal
            row.distribution = .fillEqually
            statsGridStackView.addArrangedSubview(row)
        }
    }

    private func updateStatsGrid() {
        let config = PTDashboardConfig.shared
        let unit = config.appShowUniLabel
        let values: [(String, String)] = [
            (config.appShowMileageValueString(cellModel.distanceKm), unit),
            (config.appShowMileageValueString(cellModel.maxSpeedKmh), unit + "/h"),
            (config.appShowMileageValueString(cellModel.gpsAvgSpeedKmh), unit + "/h"),
            ("\(cellModel.maxRpm)", "rpm"),
            (String(format: "%.1f", cellModel.avgConsumption), "L/100" + unit)
        ]
        for (labels, content) in zip(statLabels, values) {
            if labels.value.text != content.0 { labels.value.text = content.0 }
            if labels.unit.text != content.1 { labels.unit.text = content.1 }
        }
    }

    // EN: Keep the compact list summary localized while the detailed analyzer owns the full event presentation.
    // ES: Mantiene localizado el resumen compacto; el analizador detallado presenta todos los eventos.
    // 中文：列表摘要保持本地化，完整事件展示由详情分析页负责。
    private func localizedReviewTitle(for type: PTRideReviewEventType) -> String {
        switch type {
        case .hardBraking:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_hard_braking")
        case .hardAcceleration:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_hard_acceleration")
        case .heavyBump:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_heavy_bump")
        case .highLean:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_high_lean")
        case .suspectedSlip:
            return PTDashboardConfig.languageFunc(text: "ride_replay_event_suspected_slip")
        }
    }
    
    // 构建单个数据块：[图标 值] \n [单位]
    private func createStatItem(icon: UIImage, value: String, unit: String) -> UIView {
        let container = UIView()
        
        let iconView = UIImageView(image: icon.withTintColor(.lightGray, renderingMode: .alwaysOriginal))
        iconView.contentMode = .scaleAspectFit
        
        let valLabel = UILabel()
        valLabel.text = value
        valLabel.font = .appfont(size: 16,bold: true)
        valLabel.textColor = .white
        
        let unitLabel = UILabel()
        unitLabel.text = unit
        unitLabel.font = .appfont(size: 11,bold: true)
        unitLabel.textColor = .lightGray
        
        container.addSubviews([iconView, valLabel, unitLabel])
        
        iconView.snp.makeConstraints { make in
            make.left.equalToSuperview()
            make.centerY.equalTo(valLabel)
            make.size.equalTo(14)
        }
        valLabel.snp.makeConstraints { make in
            make.left.equalTo(iconView.snp.right).offset(4)
            make.top.equalToSuperview()
            make.right.lessThanOrEqualToSuperview()
        }
        unitLabel.snp.makeConstraints { make in
            make.left.equalTo(valLabel)
            make.top.equalTo(valLabel.snp.bottom).offset(2)
            make.bottom.equalToSuperview()
        }
        
        statLabels.append((valLabel, unitLabel))
        return container
    }
    
    private func loadThumbnailImage() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
        let requestID = UUID()
        thumbnailRequestID = requestID

        guard let gpxName = cellModel?.gpxFileName else {
            thumbnailImageView.image = nil
            return
        }
        let imageName = gpxName.replacingOccurrences(of: ".gpx", with: ".jpg")

        // EN: Clear reused content before loading the image for the current trip.
        // ES: Limpiamos el contenido reutilizado antes de cargar la imagen del viaje actual.
        // 中文：加载当前行程图片前先清理复用单元格中的旧内容。
        thumbnailImageView.image = nil

        let reportID = cellModel?.id ?? ""
        thumbnailTask = Task { @MainActor [weak self] in
            defer {
                if self?.thumbnailRequestID == requestID { self?.thumbnailTask = nil }
            }
            let localImageURL = await Self.fetchLocalURL(fileName: imageName)
            guard !Task.isCancelled else { return }

            guard let localImageURL else {
                await MainActor.run { [weak self] in
                    guard let self,
                          self.thumbnailRequestID == requestID else { return }
                    self.requestMapSnapshotAction?(gpxName)
                }
                return
            }

            // Cache identity includes the stable report, file revision and target size.
            let attributes = await PTOrdinaryFileVersionReader.shared.version(at: localImageURL)
            guard !Task.isCancelled, self?.thumbnailRequestID == requestID else { return }
            let cacheKey = "\(reportID)|\(imageName)|512|\(attributes?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)|\(attributes?.fileSize ?? -1)" as NSString
            let hasVersion = attributes?.contentModificationDate != nil && attributes?.fileSize != nil
            if hasVersion, let cached = Self.thumbnailCache.object(forKey: cacheKey) {
                guard let self, !Task.isCancelled, self.thumbnailRequestID == requestID else { return }
                self.thumbnailImageView.image = cached
                self.thumbnailTask = nil
                return
            }
            guard let bitmap = await PTOrdinaryBitmapExecutor.shared.bitmap(
                at: localImageURL, targetSize: CGSize(width: 512, height: 512)
            ), !Task.isCancelled else { return }
            let current = await PTOrdinaryFileVersionReader.shared.version(at: localImageURL)
            guard !Task.isCancelled, self?.thumbnailRequestID == requestID,
                  current?.contentModificationDate == attributes?.contentModificationDate,
                  current?.fileSize == attributes?.fileSize else { return }

            await MainActor.run { [weak self] in
                guard let self,
                      !Task.isCancelled, self.thumbnailRequestID == requestID else { return }
                let image = UIImage(cgImage: bitmap)
                let (cost, overflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
                if hasVersion, !overflow { Self.thumbnailCache.setObject(image, forKey: cacheKey, cost: cost) }
                self.thumbnailImageView.image = image
                self.thumbnailTask = nil
            }
        }
    }

    @MainActor
    private static func fetchLocalURL(fileName: String) async -> URL? {
        guard !Task.isCancelled else { return nil }
        return try? await PTDataPersistenceActor.shared.ensureLocalFileURL(
            fileName: fileName, downloadTimeout: 8
        )
    }


}

@objcMembers
public class PTRouteSnapshotManager: NSObject, MAMapViewDelegate {
    
    public static let shared = PTRouteSnapshotManager()
    
    // One offscreen SDK map at a time. Pending thumbnails are regenerable cache,
    // not ride records; reject excess work instead of allocating more maps.
    private struct Request {
        let id = UUID()
        let coordinates: [CLLocationCoordinate2D]
        let gpxFileName: String
        let reviewEvents: [PTRideReviewEvent]
        var completions: [Waiter]
        var retainForCompletedRide: Bool

        var hasDemand: Bool { retainForCompletedRide || !completions.isEmpty }
    }

    private struct Waiter {
        let token: UUID?
        let callback: (URL?) -> Void
    }

    private var tempMapView: MAMapView?
    private var active: Request?
    private var pending: [Request] = []
    private var snapshotTimeout: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private let maximumPending = 6
    private let maximumWaitersPerRequest = 8

    public func generateAndSaveSnapshot(coordinates: [CLLocationCoordinate2D], gpxFileName: String, reviewEvents: [PTRideReviewEvent] = [], completion: ((URL?) -> Void)? = nil) {
        enqueueSnapshot(coordinates: coordinates, gpxFileName: gpxFileName, reviewEvents: reviewEvents,
                        token: nil, completion: completion)
    }

    // History cells own only their waiter. A completed-ride export or another
    // visible cell sharing the request keeps its own demand.
    @nonobjc public func generateCancellableSnapshot(
        coordinates: [CLLocationCoordinate2D], gpxFileName: String,
        reviewEvents: [PTRideReviewEvent], token: UUID, completion: @escaping (URL?) -> Void
    ) {
        enqueueSnapshot(coordinates: coordinates, gpxFileName: gpxFileName, reviewEvents: reviewEvents,
                        token: token, completion: completion)
    }

    private func enqueueSnapshot(coordinates: [CLLocationCoordinate2D], gpxFileName: String,
                                 reviewEvents: [PTRideReviewEvent], token: UUID?, completion: ((URL?) -> Void)?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, coordinates.count > 1 else { completion?(nil); return }
            let waiter = completion.map { Waiter(token: token, callback: $0) }
            let retain = token == nil
            if self.active?.gpxFileName == gpxFileName {
                if retain { self.active?.retainForCompletedRide = true }
                if let waiter {
                    if (self.active?.completions.count ?? 0) < self.maximumWaitersPerRequest {
                        self.active?.completions.append(waiter)
                    } else { waiter.callback(nil) }
                }
                return
            }
            if let index = self.pending.firstIndex(where: { $0.gpxFileName == gpxFileName }) {
                if retain { self.pending[index].retainForCompletedRide = true }
                if let waiter {
                    if self.pending[index].completions.count < self.maximumWaitersPerRequest {
                        self.pending[index].completions.append(waiter)
                    } else { waiter.callback(nil) }
                }
                return
            }
            guard self.pending.count < self.maximumPending else { completion?(nil); return }
            self.pending.append(Request(coordinates: coordinates, gpxFileName: gpxFileName,
                                        reviewEvents: reviewEvents, completions: waiter.map { [$0] } ?? [],
                                        retainForCompletedRide: retain))
            self.startNext()
        }
    }

    @nonobjc public func cancelSnapshotRequest(_ token: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var cancelled: [Waiter] = []
            if let waiters = self.active?.completions.filter({ $0.token == token }) {
                cancelled.append(contentsOf: waiters)
                self.active?.completions.removeAll { $0.token == token }
            }
            for index in self.pending.indices {
                cancelled.append(contentsOf: self.pending[index].completions.filter { $0.token == token })
                self.pending[index].completions.removeAll { $0.token == token }
            }
            self.pending.removeAll { !$0.hasDemand }
            // AMap has no verified cancellation contract for takeSnapshot.
            // Keep the single active SDK slot until its callback/timeout;
            // with no waiters, skip the subsequent encoding and write.
            cancelled.forEach { $0.callback(nil) }
        }
    }

    private func stillHasReport(_ request: Request) -> Bool {
        PTTripManager.shared.tripHistory.contains { $0.gpxFileName == request.gpxFileName }
    }

    private func startNext() {
        guard active == nil, !pending.isEmpty else { return }
        let request = pending.removeFirst()
        active = request
        guard request.hasDemand, stillHasReport(request) else { finish(request.id, url: nil); return }
        let mapView = MAMapView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        mapView.delegate = self
        mapView.isZoomEnabled = false
        mapView.isScrollEnabled = false
        mapView.showsCompass = false
        mapView.showsScale = false
        tempMapView = mapView

        var coords = request.coordinates
        if let polyline = MAPolyline(coordinates: &coords, count: UInt(coords.count)) {
            mapView.add(polyline)
            let padding = UIEdgeInsets(top: 30, left: 30, bottom: 30, right: 30)
            mapView.setVisibleMapRect(polyline.boundingMapRect, edgePadding: padding, animated: false)
        }
        let annotations = request.reviewEvents.map { event -> MAPointAnnotation in
            let annotation = MAPointAnnotation()
            annotation.coordinate = CLLocationCoordinate2D(latitude: event.latitude, longitude: event.longitude)
            annotation.title = "PTReview:\(event.type.rawValue)"
            return annotation
        }
        if !annotations.isEmpty { mapView.addAnnotations(annotations) }

        let id = request.id
        snapshotTimeout = PTMainActorBridge.cancellableAfter(5) { [weak self] in
            self?.finish(id, url: nil)
        }
        mapView.takeSnapshot(in: mapView.bounds, timeoutInterval: 2.0) { [weak self] image, state in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active?.id == id, self.writeTask == nil else { return }
                self.snapshotTimeout?.cancel()
                self.snapshotTimeout = nil
                self.tempMapView?.delegate = nil
                self.tempMapView = nil
                guard state == 1, let image, self.active?.hasDemand == true, self.stillHasReport(request) else {
                    self.finish(id, url: nil)
                    return
                }
                self.writeTask = Task { @MainActor [weak self] in
                    let data: Data?
                    if image.imageOrientation == .up, let bitmap = image.cgImage {
                        // Only an immutable bitmap crosses the actor boundary.
                        // ImageIO owns its mutable buffer entirely on the worker.
                        let encoder = Task.detached(priority: .utility) { () -> Data? in
                            guard !Task.isCancelled else { return nil }
                            let buffer = NSMutableData()
                            guard let destination = CGImageDestinationCreateWithData(
                                buffer as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
                            ) else { return nil }
                            CGImageDestinationAddImage(destination, bitmap, [
                                kCGImageDestinationLossyCompressionQuality: 0.8
                            ] as CFDictionary)
                            guard CGImageDestinationFinalize(destination), !Task.isCancelled else { return nil }
                            return buffer as Data
                        }
                        data = await withTaskCancellationHandler {
                            await encoder.value
                        } onCancel: {
                            encoder.cancel()
                        }
                    } else {
                        // Preserve UIKit orientation/CI-backed snapshot behavior
                        // for the exceptional path without sending UIImage away.
                        data = Task.isCancelled ? nil : image.jpegData(compressionQuality: 0.8)
                    }
                    guard let self, self.active?.id == id else { return }
                    guard !Task.isCancelled, let data, self.active?.hasDemand == true, self.stillHasReport(request) else {
                        self.finish(id, url: nil)
                        return
                    }
                    let imageName = request.gpxFileName.replacingOccurrences(of: ".gpx", with: ".jpg")
                    do {
                        let result = try await PTDataPersistenceActor.shared.writeData(
                            data, fileName: imageName,
                            revision: Int64(Date().timeIntervalSince1970 * 1_000),
                            syncToICloud: true
                        )
                        guard self.active?.id == id else { return }
                        if !self.stillHasReport(request) {
                            _ = try? await PTDataPersistenceActor.shared.delete(fileName: imageName)
                            self.finish(id, url: nil)
                            return
                        }
                        if result.cloudErrorDescription != nil {
                            PTLogger.warning("Route thumbnail cloud sync failed; local copy retained", category: .media)
                        }
                        self.finish(id, url: result.localURL)
                    } catch {
                        PTLogger.warning("Route thumbnail write failed", category: .media)
                        self.finish(id, url: nil)
                    }
                }
            }
        }
    }

    private func finish(_ id: UUID, url: URL?) {
        guard let request = active, request.id == id else { return }
        snapshotTimeout?.cancel()
        snapshotTimeout = nil
        writeTask = nil
        tempMapView?.delegate = nil
        tempMapView = nil
        active = nil
        request.completions.forEach { $0.callback(url) }
        startNext()
    }

    // MARK: - MAMapViewDelegate
    public func mapView(_ mapView: MAMapView!, rendererFor overlay: MAOverlay!) -> MAOverlayRenderer! {
        if let polyline = overlay as? MAPolyline {
            let renderer = MAPolylineRenderer(polyline: polyline)
            renderer?.lineWidth = 6.0
            renderer?.strokeColor = PTDashboardConfig.shared.appMainColor
            return renderer
        }
        return nil
    }

    public func mapView(_ mapView: MAMapView!, viewFor annotation: MAAnnotation!) -> MAAnnotationView! {
        guard let title = annotation.title, title?.hasPrefix("PTReview:") == true else { return nil }

        let identifier = "PTRideReviewAnnotation"
        guard let view = (mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MAPinAnnotationView)
            ?? MAPinAnnotationView(annotation: annotation, reuseIdentifier: identifier)
        else { return nil }
        view.annotation = annotation
        view.pinColor = .purple
        view.animatesDrop = false
        view.canShowCallout = false
        return view
    }
}
