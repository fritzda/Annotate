# Repositories and build baseline

Inspected December 11, 2026. The product workspace started empty. The supplied fork and both upstream repositories were cloned separately. All three default branches were named `main`. Builds ran in the independent upstream checkouts.

| Checkout | Inspected commit | Relationship and recent history |
| --- | --- | --- |
| fritzda/Annotate | `02108099591bd70ca12f440e7fa54b6c2eda90c8` | Same commit as upstream on the inspection date. This fork is the proposed product host. [Fork at inspection](https://github.com/fritzda/Annotate/tree/02108099591bd70ca12f440e7fa54b6c2eda90c8) |
| epilande/Annotate | `02108099591bd70ca12f440e7fa54b6c2eda90c8` | December 6 release preparation for 1.9.0 followed work on App Intents, launch coordination, quick-picker slots and shape aliases. The actual tree includes the document split described as planned in parts of the contributor notes. [History at inspection](https://github.com/epilande/Annotate/commits/02108099591bd70ca12f440e7fa54b6c2eda90c8/) |
| gmemo/ipad-overlay | `3f2c0eff7fc3ed1cc58ff554774039f8740646ae` | October 6 commit introduced both native projects and changed the protocol. The previous April commits describe the browser/Electron lineage. Native behavior was inspected separately. [History at inspection](https://github.com/gmemo/ipad-overlay/commits/3f2c0eff7fc3ed1cc58ff554774039f8740646ae/) |

## Commands and observations

Host was an Apple M4 with 24 GB of memory, macOS 26.7.3 (25G342), Xcode 27.2 (27B52), SDKs 27.2 and Apple Swift 6.4.2. These results establish buildability on this host. They do not certify runtime behavior on either minimum OS.

| Checkout and invocation from its root | Actual result |
| --- | --- |
| Annotate, `swift build` | Debug executable built, exit 0. Resolved KeyboardShortcuts 3.1.0, Sparkle 2.8.0 and SwiftLintPlugins 0.65.1. Initial sandboxed attempt could not write the Clang module cache. The successful rerun used the normal compiler environment. |
| Annotate, `swift test` | **1,320 XCTest tests passed, 0 failures**, about 101 s of test execution. The Swift Testing runner separately reported zero tests. Capture coverage uses stubs, and these results are for upstream behavior. |
| iPad Overlay, `xcodebuild -project mac-native/OverlayMac.xcodeproj -scheme OverlayMac -configuration Debug -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build` | **BUILD SUCCEEDED**, exit 0. Unsigned build, no server launched. |
| iPad Overlay, `xcodebuild -project ipad-app/IpadOverlay.xcodeproj -scheme IpadOverlay -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build` | **BUILD SUCCEEDED**, exit 0 with the project’s 18.0 floor. Generic device compilation, no deployment. Neither native scheme lists testables. |
| Same iPad command with `IPHONEOS_DEPLOYMENT_TARGET=17.0` | **BUILD FAILED**, exit 65. The diagnostic points to `Canvas/PencilCanvas.swift` including line 147, `PKToolPicker.init(toolItems:)`, and the 18-only item types. Proposed fix is an available-at-18 branch and a 17-compatible native picker/toolbar. A clean rebuild and a physical 17 test must follow. |

The Xcode runs used separate temporary `-derivedDataPath` directories. Initial sandbox attempts for the donor projects failed while loading Swift compiler macros. Repeating the same build targets with normal Xcode service access succeeded. The toolchain also reported a CoreSimulator version mismatch; no simulated Pencil or device evidence is claimed. The CI recipe for Annotate’s Xcode app bundle requires XcodeGen, which was absent from PATH; the verified Annotate build used its supported SwiftPM entry point. Device installation, signing, continuous capture, physical Pencil, multi-display behavior, third-party receiver visibility and latency remain open. [Annotate CI](https://github.com/epilande/Annotate/blob/02108099591bd70ca12f440e7fa54b6c2eda90c8/.github/workflows/ci.yml) · [iPad configuration](https://github.com/gmemo/ipad-overlay/blob/3f2c0eff7fc3ed1cc58ff554774039f8740646ae/ipad-app/project.yml) · [Mac configuration](https://github.com/gmemo/ipad-overlay/blob/3f2c0eff7fc3ed1cc58ff554774039f8740646ae/mac-native/project.yml)

## Issues and distribution inputs

The GitHub issue search returned 12 open upstream Annotate issues, zero open issue results for the fork and zero for iPad Overlay. The records most relevant to this plan are a window-sharing limitation, a user report about an idle overlay obscuring a system sheet, and confusion about build identity. Other open issues cover the toolbar, palette and fade behavior. Treat reported behavior as a test lead. [Window sharing #47](https://github.com/epilande/Annotate/issues/47) · [Idle overlay #168](https://github.com/epilande/Annotate/issues/168) · [Build identity #130](https://github.com/epilande/Annotate/issues/130)

Both root MIT licences were read. The fork retains Emmanuel Pilande’s original notice, and an exact copy of Guillermo Serrano’s donor notice accompanies this plan. The integration map records the licences of the native dependency pins, Sparkle’s bundled third-party notices, build tooling and asset provenance. The native donor uses Apple frameworks. Its separate web lockfile declares MIT for perfect-freehand 1.2.3, qrcode 1.5.4 and ws 8.20.0; those packages do not enter the native build. New security dependencies require a fresh binary and notice inventory at selection and packaging. [Annotate licence](../../LICENSE) · [iPad Overlay licence](../LICENCES/ipad-overlay.txt) · [Dependency inventory](../UPSTREAM_INTEGRATION.md)
