//
//  PTWeatherManager.swift
//  PTSpeed
//
//  Created by 邓杰豪 on 30/7/2026.
//

import Foundation
import WeatherKit
import CoreLocation
import UIKit
import PooTools
import PToolsLogging
import QWeatherSDK

@MainActor
final class PTWeatherManager {
    public static let shared = PTWeatherManager()
        
    // 实例化官方的天气服务对象
    private var weatherService: WeatherService?

    // EN: Keep the configured QWeather actor optional so an unavailable fallback never crashes the app.
    // ES: Mantiene opcional el actor de QWeather para que una reserva no disponible nunca bloquee la app.
    // 中文：将已配置的 QWeather actor 保持为可选，备用服务不可用时不会让 App 崩溃。
    private var qWeatherService: QWeather?
    
    // MARK: - 🌟 节流(Throttling) 核心属性
    private let kLastFetchTime = CDLocalDataScope.current.namespacedKey("PTWeather_LastFetchTime")
    private let kLastFetchLat = CDLocalDataScope.current.namespacedKey("PTWeather_LastFetchLat")
    private let kLastFetchLon = CDLocalDataScope.current.namespacedKey("PTWeather_LastFetchLon")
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
    private enum Decoration {
        case cached(String)
        case apple(WeatherCondition)

        var key: String {
            switch self {
            case .cached(let value): return value
            case .apple(let condition): return "Apple_\(condition.description)"
            }
        }

        // A localized cached description is a heuristic; the live typed
        // condition must be allowed to replace it even when text matches.
        var renderKey: String {
            switch self {
            case .cached: return "cached:" + key
            case .apple: return "typed:" + key
            }
        }
    }
    private var latestDecoration: Decoration?

    private init() {}

    // EN: Both current-weather animation and route-risk analysis receive the same initialized service.
    // ES: La animación meteorológica actual y el análisis de ruta reciben el mismo servicio inicializado.
    // 中文：当前天气动画和路线风险分析共用同一个已经初始化完成的服务。
    var serviceAvailability: CDServiceAvailability {
        CDCapabilityPolicy.availability(for: .weatherKit)
    }

    func configureQWeather(_ service: QWeather) {
        guard CDCapabilityPolicy.isAvailable(.independentWeatherService) else { return }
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
        guard CDCapabilityPolicy.isAvailable(.weatherKit) else {
            PTLogger.debug("weather.unavailable_by_profile", category: .network)
            return
        }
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
        guard CLLocationCoordinate2DIsValid(location.coordinate),
              CDCapabilityPolicy.isAvailable(.weatherKit) else {
            PTLogger.debug("weather.unavailable_by_profile", category: .network)
            return
        }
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
        let service = weatherService ?? WeatherService.shared
        weatherService = service
        requestTask = Task { @MainActor [weak self, service] in
            guard let self else { return }
            do {
                let weather = try await service.weather(for: location)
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

    // Presentation fan-out only. Weather requests, throttle, fallback and
    // persistence above remain independent of the number of visible scenes.
    private func playCachedAnimation(effectCode: String) {
        guard effectCode.hasPrefix("Apple_") || effectCode.hasPrefix("QWeather_") else { return }
        if latestDecoration?.key != effectCode {
            latestDecoration = .cached(effectCode)
        }
        renderActiveDecorations()
    }

    private func applyWeatherAnimation(for condition: WeatherCondition) {
        latestDecoration = .apple(condition)
        renderActiveDecorations()
    }

    private func applyQWeatherAnimation(iconCode: String) {
        playCachedAnimation(effectCode: "QWeather_\(iconCode)")
    }

    private func renderActiveDecorations() {
        for scene in PTSceneContext.connectedWindowScenes()
        where scene.session.role == .windowApplication && scene.activationState == .foregroundActive {
            renderLatestDecoration(in: scene)
        }
    }

    func renderLatestDecoration(in scene: UIWindowScene) {
        guard scene.session.role == .windowApplication, scene.activationState == .foregroundActive,
              let owner = scene.delegate as? SceneDelegate,
              let decoration = latestDecoration else { return }
        owner.applyWeatherDecoration(key: decoration.renderKey, in: scene) { overlay in
            switch decoration {
            case .apple(let condition):
                overlay.updateWeatherEffect(for: condition)
            case .cached(let code):
                if code.hasPrefix("QWeather_") {
                    overlay.updateWeatherEffect(by: String(code.dropFirst("QWeather_".count)))
                } else if code.hasPrefix("Apple_") {
                    overlay.updateWeatherEffect(byAppleDescription: String(code.dropFirst("Apple_".count)))
                }
            }
        }
    }
}
