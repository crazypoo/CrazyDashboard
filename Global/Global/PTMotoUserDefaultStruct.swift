//
//  PTMotoUserDefaultStruct.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 21/7/2026.
//

import UIKit
import PooTools
import PToolsStorageCore
import PToolsConfiguration

struct PTMotoUserDefaultStruct {
    @PTUserDefault(withKey: PTLocalAppFlags.appFirst.key.rawValue, defaultValue: PTLocalAppFlags.appFirst.defaultValue) public static var appFirst:Bool
    @PTUserDefault(withKey: "PTUserLanguage", defaultValue: "zh") public static var userSetLanguage:String
    @PTUserDefault(withKey: "ble_data_hex_get", defaultValue: false) public static var BleTestDataGet:Bool
    @PTUserDefault(withKey: "NavMute", defaultValue: false) public static var NavMute:Bool
    @PTUserDefault(withKey: "MotoLinkedAPP", defaultValue: false) public static var MotoLinkedAPP:Bool
    @PTUserDefault(withKey: PTLocalAppFlags.coachFirst.key.rawValue, defaultValue: PTLocalAppFlags.coachFirst.defaultValue) public static var CoachFirst:Bool
    @PTUserDefault(withKey: "OBDID", defaultValue: "") public static var OBDID:String
    // EN: Automatic OBD connection is opt-in so app launch never starts a scan implicitly.
    // ES: La conexión OBD automática requiere activación explícita para que el lanzamiento no inicie un escaneo.
    // 中文：OBD 自动连接必须显式开启，确保 App 启动不会隐式开始扫描。
    @PTUserDefault(withKey: "OBDAutoConnectEnabled", defaultValue: false) public static var OBDAutoConnectEnabled:Bool

    // EN: Intercom restoration is opt-in so a cold launch never starts peer discovery or audio services.
    // ES: La restauración del intercomunicador requiere activación explícita para que el arranque no inicie descubrimiento ni audio.
    // 中文：对讲状态恢复必须显式开启，确保冷启动不会自动组网或启动音频服务。
    @PTUserDefault(withKey: "PTTLaunchAutoRestoreEnabled", defaultValue: false) public static var PTTLaunchAutoRestoreEnabled:Bool

    // EN: Keep the explicit PTT nickname in the shared preference layer without starting audio services.
    // ES: Conserva el apodo explícito de PTT en preferencias compartidas sin iniciar servicios de audio.
    // 中文：将用户明确设置的 PTT 昵称放在共享偏好层，读取时不会启动音频服务。
    @PTUserDefault(withKey: "PT_CustomUserName", defaultValue: "") public static var PTTCustomUserName:String

    // EN: Anti-theft monitoring is a user opt-in and never arms from stale launch data.
    // ES: La vigilancia antirrobo requiere consentimiento del usuario y nunca se arma con datos antiguos al iniciar.
    // 中文：防盗监控必须由用户主动开启，冷启动不会依据旧数据自动布防。
    @PTUserDefault(withKey: "PTAntiTheftMonitoringEnabled", defaultValue: false) public static var PTAntiTheftMonitoringEnabled:Bool

    // EN: Album-art dashboard decoration is enabled by default and never changes semantic vehicle colors.
    // ES: La decoración del tablero basada en la portada está activada por defecto y nunca cambia colores semánticos del vehículo.
    // 中文：专辑封面仪表盘装饰默认开启，但绝不改变车辆语义颜色。
    @PTUserDefault(withKey: PTLocalAppFlags.dashboardArtwork.key.rawValue, defaultValue: PTLocalAppFlags.dashboardArtwork.defaultValue) public static var PTDashboardArtworkThemeEnabled:Bool

    // EN: The Pit Wall is opt-in and only starts while the iPhone scene is active.
    // ES: El Pit Wall requiere activación explícita y solo arranca mientras la escena del iPhone está activa.
    // 中文：Pit Wall 默认关闭，并且只在 iPhone 场景活跃时启动。
    @PTUserDefault(withKey: "PTPitWallEnabled", defaultValue: false) public static var PTPitWallEnabled:Bool
    
