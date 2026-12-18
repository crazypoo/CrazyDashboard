//
//  CDCapabilityRuntime.swift
//  CrazyDashboard
//
//  Compile-time build profile and fail-closed Apple service policy.
//  A build profile describes intent; it never proves Apple authorization.
//

import Foundation

#if CD_LOCAL_ONLY && CD_FREE_DEVELOPMENT
#error("Select exactly one CrazyDashboard build profile.")
#endif
#if CD_LOCAL_ONLY && CD_FULL_DEVELOPMENT
#error("Select exactly one CrazyDashboard build profile.")
#endif
#if CD_LOCAL_ONLY && CD_RELEASE
#error("Select exactly one CrazyDashboard build profile.")
#endif
#if CD_FREE_DEVELOPMENT && CD_FULL_DEVELOPMENT
#error("Select exactly one CrazyDashboard build profile.")
#endif
#if CD_FREE_DEVELOPMENT && CD_RELEASE
#error("Select exactly one CrazyDashboard build profile.")
#endif
#if CD_FULL_DEVELOPMENT && CD_RELEASE
#error("Select exactly one CrazyDashboard build profile.")
#endif

nonisolated public enum CDBuildProfile: String, Sendable, CaseIterable {
    case localOnly
    case freeDevelopment
    case fullDevelopment
    case release

    public static let current: CDBuildProfile = {
        #if CD_LOCAL_ONLY
        return .localOnly
        #elseif CD_FREE_DEVELOPMENT
        return .freeDevelopment
        #elseif CD_FULL_DEVELOPMENT
        return .fullDevelopment
        #elseif CD_RELEASE
        return .release
        #else
        #error("A CrazyDashboard build profile must be selected.")
        #endif
    }()

    public var localizationKey: String {
        switch self {
        case .localOnly: return "cd_profile_local_only"
        case .freeDevelopment: return "cd_profile_free_development"
        case .fullDevelopment: return "cd_profile_full_development"
        case .release: return "cd_profile_release"
        }
    }

    public var isLocalOnly: Bool { self == .localOnly }
    public var isFreeDevelopment: Bool { self == .freeDevelopment }
    public var isFullDevelopment: Bool { self == .fullDevelopment }
    public var isRelease: Bool { self == .release }
}

nonisolated public enum CDCapability: String, Sendable, CaseIterable {
    case cloudKit
    case iCloudDocuments
    case iCloudKeyValueStore
    case weatherKit
    case independentWeatherService
    case wifiInformation
    case remoteNotifications
    case groupActivities
    case appGroups
    case appUpdateManifest
    case widget
    case liveActivities
    case watchConnectivity
    case carPlayDrivingTask
    case increasedMemoryLimit
}

nonisolated public enum CDServiceAvailabilityState: String, Sendable {
    case disabledByProfile
    case authorizationRequired
    case unavailable
    case available
    case temporaryFailure
}

nonisolated public struct CDServiceAvailability: Equatable, Sendable {
    public let state: CDServiceAvailabilityState
    public let capability: CDCapability

    public init(state: CDServiceAvailabilityState, capability: CDCapability) {
        self.state = state
        self.capability = capability
    }

    public var isAvailable: Bool { state == .available }

    public var localizationKey: String {
        switch state {
        case .disabledByProfile: return "cd_service_disabled_by_profile"
        case .authorizationRequired: return "cd_service_authorization_required"
        case .unavailable: return "cd_service_unavailable"
        case .available: return "cd_service_available"
        case .temporaryFailure: return "cd_service_temporary_failure"
        }
    }
}

nonisolated public enum CDServiceUnavailableError: Error, Sendable, Equatable {
    case unavailable(CDCapability, CDServiceAvailabilityState)
}

nonisolated public enum CDCapabilityPolicy {
    // Intentionally empty until Apple confirms lawful authorization for this project.
    // This is source-controlled review state, not a user setting or remote flag.
    private static let reviewedAppleAuthorizations: Set<CDCapability> = []

    public static func availability(for capability: CDCapability) -> CDServiceAvailability {
        switch CDBuildProfile.current {
        case .localOnly, .freeDevelopment:
            return .init(state: .disabledByProfile, capability: capability)
        case .fullDevelopment, .release:
            let state: CDServiceAvailabilityState =
                reviewedAppleAuthorizations.contains(capability)
                ? .available
                : .authorizationRequired
            return .init(state: state, capability: capability)
        }
    }

    public static func isAvailable(_ capability: CDCapability) -> Bool {
        availability(for: capability).isAvailable
    }
}

nonisolated public enum CDServiceRegistry {
    public static func require(_ capability: CDCapability) throws {
        let availability = CDCapabilityPolicy.availability(for: capability)
        guard availability.isAvailable else {
            throw CDServiceUnavailableError.unavailable(
                capability,
                availability.state
            )
        }
    }
}

nonisolated public enum CDLocalDataScope: String, Sendable {
    case unsignedLocal
    case freeDevelopment
    case fullDevelopment
    case production

    public static var current: CDLocalDataScope {
        switch CDBuildProfile.current {
        case .localOnly: return .unsignedLocal
        case .freeDevelopment: return .freeDevelopment
        case .fullDevelopment: return .fullDevelopment
        case .release: return .production
        }
    }

    public func namespacedKey(_ key: String) -> String {
        guard self != .production else { return key }
        return "com.crazypoo.CrazyDashboard.\(rawValue).\(key)"
    }

    public func storageDirectory(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = base
            .appendingPathComponent("CrazyDashboard", isDirectory: true)
            .appendingPathComponent(rawValue, isDirectory: true)
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }
}
