# CD-MODERN dependency and upstream proposal checkpoint

Reviewed CrazyDashboard `371b5a5f74d261febf95888dcc2e0855f03bd2fd` and pinned PTools `bb0fdadbfe61a9daa467e9703c235b665685e908` on 2026-12-15. Source-only findings; no compiler diagnostics, dependency resolution, performance measurements, or PTools repository edits.

## 004 / 101 / 108 — static dependency boundary

| Target | Direct SwiftPM products in project.pbxproj | Other boundary |
|---|---|---|
| PTSpeed | QWeatherSDK, CrazyDashboardPToolsCompatibility | CocoaPods checks/embed/resources; Jieli embed; Watch and Widget embedding |
| PTSpeedTests | CrazyDashboardPToolsCompatibility | hosted test target depends on PTSpeed |
| PTSpeedUITests | none declared | UI test host dependency |
| xp400WidgetExtension | none declared | own synchronized group |
| xp400watch Watch App | none declared | own synchronized group |

The compatibility package exports module PooTools and pins upstream PTools, SnapKit 5.7.1, IQKeyboardManager 8.0.3, IQKeyboardToolbarManager 1.1.5 and IQKeyboardToolbar 1.1.4. It includes the aggregate ptools and explicit legacy product closure. It remains required by frozen sources. Do not remove it before resolving and compiling the full graph.

Both checked-in Package.resolved files agree on PTools revision and QWeatherSDK 5.2.2. The workspace lock lists 29 identities; the project workspace lock lists 30, with additional swift-protobuf 1.37.0. This is a pre-existing difference, not evidence that the workspace build is broken or a reason to regenerate locks without macOS resolution. Do not upgrade or synchronize locks blindly.

Project configuration declares Swift 5.0 for the app; hosted tests Swift 6.0 with complete strict-concurrency checking. MainActor default isolation is present in relevant app/watch settings. Minimum iOS 17 / watchOS 10.6 retained. Actual compiler warning inventory requires Xcode; no global language-mode changes. Full per-file imports, exact resource bundle ownership, membership audit and warnings are still outstanding.

## 034 — tab selection decision

The pinned PTools public `PTTabBarSelectionAnimationConfiguration` defaults to automatic style, system-like media crossfade, and interactive dragging only on iOS 26+. It exposes water, viscous, minimal and performance presets. The pinned drag-media guide specifies Reduce Motion fallback, committed-vs-preview selection separation and no per-frame view allocation. CrazyDashboard presently configures glass appearance and cached navigation controllers, not a fluid preset. Preserve that behavior; do not force water/viscous, change OS default dragging, or introduce a new riding-time toggle. Parking-only evaluation requires device UI/interaction tests. No new experimental feature enabled.

## 109 / 110 — generic PTools backflow proposal

The following are proposals/reuse decisions, not changes to PTools. All test inputs are synthetic generic values; no vehicle protocol, keys, diagnostic data, location history, real reports or proprietary fixtures are included.

| Generic candidate | Pinned API evidence / decision | Isolated acceptance |
|---|---|---|
| Stable-ID asynchronous list | `PTCollectionModelStore` already separates stable diffable identity from mutable content. `PTLoadGenerationCoordinator` already supports begin, replaceTask, isCurrent and invalidate with cancellation. Do not create another list store or generation engine. Propose an integration recipe for item ID + resource version and exactly-once cleanup, including bounded keyed workers. | reorder/delete/rebind while task suspended; cancelled old completion cannot remove newer request; actual in-flight work stays bounded |
| Shared consumer lease | App's owner-ID and last-owner stop behavior suggests a generic owner lease contract. Existing generation coordinator handles a single latest operation, not a demonstrated multi-owner contract. Investigate existing shared-service APIs before any upstream implementation; proposal is conditional, not proof of an upstream gap. | duplicate acquire/release, multiple owners, final owner stops service, stale release after reacquire |
| Revision-gated persistence status | Propose an optional pure revision-result gate for UI status, not a new persistence backend. Preserve app-specific atomic commits, cloud reconciliation and tombstones in the app. Check PToolsStorage API overlap before implementation. | old failure after new success, old success after new failure, explicit delete invalidates retry |
| Low-overhead display scheduling | PToolsCore already exposes injectable clocks, PTDeadline and PTSharedTimeScheduler (fixed-delay/fixed-period skipping missed slots); PToolsObservability already provides bounded recorder, redaction and local OSLog sink. Reuse before proposing an optional latest-value presentation adapter. No raw-stream throttle, no upload. | burst input, immediate critical-state delivery, deterministic fake-clock tests, bounded queue |
| Read-only local HTTP | PToolsHTTPServer already has incremental parser, bounded headers/body, maxConnections, idleTimeout and handlerTimeout. Its configuration also declares headerTimeout; the reviewed server implementation has no reference to this field, so specifically verify absolute header-deadline enforcement before proposing an upstream fix or replacing the app listener. Do not reproduce parser/server. | fragmented benign headers, slow partial header bounded by absolute deadline, connection limit, cancel/stop, loopback or synthetic LAN fixture, no credentials or real data |

