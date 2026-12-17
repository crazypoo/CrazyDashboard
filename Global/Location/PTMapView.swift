//
//  PTMapView.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 8/6/2026.
//

import UIKit
import AMapNaviKit
import SnapKit
import PooTools
import MultipeerConnectivity
import AMapLocationKit

@objcMembers
class PTMapView: UIView, MAMapViewDelegate {
    
    var currentSpeedLimit:UInt8 = 0
    var currentRoadName:String = ""

    // 暴露出原生地图实例，方便你未来在外部直接添加大头针 (Annotations) 或划线 (Overlays)
    lazy var mapView:MAMapView = {
        let view = MAMapView()
        view.showsUserLocation = true
        view.userTrackingMode = .follow
        view.mapType = .standardNight
        view.userTrackingMode = .followWithHeading // 【灵魂属性】跟随车头方向，自动呈现 3D 导航视角
        view.showsCompass = false // 隐藏原生指南针，因为我们有 PTCompassRollerView
        view.showsScale = false
        view.isShowTraffic = true // 开启实时路况（会有红黄绿的拥堵提示，很实用）
        view.cameraDegree = 60
        view.logoEnable = false
        view.overrideUserInterfaceStyle = .dark // 强制暗黑模式
        view.delegate = self
        phoneMapInstance = view
        for annotation in peerAnnotations.values { view.addAnnotation(annotation) }
        return view
    }()
    
    lazy var carPlayMapView:MAMapView = {
        let view = PTGlobalMapManager.shared.makeMapView()
        view.userTrackingMode = .followWithHeading // 【灵魂属性】跟随车头方向，自动呈现 3D 导航视角
        view.showsCompass = false // 隐藏原生指南针，因为我们有 PTCompassRollerView
        view.showsScale = false
        view.isShowTraffic = true // 开启实时路况（会有红黄绿的拥堵提示，很实用）
        view.cameraDegree = 60
        view.logoEnable = false
        view.overrideUserInterfaceStyle = .dark // 强制暗黑模式
        view.delegate = self
        carPlayMapInstance = view
        for annotation in carPlayPeerAnnotations.values { view.addAnnotation(annotation) }
        return view
    }()
    
    lazy var driveView: AMapNaviDriveView = {
        let view = PTGlobalMapManager.shared.makeNavigationView()
        view.delegate = self
        view.isHidden = true
        return view
    }()

    // 用于标记是否已经完成了首次中心点放大
    private var isFirstLocationUpdate = true
    
    private let gradientMaskLayer = CAGradientLayer()
    
