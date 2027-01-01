# Strata 5.1

One page for sideloading and refreshing, and external displays the way they should be: full apps, the display's own pixels, and a render scale.

## Install or update

1. From 5.0 or later, use Settings → Update Strata with `Strata-5.1.ipa`. Otherwise install it with [iloader](https://github.com/nab138/iloader) 2.4.9 or later, or SideStore; it needs signing with your own Apple ID.
2. **Already have Strata? Install it as an update** with the same Apple ID, and choose **Keep All Extensions**. Don't delete the old one: your apps and data are inside it.
3. New here? Open Strata and follow the setup: sign in, pair, and set up the VPN.

## Sideload & Refresh

- **Settings → Sideload & Refresh** lists Strata and the apps it put on your Home Screen, with their icons and the days left. Tap the days to refresh one app, or use Refresh All.
- `+` installs an app from an .ipa, or updates Strata.
- Automatic refresh and its setup are on the same page. It replaces Update Strata, Home Screen Apps and Refresh.

## External displays (iOS 27, still experimental)

- **Apps open as full apps** instead of beside Strata, so they get all the memory iOS gives Strata. Apps that use Built-in JIT still open beside it.
- **The display's exact pixels**, also on displays that aren't 16:9.
- **Render scale** from 100% to 20%, in Settings → External Display. Lower is faster and less sharp; the picture always fills the display. Try 50% if AirPlay is laggy.

## Also new

- **Your own picture** next to your account in Settings. Tap it and choose one from Photos or Files. It stays on your device.
- **Signing in** copes better with slow codes, incomplete codes, and spaces around the Apple ID. If it fails, the message ends with Apple's number, such as [-20970]; include it when you report a problem.

## Good to know

- **Some games can be cut off on a display.** One Unreal Engine game shows only its left part over AirPlay, though it's complete on the iPhone. This isn't fixed yet. Until then, turn off Settings → External Display → Use the whole display for such a game, to mirror it.
- While an app is on a display, Strata writes the sizes it uses to `External Display.txt` in its own folder. It stays on your device; attach it if you report a display problem.
- Tried on an iPhone: apps on an AirPlay display, and the Sideload & Refresh page. Not confirmed yet: how much memory full apps get, a display connected by cable, a completely new sign-in with this version, and updating from 4.0.
- Everything else is as in [5.0.3](https://github.com/huzaifahshahid71-ops/Strata/releases/tag/v5.0.3) and [5.0.2](https://github.com/huzaifahshahid71-ops/Strata/releases/tag/v5.0.2), including their known limits.

The complete source, checksums and verification data are attached.
