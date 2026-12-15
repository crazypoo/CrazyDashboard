// swift-tools-version: 6.0
import PackageDescription

// Temporary app-local import compatibility boundary for the previous PooTools
// CocoaPods subspec closure. No copied implementation or binary framework.
let package = Package(
    name: "CrazyDashboardPToolsCompatibility",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "CrazyDashboardPToolsCompatibility", targets: ["PooTools"])
    ],
    dependencies: [
        .package(url: "https://github.com/crazypoo/PTools.git", revision: "bb0fdadbfe61a9daa467e9703c235b665685e908"),
        .package(url: "https://github.com/SnapKit/SnapKit.git", exact: "5.7.1"),
        .package(url: "https://github.com/hackiftekhar/IQKeyboardManager.git", exact: "8.0.3"),
        .package(url: "https://github.com/hackiftekhar/IQKeyboardToolbarManager.git", exact: "1.1.5"),
        .package(url: "https://github.com/hackiftekhar/IQKeyboardToolbar.git", exact: "1.1.4")
    ],
    targets: [
        .target(
            name: "PooTools",
            dependencies: [
                .product(name: "ptools", package: "PTools"),
                .product(name: "PooToolsDEBUG", package: "PTools"),
                .product(name: "PooToolsWhatsNewsKit", package: "PTools"),
                .product(name: "PTLocationPermission", package: "PTools"),
                .product(name: "PooToolsMotion", package: "PTools"),
                .product(name: "PooToolsNetwork", package: "PTools"),
                .product(name: "PooToolsHud", package: "PTools"),
                .product(name: "PooToolsProgressBar", package: "PTools"),
                .product(name: "PooToolsInstructions", package: "PTools"),
                .product(name: "PTMicPermission", package: "PTools"),
                .product(name: "PooToolsPhotoPicker", package: "PTools"),
                .product(name: "PooToolsCustomerLabel", package: "PTools"),
                .product(name: "PooToolsMediaViewer", package: "PTools"),
                .product(name: "PooToolsVision", package: "PTools"),
                .product(name: "PooToolsPicker", package: "PTools"),
                .product(name: "PTCameraPermission", package: "PTools"),
                .product(name: "PTMotionPermission", package: "PTools"),
                .product(name: "PTNotificationPermission", package: "PTools"),
                .product(name: "PToolsBackgroundTasks", package: "PTools"),
                .product(name: "PToolsConnectivity", package: "PTools"),
                .product(name: "PToolsDeepLink", package: "PTools"),
                .product(name: "PToolsDevice", package: "PTools"),
                .product(name: "PToolsLogging", package: "PTools"),
                .product(name: "PToolsNotifications", package: "PTools"),
                .product(name: "PToolsOverlay", package: "PTools"),
                .product(name: "PToolsRouteCore", package: "PTools"),
                .product(name: "PToolsStorage", package: "PTools"),
                .product(name: "PToolsStorageCore", package: "PTools"),
                .product(name: "PToolsSymbols", package: "PTools"),
                .product(name: "PToolsModelCore", package: "PTools"),
                .product(name: "PToolsModelLegacyKakaJSON", package: "PTools"),
                .product(name: "PToolsModelLegacySmartCodable", package: "PTools"),
                .product(name: "PooToolsImagePicker", package: "PTools"),
                .product(name: "PooToolsKeyChain", package: "PTools"),
                .product(name: "PooToolsLivePhoto", package: "PTools"),
                .product(name: "PooToolsLoading", package: "PTools"),
                .product(name: "PooToolsMediaCore", package: "PTools"),
                .product(name: "PooToolsPageControl", package: "PTools"),
                .product(name: "PooToolsPDF", package: "PTools"),
                .product(name: "PooToolsSearchBar", package: "PTools"),
                .product(name: "PooToolsShare", package: "PTools"),
                .product(name: "SnapKit", package: "SnapKit"),
                .product(name: "IQKeyboardManagerSwift", package: "IQKeyboardManager"),
                .product(name: "IQKeyboardToolbarManager", package: "IQKeyboardToolbarManager"),
                .product(name: "IQKeyboardToolbar", package: "IQKeyboardToolbar")
            ]
        )
    ]
)
