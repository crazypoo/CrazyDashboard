//
//  PTFeedbackPresentation.swift
//  CrazyDashboard
//

import Foundation
import UIKit
import PToolsTheme

@MainActor
enum PTFeedbackPresentation {
    static func text(
        _ key: String,
        fallback: String
    ) -> String {
        let translated = PTDashboardConfig.languageFunc(
            text: key
        )

        return translated == key
            ? fallback
            : translated
    }

    static func categoryTitle(
        _ value: PTFeedbackCategory
    ) -> String {
        switch value {
        case .bug:
            return text("feedback_category_bug", fallback: "Bug")
        case .suggestion:
            return text("feedback_category_suggestion", fallback: "功能建议")
        case .usability:
            return text("feedback_category_usability", fallback: "使用体验")
        case .localization:
            return text("feedback_category_localization", fallback: "语言/翻译")
        case .compatibility:
            return text("feedback_category_compatibility", fallback: "兼容性")
        case .protocolResearch:
            return text("feedback_category_protocol", fallback: "协议研究")
        case .other:
            return text("feedback_category_other", fallback: "其他")
        }
    }

    static func moduleTitle(
        _ value: PTFeedbackModule
    ) -> String {
        switch value {
        case .app: return "App"
        case .xp400Dashboard: return "XP400 Dashboard"
        case .obd: return "OBD"
        case .ymobd: return "YMOBD"
        case .navigation: return text("feedback_module_navigation", fallback: "导航")
        case .carPlay: return "CarPlay"
        case .watch: return "Watch"
        case .widget: return "Widget"
        case .music: return text("feedback_module_music", fallback: "音乐")
        case .ride: return text("feedback_module_ride", fallback: "骑行")
        case .mock: return "Mock"
        case .cloud: return "CloudKit"
        case .protocolResearch: return text("feedback_category_protocol", fallback: "协议研究")
        case .other: return text("feedback_category_other", fallback: "其他")
        }
    }

    static func statusTitle(
        _ status: PTFeedbackStatus
    ) -> String {
        switch status {
        case .submitted:
            return text("feedback_status_submitted", fallback: "已提交")
        case .accepted:
            return text("feedback_status_accepted", fallback: "已收到")
        case .grouped:
            return text("feedback_status_grouped", fallback: "已合并分析")
        case .reviewing:
            return text("feedback_status_reviewing", fallback: "评估中")
        case .published:
            return text("feedback_status_published", fallback: "已采纳")
        case .planned:
            return text("feedback_status_planned", fallback: "处理中")
        case .resolved:
            return text("feedback_status_resolved", fallback: "已解决")
        case .declined:
            return text("feedback_status_declined", fallback: "暂未采纳")
        case .duplicate:
            return text("feedback_status_duplicate", fallback: "已合并到已有问题")
        case .rejected:
            return text("feedback_status_rejected", fallback: "无法处理")
        }
    }
}


// Local ordinary UI only; instrument palettes, navigation chrome and safety
// resolvers never read this preference. Existing installs remain dark.
nonisolated enum PTOrdinaryAppearance: String, CaseIterable, Sendable {
    case dark, light, system
}

@MainActor
enum PTOrdinaryPageTheme {
    private static let preference = PTLocalRawStringPreference<PTOrdinaryAppearance>(
        "CrazyDashboard.OrdinaryAppearance", defaultValue: .dark)
    private static let theme = PToolsTheme.PTTheme()

    static var appearance: PTOrdinaryAppearance {
        get { preference.value(in: .standard) }
        set { preference.set(newValue, in: .standard) }
    }

    // Resolve the immutable PTools adaptive token using the owning view's
    // traits, not a global active scene. UIKit high-contrast semantic colors
    // supply accessible variants where the pinned palette has no override.
    static func color(_ token: PToolsTheme.PTColorToken, fallback: UIColor) -> UIColor {
        let adaptive = theme.colors.color(for: token)
        return UIColor { traits in
            if traits.accessibilityContrast == .high { return fallback.resolvedColor(with: traits) }
            let value = adaptive.value(isDark: traits.userInterfaceStyle == .dark, highContrast: false)
            return UIColor(red: value.red, green: value.green, blue: value.blue, alpha: value.alpha)
        }
    }

    static func apply(to view: UIView) {
        switch appearance {
        case .dark: view.overrideUserInterfaceStyle = .dark
        case .light: view.overrideUserInterfaceStyle = .light
        case .system: view.overrideUserInterfaceStyle = .unspecified
        }
        view.backgroundColor = color(.backgroundPrimary, fallback: .systemBackground)
    }

    static func apply(to table: UITableView) {
        table.backgroundColor = color(.backgroundSecondary, fallback: .systemGroupedBackground)
        table.separatorColor = color(.separator, fallback: .separator)
    }

    static var primaryText: UIColor { color(.textPrimary, fallback: .label) }
    static var secondaryText: UIColor { color(.textSecondary, fallback: .secondaryLabel) }

    static func appearanceTitle(_ value: PTOrdinaryAppearance) -> String {
        let language = PTDashboardConfig.selectedLanguageIdentifier
        switch value {
        case .dark: return language.hasPrefix("zh") ? "深色" : language.hasPrefix("es") ? "Oscuro" : "Dark"
        case .light: return language.hasPrefix("zh") ? "浅色" : language.hasPrefix("es") ? "Claro" : "Light"
        case .system: return language.hasPrefix("zh") ? "跟随系统" : language.hasPrefix("es") ? "Sistema" : "System"
        }
    }

    static var settingTitle: String {
        let language = PTDashboardConfig.selectedLanguageIdentifier
        if language.hasPrefix("zh-Hant") { return "一般頁面外觀" }
        if language.hasPrefix("zh") { return "普通页面外观" }
        if language.hasPrefix("es") { return "Apariencia de páginas" }
        return "Ordinary page appearance"
    }
}