Pinned evidence:
- [PTCollectionModelStore](https://github.com/crazypoo/PTools/blob/bb0fdadbfe61a9daa467e9703c235b665685e908/PooToolsSource/Base/PTCollectionModelStore.swift)
- [PTLoadGenerationCoordinator](https://github.com/crazypoo/PTools/blob/bb0fdadbfe61a9daa467e9703c235b665685e908/PooToolsSource/PToolsCore/PTLoadGenerationCoordinator.swift)
- [PTTimeScheduler](https://github.com/crazypoo/PTools/blob/bb0fdadbfe61a9daa467e9703c235b665685e908/PooToolsSource/PToolsCore/PTTimeScheduler.swift)
- [PTObservability](https://github.com/crazypoo/PTools/blob/bb0fdadbfe61a9daa467e9703c235b665685e908/PooToolsSource/PToolsObservability/PTObservability.swift)
- [PTHTTPParser](https://github.com/crazypoo/PTools/blob/bb0fdadbfe61a9daa467e9703c235b665685e908/PooToolsSource/PToolsHTTPServer/PTHTTPParser.swift)
- [PTHTTPServer](https://github.com/crazypoo/PTools/blob/bb0fdadbfe61a9daa467e9703c235b665685e908/PooToolsSource/PToolsHTTPServer/PTHTTPServer.swift)
- [PTHTTPTypes](https://github.com/crazypoo/PTools/blob/bb0fdadbfe61a9daa467e9703c235b665685e908/PooToolsSource/PToolsHTTPServer/PTHTTPTypes.swift)
- [TabBar selection configuration](https://github.com/crazypoo/PTools/blob/bb0fdadbfe61a9daa467e9703c235b665685e908/PooToolsSource/Base/PTTabBarSelectionCoordinator.swift)

Scope: candidate list and isolated proposal document delivered (109/110); not upstream implementation, complete API audit, or HTTP transport equivalence proof. 099 remains pending. 


## AZ — current direct product and lock inventory (source-only)

Project inspection at `71b88f58b916421e95be3f0ae637a36de8f6de1e`: PTSpeed declares QWeatherSDK and CrazyDashboardPToolsCompatibility plus ptools, PToolsLogging, PToolsStorageCore, PToolsRouteCore, PToolsNotifications, PToolsConnectivity, PToolsTheme, PToolsConfiguration, PToolsConstraintLayout, PToolsContentState, PToolsObservabilityCore and PToolsDate. Existing compatibility Exports.swift has 41 re-export declarations, including the product/module spelling distinction PooToolsNetwork / PooToolsNetWork. Preserve every export until protected callers and resources are resolved and compiled. Tests, Watch and Widget products are not changed by AZ. Source/import membership audit and resolution are still incomplete.

Workspace lock 29 identities; project lock 30 (extra swift-protobuf 1.37.0). Both retain the same PTools revision and QWeatherSDK 5.2.2. Pods: AMapFoundation 1.9.5, AMapLocation 2.12.2, AMapNavi 11.3.300, AMapSearch 9.8.1, Bugly 2.6.1, FlagKit 2.2, LookinServer 1.2.8. Lock inventory is not proof of third-party notice compliance. Pinned PToolsAcknowledgements is an optional UIKit renderer depending on AcknowledgementsCore, SnapKit, PooToolsSearch and ptools. No new product is added until complete third-party license/notice evidence and compatibility review; do not infer license terms from a package name. CD-MODERN-100 remains partial.

Project settings declare App/Widget/Watch marketing version 1.0.0 / Build 85, test build 69. Old product documents record a historical 2.0.8; this is not a change to build settings or evidence of a distributed version.


## BA — explicit module and strict codec adoption

At `55f83a14f67bf5f1eff285759401dabfecd13200`, PTSpeed directly declares 14 pinned PTools products (previous 12 plus PToolsModelCore and PooToolsMotion), in addition to the compatibility product and QWeatherSDK. Product/module evidence: upstream Package.swift at the fixed revision declares PooToolsMotion and PToolsModelCore as their corresponding targets; PTMotion is in Motion/PTMotion.swift, PTSceneContext is in Core/PTUtils+SceneConcurrency.swift; strict PTModelDecoder.decodeRaw uses Foundation for ordinary non-static Decodable types. The context engine uses PooToolsMotion, update presenter uses ptools, manifest codec uses PToolsModelCore. No changes to compatibility exports, other targets or lockfiles. This is a source declaration and targeted import migration, not a full inventory or successful package resolution. No new license claim or dependency version update.


## BB — exact project membership review

The freeze baseline project blob is `da2a7f63681b3da39e27dd64193a1ad23e9c9b0d`; reviewed current project is `433d8957ed5346b05fa047cb3679dc2919e1f69b`. Full source line comparison showed exactly 121 additions and zero removed/reordered baseline lines, all fixed PTools package/product declarations and PTSpeed framework/package product references (14 products). No PBXSourcesBuildPhase, synchronized group, membership exception, other target, signing or build-setting delta. The freeze gate allows only these exact blobs, independently checking HEAD/index/worktree. Future project changes require a new review, not a broad exception. Package resolution, full import inventory, compiler and resource behavior remain unverified. No project or dependency edit in BB.


## BC — compatibility declaration matching and inventory source

Source review at `849c415c35d438019bb785a886c247cf7c308863` mapped every PTools product named by the unchanged compatibility manifest against the actual upstream Package.swift at `bb0fdadbfe61a9daa467e9703c235b665685e908`. All 41 products exist, their target/module names match all 41 `@_exported import` declarations, and there are zero missing or unmatched entries. PooToolsNetwork / PooToolsNetWork is the explicit spelling distinction. Frozen blob equality and unchanged compatibility files are additional static evidence; not proof of symbol/link compatibility.

| Xcode native target | Direct SwiftPM declarations |
|---|---|
| PTSpeed | 14 pinned PTools products + QWeatherSDK + CrazyDashboardPToolsCompatibility |
| PTSpeedTests | CrazyDashboardPToolsCompatibility |
| PTSpeedUITests | None |
| xp400WidgetExtension | None (synchronized group xp400Widget) |
| xp400watch Watch App | None (synchronized group xp400watch Watch App) |

`Scripts/cd_modern_source_inventory.py` and synthetic parser fixture source added. It reports the committed-source lexical imports, conditional branches included, frozen versus ordinary paths, project product/resource declarations, lock blobs and pins. Run from a full checkout; do not infer compiler-resolved symbols or target membership from folder grouping. Actual inventory output, resource bundles, duplicate symbols, compiler diagnostics and dependency resolution are still delegated. No compatibility export may be removed while protected source needs it. Repository tree contains no explicit top-level/nested LICENSE/NOTICE/ACKNOWLEDGEMENTS-named file at this checkpoint; do not claim complete third-party license evidence or integrate an acknowledgements renderer without verified license material.


## BD — receipt OCR compatibility and upstream feedback candidate

At pinned PTools `bb0fdadbfe61a9daa467e9703c235b665685e908`, `PooToolsSource/Vision/PTVision.swift` logs recognized text and has early exits/failure paths without resultBlock completion (the async wrapper depends on that callback). The CrazyDashboard ordinary receipt editor therefore retains native Vision parameters but uses a local serialized actor with throwing result and no text logging. Preserve existing PTools photo picker and PTSheetViewController with an explicit owning presenter. Proposed generic PTools follow-up only: exactly-once typed terminal result including cancellation/error, opt-in redacted diagnostics without recognized document text, explicit scene presenter for picker. No PTools source changes, no receipt data or vehicle information in proposal. This is source-based evidence, not an upstream issue fix or a device test.
