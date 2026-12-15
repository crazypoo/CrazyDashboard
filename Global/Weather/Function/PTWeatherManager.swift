//
//  PTWeatherManager.swift
//  PTSpeed
//
//  Created by 邓杰豪 on 30/7/2026.
//

import Foundation
import WeatherKit
import CoreLocation
import PooTools
import PToolsLogging
import QWeatherSDK

@MainActor
final class PTWeatherManager {
    public static let shared = PTWeatherManager()
        
    // 实例化官方的天气服务对象
    private let weatherService = WeatherService.shared

    // EN: Keep the configured QWeather actor optional so an unavailable fallback never crashes the app.
    // ES: Mantiene opcional el actor de QWeather para que una reserva no disponible nunca bloquee la app.
    // 中文：将已配置的 QWeather actor 保持为可选，备用服务不可用时不会让 App 崩溃。
    private var qWeatherService: QWeather?
    
    // MARK: - 🌟 节流(Throttling) 核心属性
    private let kLastFetchTime = "PTWeather_LastFetchTime"
    private let kLastFetchLat = "PTWeather_LastFetchLat"
    private let kLastFetchLon = "PTWeather_LastFetchLon"
    private let kLastWeatherEffect = "PTWeather_LastEffectCode" // 缓存上一次播放的特效代码

    /// 时间阈值：15分钟 (15 * 60 秒)。15分钟内不再重复请求。
    private let timeThreshold: TimeInterval = 30 * 60
    /// 距离阈值：10000米 (10公里)。如果机车跨区行驶超过10公里，即使没到15分钟也重新请求。
    private let distanceThreshold: CLLocationDistance = 10000

    /// 连续请求失败的次数记录
    private var retryCount: Int = 0
    /// 最大允许连续失败次数
    private let maxRetryLimit: Int = 5
    private var requestGeneration: UInt64 = 0
    private var requestTask: Task<Void, Never>?
    private var requestLocation: CLLocation?
    private var cachedFetchTime: Date?
    private var cachedFetchLocation: CLLocation?
    private var hasLoadedThrottleState = false
    private weak var lastEffectScene: SceneDelegate?
    private var lastAppliedEffect: String?

    private init() {}

    // EN: Both current-weather animation and route-risk analysis receive the same initialized service.
    // ES: La animación meteorológica actual y el análisis de ruta reciben el mismo servicio inicializado.
    // 中文：当前天气动画和路线风险分析共用同一个已经初始化完成的服务。
    func configureQWeather(_ service: QWeather) {
        qWeatherService = service
    }
    
    private var lastFetchTime: Date? {
        return UserDefaults.standard.object(forKey: kLastFetchTime) as? Date
    }

    private var lastFetchLocation: CLLocation? {
        let lat = UserDefaults.standard.double(forKey: kLastFetchLat)
        let lon = UserDefaults.standard.double(forKey: kLastFetchLon)
        // 0.0, 0.0 表示可能从未存过
        if lat == 0.0 && lon == 0.0 { return nil }
        return CLLocation(latitude: lat, longitude: lon)
    }

    // MARK: - 🌟 新增：强制刷新天气
    /// 无视时间和距离限制，立刻强制请求最新天气
    public func forceRefreshWeather(for location: CLLocation) {
        PTLogger.debug("weather.refresh.requested", category: .network)
        requestGeneration &+= 1
        requestTask?.cancel()
        requestTask = nil
        requestLocation = nil
        loadThrottleStateIfNeeded()
        cachedFetchTime = nil
        UserDefaults.standard.removeObject(forKey: kLastFetchTime)
        // 2. 清零重试次数
        self.retryCount = 0
        // 3. 正常走请求逻辑
        self.fetchCurrentWeather(for: location)
    }

    /// 获取指定坐标的当前实时天气
    /// - Parameter location: 传入一个 CLLocation 坐标 (包含经纬度)
    /// - Returns: 返回包含温度、天气状态等信息的 CurrentWeather 对象
    private func loadThrottleStateIfNeeded() {
        guard !hasLoadedThrottleState else { return }
        hasLoadedThrottleState = true
        cachedFetchTime = lastFetchTime
        cachedFetchLocation = lastFetchLocation
    }

