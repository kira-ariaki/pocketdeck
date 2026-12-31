# PocketDeck on the AYN Thor

For macOS 27.3 on the Thor. PocketDeck covers the bottom screen and gives the device a keyboard and a trackpad.

## Package

`thor/pack.sh` writes `thor/build/pack`:

| Directory | Goes to |
|---|---|
| `PocketDeck/` (Host app, shell app, `health.sh`) | `/Library/PocketDeck` |
| `LaunchAgents/` (two plists) | `/Library/LaunchAgents` |

The Thor port adds these files to its boot package. Do not add the apps to the trust cache: macOS never asks for permissions for a platform binary. The package contains no key, token or pairing data. The Host makes them at first start in `~/Library/Application Support/PocketDeck` (0700).

## Start

Both LaunchAgents start in the login session (`Aqua`). launchd restarts a process that crashes or exits with an error, at most every 10 s. A normal quit from the menu stays quit until the next login. The order does not matter: the shell asks the Host for a credential every 2 s until it gets one. The Host retries a busy port every 2 s.

The Host listens on 127.0.0.1:8470 only (`PD_LAN=0`). That variable is applied at every start, so switching LAN access on in the menu lasts until the next start.

After each connection and each display change the shell tells the Host to keep the pointer off the display it covers (`pointer.exclude`).

## Clock

The Thor has no real-time clock. With `PD_NO_RTC=1` the root certificate is valid from 1970 to 2049, whatever the clock says at first start. The server certificate covers 397 days, one of them before the issue time. The Host compares it with the clock every 2 s and reissues it when the clock has left its validity or fewer than 30 days remain. The root certificate and its fingerprint stay the same, so paired phones stay paired, and open connections stay open. Tokens have no expiry date. Timeouts use the monotonic clock.

A root certificate valid for longer than 10 years is only made with `PD_NO_RTC=1`. iPhone acceptance of such a root has not been tested; it matters only if LAN access is switched on.

## Accessibility

Grant it to `/Library/PocketDeck/PocketDeck.app` only. PocketDeckThor needs no grant. Typing does not work before the grant.

1. The bottom screen shows "Accessibility is not allowed on the Mac". Tap **Grant**, then **Grant Access**. System Settings › Privacy & Security › Accessibility opens on the top screen.
2. Switch PocketDeck on with the top touch screen. If it is not in the list, add it with + and the path above.
3. If macOS asks for the account password and no keyboard is connected, copy the password from a text file and choose Edit › Paste in the menu bar.
4. The Host notices the grant within 2 s and the warning goes away.

The grant is tied to the signing certificate. If the switch is on but typing does not work, remove the entry with − and add it again. Erasing Data removes the grant.

## Health check

As root over ssh:

```
sh /Library/PocketDeck/health.sh
```

It prints both processes, whether the shell is connected, accessibility, the display and frame of the panel, all displays, and the last error of each log. Exit code 0 means everything is fine; otherwise the `result:` line lists the problems. Quoted names and long random strings are removed from log lines. Logs: `pocketdeck.log` and `thor.log` in the data directory.

The panel state comes from the shell. It shows that the window is on that display with that frame, not that the picture is visible.

## Requirements

Both binaries are arm64, which runs as is on an arm64e system. Minimum system: Host 14.0 (certificates need 15), shell 26.0. They link only `/usr/lib` and public frameworks:

- both: AppKit, Foundation, CoreFoundation, CoreGraphics, ColorSync, CryptoKit, Security, libobjc, libSystem and the system Swift libraries
- Host: also ApplicationServices, CoreImage, ImageIO, IOKit, IOSurface, Network, SystemConfiguration
- shell: also SwiftUI, QuartzCore, Symbols

| Item | On the Thor |
|---|---|
| `/usr/bin/openssl` | The Host runs it to make certificates and does not start without it. `health.sh` reports it when missing. |
| `/usr/bin/plutil`, `sudo`, `launchctl` | Used by `health.sh` only. |
| `Mission Control.app`, `Apps.app` | Run or opened by path. If they are missing, only those two buttons fail. |
| DFRFoundation (private) | Loaded with `dlopen` for the Touch Bar strip. The full keyboard that uses it is not shown on the bottom screen (page width 546, it needs 640). |
| `CGWindowListCreateImage` | Looked up at run time for screenshots in tests only. |
| Display | 1x, 1240×1080, 60 Hz. |
| Touch | Direct touch screen. |
| Keychain, iCloud, microphone, screen recording | Not used. |
