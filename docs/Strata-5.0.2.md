# Strata 5.0.2

WireGuard now works much more like LocalDevVPN: Strata can turn it on, and the daily refresh can too.

## Install or update

1. Get `Strata-5.0.2.ipa`. From 5.0 or 5.0.1, use Settings → Update Strata. Otherwise install it with SideStore or iloader; it needs signing with your own Apple ID.
2. **Already have Strata? Install it as an update** with the same Apple ID, and choose **Keep All Extensions**. Don't delete the old one: your apps and data are inside it.
3. New here? Open Strata and follow the setup: sign in, pair, and set up the VPN.

## New

- **Strata turns WireGuard on.** Make a Shortcut with one action, as shown in Settings → Refresh → VPN, step 4. Refreshing then connects WireGuard by itself.
- **Auto refresh turns WireGuard on and off.** The steps are in Settings → Refresh → Add the daily automation. Already made that Shortcut in 5.0.1? Add the new Set VPN steps, or just leave WireGuard on.
- **Refreshes that start on mobile data finish on Wi-Fi.** With WireGuard, Strata gets the refresh ready and finishes it when you join any Wi-Fi, if you add the Wi-Fi automation from the guide.
- **The guide fits iOS 27**, where automations are part of a Shortcut.

LocalDevVPN works as before. If you have it, there's no reason to change.

## Good to know

- **WireGuard still can't finish a refresh on mobile data alone.** iOS only accepts one while mobile data is off for a moment, and the WireGuard app pauses then. LocalDevVPN keeps going, so it also refreshes on mobile data.
- Tried on an iPhone with WireGuard: refreshing, turning it on from Strata, and the automation on Wi-Fi. Not tried yet: a refresh that starts on mobile data and finishes on Wi-Fi, the automation while the iPhone is locked, and JIT, updating and installing apps over WireGuard.
- Everything else is as in [5.0.1](https://github.com/huzaifahshahid71-ops/Strata/releases/tag/v5.0.1) and [5.0](https://github.com/huzaifahshahid71-ops/Strata/releases/tag/v5.0.0), including their known limits. External displays are still experimental.

The complete source, checksums and verification data are attached.
