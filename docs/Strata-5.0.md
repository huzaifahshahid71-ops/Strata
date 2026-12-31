# Strata 5.0

Strata now stands on its own: it signs in, refreshes and updates itself. SideStore is no longer inside.

## Install or update

1. Download `Strata-5.0.ipa` and install it with the tool you already use, such as SideStore or iloader. It needs signing with your own Apple ID.
2. **Already have Strata? Install it as an update** with the same Apple ID, and choose **Keep All Extensions**. Don't delete the old one: your apps and data are inside it. Back up anything important first.
3. If the installation seems stuck, go to the Home Screen and wait about 30 seconds.
4. Open Strata and follow the setup: sign in, pair, and connect the LocalDevVPN app once. It's no longer in the App Store: without it, use 5.0.1 or later with WireGuard.

- **Home Screen apps that Strata's built-in SideStore refreshed** aren't taken over. Install them again in Settings → Home Screen Apps, or they expire.
- **iOS 26 and earlier:** Strata can't pair by itself there. Make a pairing file on a computer and import it in Settings → Pairing File.

## New

- **Signing in without SideStore or anisette servers.** Your Apple account is at the top of Settings. The password is never stored.
- **Automatic refresh**, on Wi-Fi and mobile data, with reminders before Strata expires. Settings → Refresh has a one-time checklist and a guide for a daily Shortcut.
- **Update Strata from the iPhone** (Settings → Update Strata), and **install apps on the Home Screen** (Settings → Home Screen Apps).
- **Pairing on the iPhone** with iOS 27, or import a pairing file.
- **Screen Time:** day, week, month and year charts, a page for every app and a full history. It stays on your device.
- **Three new interfaces:** Cover Flow, Wheel and Theater.
- **New widgets:** Refresh (time left), Storage, Memory, Strata Status, Screen Time, Recently Played, Favorites, Surprise Me and Streak.
- **External displays, experimental** (iOS 27): Strata and your apps are drawn at the display's own resolution, up to 4K on a cable and lighter over AirPlay. The phone's screen turns black meanwhile and is a touchpad for the landscape interfaces.
- **Game artwork from SteamGridDB**, with your own free key.
- **iPad:** a roomier Home Screen with evenly sized widgets, a floating Dock and windows that snap to halves.
- **Add-ons** (Settings → Addons), and uninstalling and installing apps right from the Home Screen.

## Fixed since the test builds

- Signing in failed with "Apple ID or password is wrong" even when they were right.
- Apple's verification code often didn't arrive. Strata now asks for it in every case, and can send it as a text message.
- Refresh stopped with error 8220 (no devices) on accounts that didn't know the iPhone yet.
- The Shortcut only refreshed on mobile data.
- Extra Home pages after opening a second Strata (#11).
- Apps with a data folder of their own stopped opening after Strata was installed again (#9).
- Deleted apps kept taking up space; Storage now shows them and deletes them for good (#7).

## Known limits

- Free Apple IDs: a signature lasts 7 days, 10 new app registrations in 7 days, and 3 sideloaded apps at a time. Apps inside Strata don't count.
- If the signature expires or its certificate is revoked, Strata doesn't open. Install it again over the old one with the same Apple ID.
- Updating from 4.0 has been checked for matching app, extension and data group IDs, but not tried on many devices.
- **External displays are experimental.** AirPlay can be laggy. Apps opened beside Strata get less memory (about 6 GB instead of 8 GB on an iPhone with 12 GB); Settings → External Display → With Full Memory opens them as full apps, but is newer and less tested.
- Heavy games can be slow in 4K. Settings → External Display → Resolution → Full HD helps.
- Frame generation and extra memory are experimental and don't work with every app or account.

## Credits and source

Built on [LiveContainer](https://github.com/LiveContainer/LiveContainer). Counting screen time and the touchpad for external displays are adapted from [Omni](https://github.com/HKL95/Omni) by HKL95, a fork of Strata. See `THIRD_PARTY_NOTICES.md` for everything else. The complete source, checksums and verification data are attached.
