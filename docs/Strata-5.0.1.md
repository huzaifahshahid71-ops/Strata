# Strata 5.0.1

LocalDevVPN is no longer in the App Store, so new users of 5.0 couldn't refresh. Strata now also works with the free WireGuard app.

## Install or update

1. Get `Strata-5.0.1.ipa`. From 5.0, use Settings → Update Strata. Otherwise install it with SideStore or iloader; it needs signing with your own Apple ID.
2. **Already have Strata? Install it as an update** with the same Apple ID, and choose **Keep All Extensions**. Don't delete the old one: your apps and data are inside it.
3. New here? Open Strata and follow the setup: sign in, pair, and set up the VPN.

## New

- **WireGuard.** Settings → Refresh → Set up the VPN shows three steps: get [WireGuard](https://apps.apple.com/app/wireguard/id1441195209), add Strata's tunnel, and turn it on. There is no file to download; Strata makes the tunnel on your device with its own keys. It can stay on: only Strata's own connection goes through it, not your internet.
- **You already have LocalDevVPN? Keep it.** Nothing changes for you.
- **Settings for sign-in data (anisette)**, for when signing in fails: Settings → Apple Account & Signing → Sign-in data. Choose this iPhone or a server, enter your own server, check which servers answer, change the computer Strata registers as, or make a new identity. The defaults are the same as in 5.0.

## Good to know

- **Refreshing through WireGuard needs Wi-Fi.** On mobile data Strata prepares the refresh and finishes it on the next Wi-Fi. LocalDevVPN also refreshes on mobile data.
- Refreshing through WireGuard was tried on an iPhone. JIT, updating and installing apps use the same tunnel, but haven't been tried over WireGuard on a device yet. Neither has signing in with changed sign-in data.
- Deleted Strata and installed it again? Remove the old tunnel in WireGuard and add the new one.
- Everything else is as in [5.0](https://github.com/huzaifahshahid71-ops/Strata/releases/tag/v5.0.0), including its known limits. External displays are still experimental.

## Credits

The idea of a WireGuard endpoint inside the app comes from SideStore's [em_proxy](https://github.com/SideStore/em_proxy); Strata has its own implementation. See `THIRD_PARTY_NOTICES.md` for everything else. The complete source, checksums and verification data are attached.
