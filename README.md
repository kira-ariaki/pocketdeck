# PocketDeck

[![Tested on macOS 26 and 27](https://img.shields.io/badge/macOS-26%20%7C%2027-black?logo=apple)](#build)
[![Swift](https://img.shields.io/badge/Swift-F05138?logo=swift&logoColor=white)](#build)
[![Languages: English, Simplified Chinese](https://img.shields.io/badge/languages-English%20%7C%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-blue)](#languages)
[![License: BSD-2-Clause-Patent](https://img.shields.io/badge/license-BSD--2--Clause--Patent-green)](LICENSE)
[![Last commit](https://img.shields.io/github/last-commit/kira-ariaki/pocketdeck)](https://github.com/kira-ariaki/pocketdeck/commits/main)

Turns a touch screen into a control surface for a Mac: trackpad, keyboard, shortcut strip, panels that follow the front app, launcher and hardware monitor. The interface is in English by default; Simplified Chinese can be chosen in Settings.

| Part | Directory | State |
|---|---|---|
| Host (menu bar app, sends the input) | `host/` | used daily on macOS 26 and 27 |
| Shell for the bottom screen of the AYN Thor running macOS ([thor-macos](https://github.com/kira-ariaki/thor-macos)) | `thor/`, `apple/` | used daily on one device |
| iPhone app | not published | pairing is hidden in the menu until it is; `PD_PAIRING=1` shows it |

The first public version differs from the build last run on a Thor: the interface was translated, the web client was removed and pairing was hidden. It passes the unit, protocol and package tests on a Mac, and has not been run on a Thor.

## Build

Needs a Mac with Apple silicon and Xcode 26 or later.

```
scripts/check_all.sh      # builds host, apple and thor and runs their unit tests
thor/pack.sh              # package for the AYN Thor, in thor/build/pack
```

The first run of `thor/pack.sh` makes a self-signed certificate in `~/Library/Application Support/pocketdeck-signing`. Back that directory up. macOS ties the Accessibility permission to the certificate, so a new one has to be granted again.

## Languages

English is the source language. Translations are JSON files that map each English string to its translation:

- `apple/Sources/DeckCore/Resources/locales/` for the shell
- `host/locales/` for the menu bar, the pairing window and the built-in panels

To add a language, copy `zh-Hans.json` in both directories to `<code>.json`, translate the values and set `_name` to the name shown in Settings. A missing string shows in English. `python3 -m unittest discover -s tests/locales` lists missing and unused strings.

## Permissions and network

The Host needs Accessibility to send keys and pointer movement. It listens with TLS, and a new device has to be confirmed on the Mac. On the Thor it listens on 127.0.0.1 only.

- Protocol: `docs/protocol.md`
- AYN Thor: `docs/thor-install.md`

## Licence

BSD-2-Clause-Patent, see `LICENSE`. Parts come from other projects, see `NOTICE`.
