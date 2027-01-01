# Strata 5.0.3

Fixes signing in: "Apple didn't accept this sign-in. Check that the Apple ID is written correctly…"

## What was wrong

To sign in, Strata presents itself to Apple as a computer, and every Strata used the same serial number for it. Around 1 January 2027 Apple started refusing that number, so signing in failed for everyone. It wasn't your password or your account.

Now every Strata makes its own computer with its own serial number. If Apple refuses one, Strata makes another, once, before it tries a server.

## Install or update

**Signed in and everything works?** Use Settings → Update Strata. You stay signed in.

**Can't sign in?** Updating inside Strata needs a sign-in, so do one of these:

- **Install 5.0.3 over your Strata** with [iloader](https://github.com/nab138/iloader) 2.4.9 or later. Use the same Apple ID and choose **Keep All Extensions**. Don't delete the old Strata: your apps and data are inside it.
- **Or, in 5.0.1 and 5.0.2, change the number yourself:** Settings → Apple Account & Signing → Sign-in data. Write `C020` and 8 random capital letters and digits as the serial number, save, and sign in. Make up your own; don't copy someone else's.

Tried many times already? Wait an hour first. Too many attempts can get an Apple ID locked.

## Good to know

- Tested against Apple with a made-up account: the old number is refused, new ones are accepted, both on the device and through servers. A complete sign-in with a real Apple ID hadn't been tested when this was published.
- Apple can change what it accepts again at any time.
- Everything else is as in [5.0.2](https://github.com/huzaifahshahid71-ops/Strata/releases/tag/v5.0.2), including its known limits.

The complete source, checksums and verification data are attached.
