//
//  PTMotoBaseViewController.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 22/7/2026.
//

import UIKit
import PooTools

class PTMotoBaseViewController: PTBaseViewController {

    var vcDidLoad:Bool = false
    private var statusBarGeneration: UInt64 = 0
    private var statusBarTask: Task<Void, Never>?
    
    open override func preferredNavigationBarStyle() -> PTNavigationBarStyle {
        return .solid(.clear)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        self.changeStatusBar(type: .Dark)
        // EN: Subscribe while visible and avoid retaining page delegates after navigation.
        // ES: Suscribimos mientras la página está visible y evitamos conservar delegados al navegar.
        // 中文：仅在页面可见时订阅，离开页面后不保留页面代理。
        PTBluetoothServerManager.shared.addDelegate(self)
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        statusBarGeneration &+= 1
        statusBarTask?.cancel()
        statusBarTask = nil
        self.changeStatusBar(type: .Dark)
        PTBluetoothServerManager.shared.removeDelegate(self)
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        statusBarGeneration &+= 1
        let generation = statusBarGeneration
        statusBarTask?.cancel()
        statusBarTask = PTMainActorBridge.cancellableAfter(0.35) { [weak self] in
            guard let self, self.statusBarGeneration == generation else { return }
            self.statusBarTask = nil
            guard let scene = PTSceneContext.windowScene(for: self.viewIfLoaded),
                  scene.activationState == .foregroundActive else { return }
            self.changeStatusBar(type: .Dark)
        }
    }
        
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        PTBluetoothServerManager.shared.addDelegate(self)
    }
    
    open func handleMotorcycleDisconnect() {
        // EN: Connection side effects are centralized in PTVehicleConnectivityCoordinator.
        // ES: Los efectos secundarios de conexión se centralizan en PTVehicleConnectivityCoordinator.
        // 中文：连接断开副作用统一由 PTVehicleConnectivityCoordinator 处理。
    }
    
    open func handleMotorcycleConnect() { }
    
    open func handleMotorcycleData(data:Any?) {}
    
    @MainActor deinit {
        statusBarTask?.cancel()
        PTBluetoothServerManager.shared.removeDelegate(self)
        NotificationCenter.default.removeObserver(self)
    }
}

extension PTMotoBaseViewController:PTBLEDashboardDelegate {
    func dashboardManager(_ manager: PTBluetoothServerManager, didChangeConnectionState isConnected: Bool) {
        if isConnected {
            handleMotorcycleConnect()
        } else {
            handleMotorcycleDisconnect()
        }
    }
    
    func dashboardManager(_ manager: PTBluetoothServerManager, dashboardData data: Any?) {
        handleMotorcycleData(data: data)
    }
}
