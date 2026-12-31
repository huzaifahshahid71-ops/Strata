# Third-party notices

- LiveContainer: https://github.com/LiveContainer/LiveContainer — AGPL-3.0; source base bdc07ed9d0fce19f79db78a4a1015d67d4312597. The upstream license is retained; the source base is identified above.
- SideStore: https://github.com/SideStore/SideStore — see its upstream license and source. The combined release preserves the original bundled SideStore executable and extensions.
- StikJIT: https://github.com/StikDebug/StikJIT — MPL-2.0; vendored from 32287268fa5824f9edce4cb359f5833ce0cf7b00. License and integration documentation are in Vendor/StikJIT. Modified Swift sources are in ShareExtension/StikJIT.
- idevice: the FFI static library and headers are distributed by the pinned StikJIT upstream; source project https://github.com/jkcoxson/idevice. Retain its upstream license and dependency notices when rebuilding or redistributing.
- LiveExec32: https://github.com/LiveContainer/LiveExec32 — Apache-2.0; c94c040018bab39aaceee71786c5b452f3e9f5b6. Bundled IPA provenance and license are under Resources/BundledRuntime. Corresponding source archive accompanies the release.
- fishhook, litehook and OpenSSL: retained Git submodules; their own licenses apply.
- Console navigation audio is synthesized locally; no PlayStation or Steam sound recordings are included.
- Strata icon: adapted from artwork provided by the project owner. Apple Music artwork remains copyright Apple Inc.

No claim of endorsement or ownership of upstream trademarks is made. See each component's source for its complete dependency notices.

StosSign (https://github.com/stossy11/StosSign), f8075577623707bd7899a884f31f2c4674af18d4, supplies Apple authentication/capability APIs. Vendor/StosSign/UPSTREAM.txt describes local privacy/cancellation patches. The Strata maintainer confirmed on 2026-10-29 that developer permission for redistribution had been obtained. Upstream has no standalone license file at this commit; no general upstream license or blanket reuse grant is asserted here. Original authorship notices are retained. Dependency licenses are collected under Vendor/DependencyNotices and versions in Xcode Package.resolved. GetMoreRam was inspected as a reference; its app code was not copied.


## MetalFG (experimental guest frame generation)

Upstream: https://github.com/dnullptr/MetalFG
Pinned revision: c6e5f49cb4eb1a466eca1c66e3bf200ebbdab9e9. MIT license, retained at Vendor/MetalFG/LICENSE. Strata adapts the warper and touch tracker; it does not load upstream jailbreak injection, synchronizer or UI. Port changes are documented in Vendor/MetalFG/UPSTREAM.txt and FrameGeneration/.

## ryC0

The App Switcher deck layout and gesture model in `LiveContainer/StrataGuestControls.m` are adapted from ryC0 (`LiveContainerSwiftUI/Home/Screen/AppSwitcherView.swift`), https://github.com/Sami-Wali/ryC0, licensed under the GNU Affero General Public License v3.0, the same licence as Strata.

## Omni

Counting screen time (`StrataPlaytime.swift`, `StrataPlaytimeLog.swift`, the ideas for some widgets in `StrataWidgets.swift` and the counter in `LiveContainer/StrataGuestControls.m`) and the touchpad and display mode for external displays (in `StrataPhoneCover.m`) are adapted from Omni by HKL95, https://github.com/HKL95/Omni, itself based on Strata, licensed under the GNU Affero General Public License v3.0, the same licence as Strata.

## isideload

The requests for Apple's verification code by text message follow [isideload](https://github.com/nab138/isideload) by nab138 (MIT License).
- em_proxy: https://github.com/SideStore/em_proxy (AGPL-3.0) had the idea of a WireGuard endpoint inside the app that returns packets with swapped addresses. ShareExtension/StrataLoopback.swift is a separate implementation and contains no em_proxy code.
- WireGuard is a registered trademark of Jason A. Donenfeld. Strata is not affiliated with it.