    public func fetchCurrentWeather(for location: CLLocation) {
        guard CLLocationCoordinate2DIsValid(location.coordinate) else { return }
        loadThrottleStateIfNeeded()
        // Nearby updates join the in-flight lookup before creating a provider task.
        if requestTask != nil, let requestLocation,
           location.distance(from: requestLocation) < distanceThreshold { return }
        if let lastTime = cachedFetchTime, let lastLoc = cachedFetchLocation {
            let timeElapsed = Date().timeIntervalSince(lastTime)
            let distanceMoved = location.distance(from: lastLoc)
            
            if timeElapsed >= 0 && timeElapsed < timeThreshold && distanceMoved < distanceThreshold {
                
                // 🌟 如果此时 App 是刚刚重启的，界面上可能没有特效，我们需要从本地读出来并恢复
                if let cachedEffect = UserDefaults.standard.string(forKey: kLastWeatherEffect) {
                    self.playCachedAnimation(effectCode: cachedEffect)
                }
                return
            } else {
                // 超过 30 分钟或移动超过 10 公里，放行！重置失败次数
                self.retryCount = 0
            }
        }
        
        // 🚨 第二步：更新记录，准备放行请求
        let now = Date()
        cachedFetchTime = now
        cachedFetchLocation = location
        requestLocation = location
        UserDefaults.standard.set(now, forKey: kLastFetchTime)
        UserDefaults.standard.set(location.coordinate.latitude, forKey: kLastFetchLat)
        UserDefaults.standard.set(location.coordinate.longitude, forKey: kLastFetchLon)
        
        PTLogger.debug("weather.primary.request", category: .network)
        
        // Cancel superseded work; only the latest accepted location may update UI or retry state.
        requestGeneration &+= 1
        let generation = requestGeneration
        requestTask?.cancel()
        requestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let weather = try await weatherService.weather(for: location)
                guard !Task.isCancelled, self.requestGeneration == generation else { return }
                let currentCondition = weather.currentWeather.condition
                PTLogger.debug("weather.primary.success", category: .network)
                
                self.retryCount = 0
                
                // 🌟 成功拿到官方天气后，持久化当前天气的特征码，并播放动画
                let effectCode = "Apple_\(currentCondition.description)"
                UserDefaults.standard.set(effectCode, forKey: kLastWeatherEffect)
                
                self.applyWeatherAnimation(for: currentCondition)
                self.requestTask = nil
                
            } catch {
                guard !Task.isCancelled, self.requestGeneration == generation else { return }
                self.requestTask = nil
                PTLogger.warning("weather.primary.failed", category: .network)
                
                // 🌟 第四步：失败与重试逻辑的智能分流
                self.retryCount += 1
                
                if self.retryCount < self.maxRetryLimit {
                    // 情况 A：主动清空记录的时间，让下一次定位回调能立刻突破拦截阀，实现快速重试
                    self.cachedFetchTime = nil
                    UserDefaults.standard.removeObject(forKey: kLastFetchTime)
                    PTLogger.debug("weather.primary.retry", category: .network)
                } else {
                    // 情况 B：触发熔断保护，进入 30 分钟休眠期，并开启降级方案
                    PTLogger.warning("weather.primary.circuit_open", category: .network)
                    self.fetchQWeatherFallback(for: location, generation: generation)
                }
            }
        }
    }
    
    // MARK: - 和风天气 (QWeather) 降级方案
    /// 使用和风天气 API 获取备用天气数据
    private func fetchQWeatherFallback(for location: CLLocation, generation: UInt64) {
        guard let qWeatherService else {
            PTLogger.debug("weather.fallback.unavailable", category: .network)
            return
        }

        requestTask = Task { @MainActor [weak self, qWeatherService] in
            guard let self else { return }
            do {
                let lon = String(format: "%.2f", location.coordinate.longitude)
                let lat = String(format: "%.2f", location.coordinate.latitude)
                let parameter = WeatherParameter(location: "\(lon),\(lat)")
                
                let response = try await qWeatherService.weatherNow(parameter)
                guard !Task.isCancelled, self.requestGeneration == generation else { return }
                let iconCode = response.now.icon
                
                // 🌟 成功拿到和风天气后，持久化和风的特征码，并播放动画
                let effectCode = "QWeather_\(iconCode)"
                UserDefaults.standard.set(effectCode, forKey: kLastWeatherEffect)
                
                self.playCachedAnimation(effectCode: effectCode)
                self.requestTask = nil
            } catch {
                guard !Task.isCancelled, self.requestGeneration == generation else { return }
                self.requestTask = nil
                PTLogger.warning("weather.fallback.failed", category: .network)
            }
        }
    }

    private func playCachedAnimation(effectCode: String) {
        guard let scene = PTWindowSceneDelegate.sceneDelegate() as? SceneDelegate else { return }
        guard lastEffectScene !== scene || lastAppliedEffect != effectCode else { return }
        lastEffectScene = scene
        lastAppliedEffect = effectCode

        // 解析缓存的代码
        if effectCode.hasPrefix("QWeather_") {
            let icon = effectCode.replacingOccurrences(of: "QWeather_", with: "")
            scene.weatherOverlay.updateWeatherEffect(by: icon)
        } else if effectCode.hasPrefix("Apple_") {
            // 注意：这里由于你的 SceneDelegate 里的 updateWeatherEffect(for:) 接收的是枚举
            // 如果不好将 String 转回官方枚举，你可以直接让 scene 根据字符串执行动画逻辑
            // 为了安全起见，这里我建议你在 scene 的 weatherOverlay 增加一个方法来接收 String 标识
            scene.weatherOverlay.updateWeatherEffect(byAppleDescription: effectCode.replacingOccurrences(of: "Apple_", with: ""))
        }
    }

    /// 将官方天气状态映射为对应的特效
    private func applyWeatherAnimation(for condition: WeatherCondition) {
        guard let scene = PTWindowSceneDelegate.sceneDelegate() as? SceneDelegate else { return }
        scene.weatherOverlay.updateWeatherEffect(for: condition)
        lastEffectScene = scene
        lastAppliedEffect = "Apple_\(condition.description)"
    }
    
    /// 和风天气代号的动画映射
    private func applyQWeatherAnimation(iconCode: String) {
        guard let scene = PTWindowSceneDelegate.sceneDelegate() as? SceneDelegate else { return }        
        scene.weatherOverlay.updateWeatherEffect(by: iconCode)
    }
}
