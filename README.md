# Strata 5.1

A customizable launcher for iPhone and iPad, built on [LiveContainer](https://github.com/LiveContainer/LiveContainer). It runs the apps and games you add inside one app, with nine interfaces, and it signs and refreshes itself.

<p align="center"><img src="Resources/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png" width="160" alt="Strata icon"></p>

## Interfaces

iOS Home, Cinematic, Big Picture, Switchboard, Shelf, Arcade, Cover Flow, Wheel and Theater. All of them work with touch, and the landscape ones with controllers. Categories, artwork and hidden apps are shared between them.

## What's new in 5.1

- Settings → Sideload & Refresh: your apps with their days left, a refresh for each, and installing, all on one page.
- External displays: full apps with all of Strata's memory, the display's exact pixels, and a render scale from 100% to 20%.
- Your own picture in Settings.

More in [docs/Strata-5.1.md](docs/Strata-5.1.md).

## What's new in 5.0.3

- Fixes "Apple didn't accept this sign-in". Every Strata now signs in as its own computer.

Can't sign in with an older version? See [docs/Strata-5.0.3.md](docs/Strata-5.0.3.md).

## What's new in 5.0.2

- Strata can turn WireGuard on by itself, and so can the daily refresh.
- With WireGuard, a refresh that starts on mobile data finishes when you join Wi-Fi.
- The setup guide fits iOS 27.

More in [docs/Strata-5.0.2.md](docs/Strata-5.0.2.md).

## What's new in 5.0.1

- Works with the free WireGuard app, because LocalDevVPN is no longer in the App Store. If you have LocalDevVPN, keep using it.
- Settings for sign-in data (anisette), including your own server.

More in [docs/Strata-5.0.1.md](docs/Strata-5.0.1.md).

## What's new in 5.0

- Signs in, refreshes and updates itself on the iPhone. SideStore and anisette servers are no longer needed.
- Screen Time with a full history, nine new widgets, and three new interfaces: Cover Flow, Wheel and Theater.
- Installs apps on the Home Screen, pairs on the iPhone (iOS 27) or with a pairing file you import.
- A roomier Home Screen on iPad.
- **Experimental:** external displays, see below.

The full list, fixes and known limits are in [docs/Strata-5.0.md](docs/Strata-5.0.md).

## External displays (experimental)

On iOS 27, Strata and the apps you open can fill a display connected by cable or AirPlay in the display's own shape. This is still being worked on:

- If AirPlay is laggy, lower Settings → External Display → Render scale, for example to 50%.
- Apps open as full apps, with all the memory iOS gives Strata. **Beside Strata** in the same settings switches faster between apps, but gives them less.
- Some games can be cut off on a display. Mirroring shows them whole.
- To go back to plain mirroring, turn it off in Settings → External Display.

## Install

Get **Strata-5.1.ipa** from [Releases](https://github.com/huzaifahshahid71-ops/Strata/releases/latest). It needs signing with your own Apple ID, for example with [iloader](https://github.com/nab138/iloader) or SideStore.

If you already have Strata, install it **as an update** with the same Apple ID and choose **Keep All Extensions**. Don't delete the old one: your apps and data are inside it.

Then open Strata and follow the setup:

1. Sign in with your Apple ID.
2. Pair.
3. Set up the VPN. **Already have LocalDevVPN? Keep using it.** Otherwise get the free [WireGuard](https://apps.apple.com/app/wireguard/id1441195209) app; Strata adds its own tunnel to it. WireGuard finishes a refresh on Wi-Fi only, LocalDevVPN on mobile data too.

A free Apple ID signs for 7 days at a time; Strata refreshes itself before that. On iOS 26 and earlier, make a pairing file on a computer and import it in Settings → Pairing File.

## Build from source

```sh
git clone --recurse-submodules https://github.com/huzaifahshahid71-ops/Strata.git
cd Strata
sh .github/prepare_dependencies.sh
python3 Scripts/fetch-bundled-dependencies.py
xcodebuild -project LiveContainer.xcodeproj -scheme LiveContainer \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

The target is still named LiveContainer. A build of your own is not byte-identical to the released IPA.

## Credits and permissions

See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), the retained [LiveContainer license](LICENSE) and the notices of each dependency.