    private var peerAnnotations: [MCPeerID: PTPeerAnnotation] = [:]
    private var carPlayPeerAnnotations: [MCPeerID: PTPeerAnnotation] = [:]
    private weak var phoneMapInstance: MAMapView?
    private weak var carPlayMapInstance: MAMapView?
    private var peerAvatarImages: [MCPeerID: UIImage] = [:]
    private var presentationObservers: [NSObjectProtocol] = []
    private var mapAppearanceTask: Task<Void, Never>?
    private lazy var defaultPeerAvatar = UIImage(named: "placeholder")?.pt_toMapCircleAvatar()
    
    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        
        let center = NotificationCenter.default
        presentationObservers.append(center.addObserver(forName: PTPeerLocationDidUpdateNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated { self?.handlePeerLocationUpdate(notification) }
        })
        presentationObservers.append(center.addObserver(forName: PTPeerDidLeaveNetworkNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated { self?.handlePeerLeave(notification) }
        })
        presentationObservers.append(center.addObserver(forName: PTPeerAvatarDidUpdateNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated { self?.handlePeerAvatarUpdate(notification) }
        })
        presentationObservers.append(center.addObserver(forName: PTNavigationSessionCoordinator.stateDidChangeNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated { self?.handleNavigationStateChange(notification) }
        })
        
    }
    
    @MainActor deinit {
        mapAppearanceTask?.cancel()
        presentationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // MARK: - 生命周期绘图 (处理渐变和剔除 Logo)
    public override func layoutSubviews() {
        super.layoutSubviews()
        
        // 1. 设置渐变蒙版的大小
        if gradientMaskLayer.frame != bounds { gradientMaskLayer.frame = bounds }
    }

    // EN: Scope the delayed language refresh to the map view's window lifetime.
    // ES: Limita la actualización de idioma diferida al tiempo de vida de la vista en una ventana.
    // 中文：延迟地图语言刷新仅在地图视图仍属于窗口时运行。
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        mapAppearanceTask?.cancel()
        mapAppearanceTask = nil
        guard window != nil else { return }

        mapAppearanceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 550_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.window != nil else { return }
            if let map = self.phoneMapInstance { self.configureMapAppearance(map) }
            if let map = self.carPlayMapInstance { self.configureMapAppearance(map) }
            self.mapAppearanceTask = nil
        }
    }
    
    func setNormalMapView() {
        PTNavigationSessionCoordinator.shared.detach(surface: .carPlay)
        carPlayMapInstance?.removeFromSuperview()
        self.driveView.removeFromSuperview()
        self.addSubview(self.mapView)
        self.mapView.snp.remakeConstraints { make in
            make.edges.equalToSuperview()
        }
        configureMapAppearance(mapView)
        prepareForCarPlayDisplay()
    }
    
    func setupNavView() {
        phoneMapInstance?.removeFromSuperview()
        carPlayMapInstance?.removeFromSuperview()
        driveView.removeFromSuperview()
        addSubviews([carPlayMapView, driveView])
        carPlayMapView.delegate = self
        driveView.delegate = self
        self.carPlayMapView.snp.remakeConstraints { make in
            make.edges.equalToSuperview()
        }
        self.driveView.snp.remakeConstraints { make in
            make.edges.equalToSuperview()
        }
        driveView.isHidden = !PTNavigationSessionCoordinator.shared.isSessionActive
        self.setupNavDelegate()
        configureMapAppearance(carPlayMapView)
        prepareForCarPlayDisplay()
    }

    // EN: Force the active map and navigation views through their first layout pass on CarPlay.
    // ES: Forzamos el primer diseño del mapa y la navegación activos en CarPlay.
    // 中文：强制当前地图和导航视图在 CarPlay 上完成首轮布局。
    func prepareForCarPlayDisplay() {
        setNeedsLayout()
        layoutIfNeeded()

        subviews.forEach { subview in
            subview.setNeedsLayout()
            subview.layoutIfNeeded()
        }
    }

    // EN: Apply map language and appearance immediately; the delayed pass remains a late-location fallback.
    // ES: Aplicamos idioma y apariencia inmediatamente; el pase diferido queda como respaldo para la ubicación tardía.
    // 中文：立即应用地图语言和外观，延迟任务仅作为定位信息稍后到达时的兜底。
    private func configureMapAppearance(_ map: MAMapView) {
        let hasLocationData = AMapLocationDataAvailableForCoordinate(
            PTLocationEngine.shared.lastLocation?.coordinate ?? .init(latitude: 0, longitude: 0)
        )
        map.mapLanguage = hasLocationData ? 0 : 1
        map.mapType = .standardNight
    }
    
    private func setupUI() {
        setupGradientMask()
    }
    
    func setupNavDelegate() {
        PTNavigationSessionCoordinator.shared.attach(surface: .carPlay, driveView: driveView)
    }
    
    // MARK: - 边缘羽化渐变特效
    private func setupGradientMask() {
        // 配置渐变的颜色：透明 -> 纯黑 -> 纯黑 -> 透明
        // 在蒙版中，纯黑代表完全显示，透明代表完全不可见
        gradientMaskLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.black.cgColor,
            UIColor.black.cgColor,
            UIColor.clear.cgColor
        ]
        
        // 配置渐变的位置：0.0 到 0.15 是左侧渐变，0.85 到 1.0 是右侧渐变
        gradientMaskLayer.locations = [0.0, 0.15, 0.85, 1.0]
        
        // 设置渐变方向：横向 (从左到右)
        gradientMaskLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        gradientMaskLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        
        // 将这个渐变层作为当前 View 的蒙版
        self.layer.mask = gradientMaskLayer
    }

    // EN: CarPlay presentation follows the shared navigation session state instead of owning an AMap delegate.
    // ES: La presentación de CarPlay sigue el estado compartido en lugar de poseer un delegado de AMap.
    // 中文：CarPlay 导航层跟随统一会话状态显示，不再自行持有高德代理。
    @objc private func handleNavigationStateChange(_ notification: Notification) {
        guard let state = notification.userInfo?["state"] as? PTNavigationSessionState else { return }
        switch state {
        case .navigating, .rerouting:
            driveView.isHidden = false
        case .idle, .arrived, .failed:
            driveView.isHidden = true
        case .calculating, .routeReady:
            break
        }
    }

    // MARK: - MKMapViewDelegate
    public func mapView(_ mapView: MAMapView!, didUpdate userLocation: MAUserLocation!, updatingLocation: Bool) {
        // 当首次获取到用户的 GPS 坐标时，给地图一个平滑的缩放动画
        if isFirstLocationUpdate, let _ = userLocation.location {
            isFirstLocationUpdate = false
            mapView.setZoomLevel(17.5, animated: true)
            mapView.setUserTrackingMode(.followWithHeading, animated: true)
        }
    }
    
    public func mapView(_ mapView: MAMapView!, viewFor annotation: MAAnnotation!) -> MAAnnotationView! {
        
        if let peerAnno = annotation as? PTPeerAnnotation {
            // 使用特定的 Identifier，确保不和导航系统的起点/终点大头针混淆
            let identifier = "PTCarPlayPeerAnnotationView"
            var view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
            
            if view == nil {
                view = MAAnnotationView(annotation: peerAnno, reuseIdentifier: identifier)
                view?.canShowCallout = true
            }
            
            view?.annotation = peerAnno
            
            // 🌟 8. 判定赋值图片
            if let id = peerAnno.peerID, let cached = peerAvatarImages[id] {
                view?.image = cached
            } else if let customAvatar = peerAnno.avatarImage {
                let image = customAvatar.pt_toMapCircleAvatar()
                if let id = peerAnno.peerID { peerAvatarImages[id] = image }
                view?.image = image
            } else {
                view?.image = defaultPeerAvatar
            }
            // 确保第一次渲染出来时，车头方向也是准的
            view?.transform = CGAffineTransform(rotationAngle: CGFloat(peerAnno.course * .pi / 180.0))
            
            return view
        }
        
        return nil // 如果不是队友的大头针，返回 nil，让高德地图用默认方式渲染其他东西
    }
}