    @PTUserDefault(withKey: "PTMotoSafteyMileValue", defaultValue: 2500) public static var PTMotoSafteyMileValue:Double
}


// Only local app presentation/submission choices belong here. Vehicle
// configuration, BLE/OBD, PTT transport, shared widget keys and Keychain
// continue to use their original storage. PTStorageKey supplies the typed
// key contract, but the existing native Bool representation is retained:
/// PTStorage's namespaced Codable Data would not be readable by older builds.
nonisolated struct PTLocalAppFlag: Sendable {
    let key: PTStorageKey<Bool>
    let configurationKey: PTConfigKey<Bool>
    let definition: PTFeatureFlagDefinition
    var defaultValue: Bool { configurationKey.defaultValue }

    init(_ key: String, defaultValue: Bool) {
        self.key = PTStorageKey<Bool>(key)
        self.configurationKey = PTConfigKey(name: key, defaultValue: defaultValue)
        self.definition = PTFeatureFlagDefinition(name: key, defaultState: defaultValue ? .enabled : .disabled)
    }

    private var scopedKey: String {
        CDLocalDataScope.current.namespacedKey(configurationKey.name)
    }

    func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: scopedKey) == nil
            ? definition.defaultState == .enabled
            : defaults.bool(forKey: scopedKey)
    }

    func set(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: scopedKey)
    }
}

nonisolated enum PTLocalAppFlags {
    // Legacy PTUserDefault consumers retain their exact cast/default and lock semantics.
    static let appFirst = PTLocalAppFlag("PTAppFirst", defaultValue: true)
    static let coachFirst = PTLocalAppFlag("CoachFirst", defaultValue: true)
    static let dashboardArtwork = PTLocalAppFlag("PTDashboardArtworkThemeEnabled", defaultValue: true)
    static let onlineLyrics = PTLocalAppFlag("lyrics_online_lookup_enabled", defaultValue: false)
    static let lyricsConsentPrompted = PTLocalAppFlag("lyrics_online_lookup_consent_prompted", defaultValue: false)
    static let spotlightIndexing = PTLocalAppFlag("pt_moto_spotlight_enabled", defaultValue: true)
    static let localPerformanceMetrics = PTLocalAppFlag("CrazyDashboard.Performance.LocalMetricsEnabled", defaultValue: false)
    // Preserve the existing feedback setting's historical default, not a new grant.
    static let feedbackSubmission = PTLocalAppFlag("CrazyDashboard.Feedback.Consent", defaultValue: true)
    // A requested but unconfirmed deletion must survive process restart.
    static let feedbackPendingPurge = PTLocalAppFlag("CrazyDashboard.Feedback.PendingPurgeRequired", defaultValue: false)
    static let feedbackHistoryPurgeRequired = PTLocalAppFlag("CrazyDashboard.Feedback.HistoryPurgeRequired", defaultValue: false)
}

// A typed local presentation preference that preserves the historical native
// String representation. No Codable migration, remote source or App Group.
nonisolated struct PTLocalRawStringPreference<Value: RawRepresentable & Sendable>: Sendable where Value.RawValue == String {
    let key: PTStorageKey<String>
    let configurationKey: PTConfigKey<String>
    let defaultValue: Value

    init(_ name: String, defaultValue: Value) {
        key = PTStorageKey<String>(name)
        configurationKey = PTConfigKey(name: name, defaultValue: defaultValue.rawValue)
        self.defaultValue = defaultValue
    }

    private var scopedKey: String {
        CDLocalDataScope.current.namespacedKey(configurationKey.name)
    }

    func value(in defaults: UserDefaults) -> Value {
        guard let raw = defaults.string(forKey: scopedKey),
              let result = Value(rawValue: raw) else { return defaultValue }
        return result
    }

    func set(_ value: Value, in defaults: UserDefaults) {
        defaults.set(value.rawValue, forKey: scopedKey)
    }
}
