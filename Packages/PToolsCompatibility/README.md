# PTools SwiftPM migration checkpoint (CD-PTOOLS-011–020)

- Base: `5eb4a2cd4dd14347c78316030cf709361bb427c4`
- PTools: `bb0fdadbfe61a9daa467e9703c235b665685e908` (VERSION 5.69.0 development revision).
- Build and marketing version unchanged.
- Removed all 16 PooTools CocoaPods entries and their exclusive transitive Pods; retained AMap, Bugly, FlagKit and Debug-only LookinServer.
- Local package links the old subspec closure's upstream SwiftPM products and maintains a temporary `import PooTools` surface. No copied implementation, PooToolsAll product, or vehicle/OBD/BLE business source changes. Flag aliases ptools. Direct SnapKit/IQKeyboard imports have explicit dependencies matching upstream pins.
- Removed obsolete manual framework linker flags. Retained remaining CocoaPods integration, xcconfig, Jieli embedding, QWeatherSDK, and versions. PTSpeed and hosted tests link the local product; Watch/Widget are unchanged.
- Both Xcode Package.resolved files are seeded from actual upstream PTools pins plus the existing workspace QWeather 5.2.2 pin and fixed PTools revision (v2 without fabricated origin hash). Previously the project lock had QWeather 5.3.0; the normal CocoaPods workspace lock is authoritative for this migration. This is **not** a successful resolution of the combined graph. Pod lock is pruned from the existing graph, retaining remaining versions/checksums; the Podfile checksum is recalculated. Regenerate/verify locks on macOS.
- Source/project checkpoint, NOT a build-verified merge candidate. The editing environment has no Xcode or CocoaPods. API compatibility, resource bundles, test-host linkage, dependency resolution and simulator architectures remain to be checked. Does not claim all CD-PTOOLS-001–030 tasks complete.

## Local validation on macOS

```sh
pod install
xcodebuild -resolvePackageDependencies -workspace CrazyDashboard.xcworkspace -scheme PTSpeed
xcodebuild -workspace CrazyDashboard.xcworkspace -scheme PTSpeed -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -workspace CrazyDashboard.xcworkspace -scheme PTSpeed -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -workspace CrazyDashboard.xcworkspace -scheme PTSpeed -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build-for-testing
```

Review any lockfile changes; run hosted tests on a supported simulator/device and verify Watch/Widget, BLE/OBD fixtures, navigation, permissions, resources and Debug/Release behavior. Do not merge before validation. Make compile-only fixes separately if needed; replace legacy imports explicitly during modernization. Do not use an unpinned branch or update all Pods to fix migration. Revert this commit to restore baseline.
