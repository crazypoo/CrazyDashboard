//
//  PTFuelRoutingManager.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 23/7/2026.
//

import Foundation
import CoreLocation
import AMapSearchKit
import PooTools
import PToolsLogging

// 🚨 新增：定义一个新的广播通知，专门用于唤起 UI 的手动确认
public let MotorcycleStartRealNavigation = NSNotification.Name("MotorcycleStartRealNavigation")

@objcMembers
public class PTFuelRoutingManager: NSObject, AMapSearchDelegate {
    
    public static let shared = PTFuelRoutingManager()
    
    private var findFuelStationSelf:Bool = false
    private let lowFuelThreshold: Int = 15
    private var hasTriggeredLowFuel: Bool = false
    private lazy var searchAPI: AMapSearchAPI = {
        let api = AMapSearchAPI()
        api?.delegate = self
        return api!
    }()
    private var currentLocationForSearch: CLLocation?
    
    // 🚨 新增：用于暂存即将发送的导航指令，等待骑手点击确认
    private var pendingGasStationCoordinate: CLLocationCoordinate2D?
    private var pendingGasStationName: String?
    
    private override init() {
        super.init()
        setupObservers()
    }
    
    private func setupObservers() {
        PTBluetoothServerManager.shared.addDelegate(self)
    }
    
    @objc private func resetFuelState() {
        hasTriggeredLowFuel = false
        pendingGasStationCoordinate = nil
        pendingGasStationName = nil
    }
    
    @objc private func handleData1(_ notification: Notification) {
        // EN: Ignore a fuel sentinel so it cannot trigger a false low-fuel route.
        // ES: Ignora un centinela de combustible para que no active una ruta falsa hacia una gasolinera.
        // 中文：忽略油量哨兵值，避免误触发加油导航。
        guard let data1 = notification.object as? PTDashboardData1,
              data1.fuelLevelAvailability.isAvailable else { return }
        
        if data1.fuelLevelPct <= lowFuelThreshold && !hasTriggeredLowFuel {
            hasTriggeredLowFuel = true
            PTLogger.debug("fuel.search.low_fuel", category: .location)
            startSearchingNearbyGasStation()
        }
    }
    
    private func startSearchingNearbyGasStation() {
        // EN: Hold a fuel-search location lease only for this one lookup.
        // ES: Mantiene un arrendamiento de ubicación solo durante esta búsqueda.
        // 中文：只在本次加油站搜索期间持有定位用途租约。
        Task { @MainActor [weak self] in
            guard let self else { return }
            PTLocationUsageCoordinator.shared.acquire(.fuelSearch)
            PTMOTOParkingManager.shared.requestSingleLocationForAntiTheft { [weak self] location in
                Task { @MainActor in
                    PTLocationUsageCoordinator.shared.release(.fuelSearch)
                }
                guard let self, let currentLoc = location else { return }
                self.currentLocationForSearch = currentLoc

                let request = AMapPOIAroundSearchRequest()
                request.location = AMapGeoPoint.location(withLatitude: CGFloat(currentLoc.coordinate.latitude),
                                                         longitude: CGFloat(currentLoc.coordinate.longitude))
                request.keywords = "加油站"
                request.sortrule = 0
                request.radius = 10000

                self.searchAPI.aMapPOIAroundSearch(request)
            }
        }
    }
    
    public func onPOISearchDone(_ request: AMapPOISearchBaseRequest!, response: AMapPOISearchResponse!) {
        guard let pois = response.pois, let nearestStation = pois.first, let currentLoc = currentLocationForSearch else {
            return
        }
        
        let stationName = nearestStation.name ?? "未知加油站"
        let stationLoc = CLLocationCoordinate2D(latitude: CLLocationDegrees(nearestStation.location.latitude),
                                                longitude: CLLocationDegrees(nearestStation.location.longitude))
        let distanceMeters = currentLoc.distance(from: CLLocation(latitude: stationLoc.latitude, longitude: stationLoc.longitude))
        
        // 🚨 核心逻辑：缓存真实坐标，推送纯文本给 UI 或 HUD
        self.pendingGasStationCoordinate = stationLoc
        self.pendingGasStationName = stationName
        
        let _ = "油量告急，点击导航至: \(stationName) (\(Int(distanceMeters))米)"
        
        PTLogger.debug("fuel.search.awaiting_confirmation", category: .location)
        if findFuelStationSelf {
            guard let coordinate = pendingGasStationCoordinate, let name = pendingGasStationName else {
                PTLogger.warning("fuel.search.destination_unavailable", category: .location)
                return
            }
            
            // 🚨 完美衔接：发送全局通知，把坐标和名字丢给高德导航引擎去真实规划！
            
            if let vc = PTUtils.getCurrentVC() as? PTMotoBaseViewController,let tabbar = vc.tabBarController as? PTMotoBaseTabbarController {
                tabbar.ptCustomBar.select(1)
                PTGCDManager.shared.delayOnMain(time: 0.55, block: {
                    let targetDict: [String: Any] = ["coordinate": coordinate, "title": name]
                    NotificationCenter.default.post(name: MotorcycleStartRealNavigation, object: targetDict)
                })
            }
            
            // 发送完毕后清空缓存
            pendingGasStationCoordinate = nil
            pendingGasStationName = nil
            findFuelStationSelf = false
            PTLogger.debug("fuel.navigation.confirmed", category: .location)
        }
    }
    
    public func aMapSearchRequest(_ request: Any!, didFailWithError error: Error!) {
        PTLogger.warning("fuel.search.failed", category: .location)
    }
    
    // MARK: - 🚨 暴露给 UI 调用的确认接口
    /// 当骑手在 HUD 上点击了提示容器后，调用此方法真正下发导航
    public func confirmAndSendGasStationRoute() {
        findFuelStationSelf = true
        startSearchingNearbyGasStation()
    }
}

extension PTFuelRoutingManager:PTBLEDashboardDelegate {
    func dashboardManager(_ manager: PTBluetoothServerManager, didChangeConnectionState isConnected: Bool) {
        if isConnected {
            resetFuelState()
        }
    }
    
    func dashboardManager(_ manager: PTBluetoothServerManager, dashboardData data: Any?) {
        if let data1 = data as? PTDashboardData1,
           data1.fuelLevelAvailability.isAvailable {
            if data1.fuelLevelPct <= lowFuelThreshold && !hasTriggeredLowFuel {
                hasTriggeredLowFuel = true
                PTLogger.debug("fuel.search.low_fuel", category: .location)
                startSearchingNearbyGasStation()
            }
        }
    }
}
