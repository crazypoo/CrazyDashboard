#!/usr/bin/env python3
"""Static guard for service entry points that require explicit capability checks."""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ERRORS: list[str] = []


def require(condition: bool, message: str) -> None:
    if not condition:
        ERRORS.append(message)


def require_order(
    relative_path: str,
    gate: str,
    operation: str,
    start_marker: str | None = None,
) -> None:
    path = ROOT / relative_path
    if not path.is_file():
        require(False, f"Missing service adapter: {relative_path}")
        return
    source = path.read_text(encoding="utf-8")
    start = source.find(start_marker) if start_marker else 0
    if start < 0:
        require(False, f"{relative_path}: missing operation scope {start_marker}")
        return
    gate_index = source.find(gate, start)
    operation_index = source.find(operation, start)
    require(gate_index >= 0, f"{relative_path}: missing capability gate {gate}")
    require(operation_index >= 0, f"{relative_path}: missing service operation {operation}")
    require(
        gate_index >= 0 and operation_index >= 0 and gate_index < operation_index,
        f"{relative_path}: {gate} must precede {operation}",
    )


require_order("Global/Cloud/Core/PTCloudKitContainerProvider.swift","CDServiceRegistry.require(.cloudKit)","CKContainer(identifier:")
require_order("Global/Cloud/Core/PTCloudKitConfiguration.swift","CDServiceRegistry.require(.cloudKit)","object(forInfoDictionaryKey:")
require_order("Global/Global/PTDataPersistenceActor.swift","CDCapabilityPolicy.isAvailable(.iCloudDocuments)","fileManager.url(forUbiquityContainerIdentifier: nil)","private func cloudDirectoryURL(createIfNeeded: Bool)")
require_order("Global/Feedback/CloudKit/PTFeedbackPushManager.swift","CDCapabilityPolicy.isAvailable(.remoteNotifications)","UIApplication.shared.registerForRemoteNotifications()","func registerForRemoteNotifications()")
require_order("PTSpeed/AppDelegate.swift","CDCapabilityPolicy.isAvailable(.independentWeatherService)","QWeather.getInstance","private func configureWeatherService()")
require_order("Global/Weather/Function/PTWeatherManager.swift","CDCapabilityPolicy.isAvailable(.weatherKit)","WeatherService.shared","public func forceRefreshWeather(for location: CLLocation)")
require_order("Global/Weather/Function/PTRouteWeatherRisk.swift","CDServiceRegistry.require(.weatherKit)","WeatherService.shared.weather(")
require_order("Global/Weather/Function/PTRouteWeatherRisk.swift","CDServiceRegistry.require(.independentWeatherService)","service.weather168h")
require_order("Global/Feature/PTRoadbookSharePlay.swift","CDCapabilityPolicy.isAvailable(.groupActivities)","startListening()","private init()")
require_order("Global/Widget/PTWatchConnectivityManager.swift","CDCapabilityPolicy.isAvailable(.watchConnectivity)","session.activate()","private override init()")
require_order("Global/LiveActivity/PTLiveActivityManager.swift","CDCapabilityPolicy.isAvailable(.liveActivities)","Activity.request","public func startNavigationActivity")
require_order("Global/Widget/PTWidgetManager.swift","CDCapabilityPolicy.isAvailable(.appGroups)","PTWidgetDataKeys.sharedDefaults()","private var sharedDefaults")
require_order("Global/AppUpdate/PTAppUpdateManager.swift","CDCapabilityPolicy.isAvailable(.appUpdateManifest)","requestManifest(at: manifestURL)","func checkIfNeeded")

for relative_path in ("Global", "PTSpeed"):
    root = ROOT / relative_path
    for path in root.rglob("*.swift") if root.exists() else ():
        try:
            source = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for forbidden in ("CNCopyCurrentNetworkInfo","NEHotspotNetwork.fetchCurrent","kCNNetworkInfoKeySSID"):
            require(forbidden not in source,f"{path.relative_to(ROOT)}: restricted Wi-Fi identity API found")

if ERRORS:
    print("Service access static guard failed:")
    for error in ERRORS:
        print(f"- {error}")
    sys.exit(1)

print("Restricted service call sites contain the required source-level guards.")
