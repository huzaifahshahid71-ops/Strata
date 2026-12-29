# Strata 5.0

A customizable launcher for iPhone and iPad, built on [LiveContainer](https://github.com/LiveContainer/LiveContainer). It runs the apps and games you add inside one app, with nine interfaces, and it signs and refreshes itself.

<p align="center"><img src="Resources/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png" width="160" alt="Strata icon"></p>

## Interfaces

iOS Home, Cinematic, Big Picture, Switchboard, Shelf, Arcade, Cover Flow, Wheel and Theater. All of them work with touch, and the landscape ones with controllers. Categories, artwork and hidden apps are shared between them.

## What's new in 5.0

- Signs in, refreshes and updates itself on the iPhone. SideStore and anisette servers are no longer needed.
- Screen Time with a full history, nine new widgets, and three new interfaces: Cover Flow, Wheel and Theater.
- Installs apps on the Home Screen, pairs on the iPhone (iOS 27) or with a pairing file you import.
- A roomier Home Screen on iPad.
- **Experimental:** external displays, see below.

The full list, fixes and known limits are in [docs/Strata-5.0.md](docs/Strata-5.0.md).

## External displays (experimental)

On iOS 27, Strata and the apps you open can fill a display connected by cable or AirPlay in the display's own shape. This is still being worked on:

- AirPlay can be laggy. A cable, or Settings → External Display → Resolution → Full HD, may help.
- Apps opened beside Strata get less memory than usual (about 6 GB instead of 8 GB on an iPhone with 12 GB). **With Full Memory** in the same settings opens them as full apps, but is newer and less tested.
- To go back to plain mirroring, turn it off in Settings → External Display.

## Install

Get **Strata-5.0.ipa** from [Releases](https://github.com/huzaifahshahid71-ops/Strata/releases/latest). It needs signing with your own Apple ID, for example with [iloader](https://github.com/nab138/iloader) or SideStore.

If you already have Strata, install it **as an update** with the same Apple ID and choose **Keep All Extensions**. Don't delete the old one: your apps and data are inside it.

Then open Strata and follow the setup: sign in, pair, and connect [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044) once. A free Apple ID signs for 7 days at a time; Strata refreshes itself before that. On iOS 26 and earlier, make a pairing file on a computer and import it in Settings → Pairing File.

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
