# CD-MODERN implementation checkpoint

Base `fa1eeda54ffbb5748cc1b9eb20817e6591b5d219`. Scope: first code batch, not a build or field-verified release.
- 001–003 partial: baseline manifest and static gate added; full dependency graph and negative gate tests pending.
- 011–014: duplicate cancellation ordering, generation, bounded artwork input and bounded retries implemented; added XCTest coverage for duplicate and disable/switch. Performance measurement pending.
- 015–018: stable PTools PTRows identity, bound report snapshots, delete by ID and vehicle, GPX presentation guard, snapshot completion by report identity. Cancellation/pressure and UI regression pending.
- 019: latest revision guards for persistence completion and failure. Fault-injection regression pending.
- 028: delayed status bar update uses weak capture and generation. Other lifecycle tasks pending.
- No changes to BLE/OBD, vehicle command logic, package graph, original protocol tests, or Xcode target membership. All other tasks remain open unless later recorded with evidence.
- Xcode/UIKit XCTest and real device validation not available in the editing environment.

## Second code batch

- 021–023: bounded fragmented header receive; 8 active connections, 5-second absolute deadline, EOF/oversize rejection, cancel on stop, listener generation; existing token/GET/Wi-Fi policy preserved. Added pure header tests; actual NWListener testing pending.
- 024–026: corrected earlier diagnosis: existing Context/Theme engines already had reference counting. Added idempotent owner identity for Dashboard, Twin and Pit Wall, and owner-ledger tests; runtime overlap/scene tests pending.
- 030: active iPhone scene ID set; remove owner on resign/disconnect; CarPlay not included.
- 041: multi-consumer ride stats; existing legacy callback retained; only presentation dispatch changed, no sampling or transport changes.

## Third code batch

- Follow-up: nil artwork after weak UIImage release does not bypass fallback; GPX export checks reused cell identity.
- 046/047: repeated animated speed value does not restart pointer animation; begin-from-current-state and Reduce Motion; avoid identical corner-radius writes. No resolver/input changes.
- 054: route thumbnails now use the actual PTools PTImageDownsampler API (512px), worker cancellation, bounded 48-image/12 MiB cache and request invalidation on nil model. UIKit/asset visual tests pending.
- 071: weather request generation protects against stale Apple/QWeather results, cached effects deduplicated per scene, existing 30min/10km/5 retries and SDKs retained. WeatherKit/AMap real lifecycle pending.
- 081/082/084: identical widget updates within 2 seconds suppressed; serialized latest-pending cloud writes; Watch and App Group immediate, connection/parking/language changes preserved; no new cloud scope. Added semantic comparison test.
- Freeze script checks staged and unstaged separately.