extension PTMapView : AMapNaviDriveViewDelegate {
        
    func driveViewCloseButtonClicked(_ driveView: AMapNaviDriveView) {
        PTNavigationSessionCoordinator.shared.stop(reason: "carPlayDriveViewClose")
        self.driveView.isHidden = true
    }
    
    func driveView(_ view: AMapNaviDriveView, didChangeTo state: AMapNaviDriveViewState) { }
}

//MARK: MultipeerConnectivity
extension PTMapView {
    private func peerSurfaces(for id: MCPeerID) -> [(MAMapView, PTPeerAnnotation)] {
        var result: [(MAMapView, PTPeerAnnotation)] = []
        if let map = phoneMapInstance, let annotation = peerAnnotations[id] {
            result.append((map, annotation))
        }
        if let map = carPlayMapInstance, let annotation = carPlayPeerAnnotations[id] {
            result.append((map, annotation))
        }
        return result
    }

    @objc private func handlePeerAvatarUpdate(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let peerID = userInfo["peerID"] as? MCPeerID,
              let avatarImage = userInfo["avatarImage"] as? UIImage else { return }

        guard let phone = peerAnnotations[peerID], phone.avatarImage !== avatarImage else { return }
        phone.avatarImage = avatarImage
        carPlayPeerAnnotations[peerID]?.avatarImage = avatarImage
        let circularAvatar = avatarImage.pt_toMapCircleAvatar()
        peerAvatarImages[peerID] = circularAvatar
        for (map, annotation) in peerSurfaces(for: peerID) {
            map.view(for: annotation)?.image = circularAvatar
        }
    }

    @objc private func handlePeerLocationUpdate(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let peerID = userInfo["peerID"] as? MCPeerID,
              let location = userInfo["location"] as? PTPeerLocation else { return }
        let coordinate = CLLocationCoordinate2D(latitude: location.lat, longitude: location.lon)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }
        let validCourse = location.course.isFinite && location.course >= 0

        if let phone = peerAnnotations[peerID], let car = carPlayPeerAnnotations[peerID] {
            let courseChanged = validCourse && phone.course != location.course
            for annotation in [phone, car] {
                if annotation.coordinate.latitude != coordinate.latitude ||
                   annotation.coordinate.longitude != coordinate.longitude {
                    annotation.coordinate = coordinate
                }
                if courseChanged { annotation.course = location.course }
            }
            guard courseChanged else { return }
            let transform = CGAffineTransform(rotationAngle: CGFloat(location.course * .pi / 180.0))
            for (map, annotation) in peerSurfaces(for: peerID) {
                guard let view = map.view(for: annotation) else { continue }
                if map.window == nil || UIAccessibility.isReduceMotionEnabled {
                    view.transform = transform
                } else {
                    UIView.animate(withDuration: 0.3, delay: 0,
                                   options: [.beginFromCurrentState, .allowUserInteraction]) {
                        view.transform = transform
                    }
                }
            }
        } else {
            // Map SDKs may mutate annotation ownership. Never share one mutable
            // instance across phone and CarPlay surfaces.
            let phone = PTPeerAnnotation()
            let car = PTPeerAnnotation()
            for annotation in [phone, car] {
                annotation.peerID = peerID
                annotation.coordinate = coordinate
                annotation.course = validCourse ? location.course : 0
                annotation.title = peerID.displayName
            }
            peerAnnotations[peerID] = phone
            carPlayPeerAnnotations[peerID] = car
            phoneMapInstance?.addAnnotation(phone)
            carPlayMapInstance?.addAnnotation(car)
        }
    }

    @objc private func handlePeerLeave(_ notification: Notification) {
        guard let peerID = notification.userInfo?["peerID"] as? MCPeerID else { return }
        if let annotation = peerAnnotations.removeValue(forKey: peerID) {
            phoneMapInstance?.removeAnnotation(annotation)
        }
        if let annotation = carPlayPeerAnnotations.removeValue(forKey: peerID) {
            carPlayMapInstance?.removeAnnotation(annotation)
        }
        peerAvatarImages.removeValue(forKey: peerID)
    }
}
