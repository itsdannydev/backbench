# Backbench

**Party games for friends in the same room. No internet, no accounts.**
One phone hosts; everyone else joins from the Android app or from **any web browser** on the same Wi-Fi or hotspot.

Games so far: **Bingo** and **Tic-tac-toe**, plus **Tournaments** that string them together and **Championships**, knockout brackets of 1v1 matches. More are on the way.

**[Download the latest release](https://github.com/itsdannydev/backbench/releases/latest)**

---

## Features

- **Offline multiplayer:** the host's phone runs the game server itself. A hotspot is all you need.
- **Crossplay:** app players and browser players share the same rooms.
- **Easy joining:** rooms nearby show up automatically, or scan a QR code, or open a link.
- **Share invites:** send a QR code image and join link to WhatsApp or any other app.
- **Host controls:** 3-digit room codes, a waiting room where the host accepts or declines players, and a player limit set per game.
- **Game picker:** the host chooses the game from the lobby. Each game has its own player limit, and a room can't switch to a game with fewer seats than people in it.
- **Turn timer** in every game: when time runs out, a random move is made for the player.
- **"Teacher's coming!" buzz:** vibrates the slow player's phone.
- **Handles dropped players:** a disconnected player's turn is skipped after a short grace period, and in a 2-player game the connected player wins.
- **Bingo** (2–30 players): grids from 5×5 to 10×10 with a custom word.
- **Tic-tac-toe** (2 players):
  - grids from 3×3 to 7×7, with the host choosing how many marks in a row win,
  - matches of 2–10 rounds (always even, so both players start equally often),
  - the starter alternates each round, and most rounds won takes the match.
- **Tournaments:**
  - the host queues up several games (the same game can appear more than once), each with its own settings, and drags them into order,
  - every game awards points by place: 10, 7, 5 and 2 for the top four, then 2 each, except last place gets 0 (from 5 players),
  - after each game its results slide into the overall standings, and a leaderboard is available at any time.
- **Championships** (2–8 players):
  - a knockout bracket of 1v1 matches in one game, drawn at random, with byes when the player count isn't 2, 4 or 8,
  - matches in the same round run at the same time, and each one starts as soon as both its players are known,
  - drawn matches are settled by a quick tie-break: closest guess to a secret number from 1 to 1000 wins,
  - players who are waiting or knocked out can watch live matches, and there's a 3rd-place match from 4 players.
- **Keeps running in the background:** hosting continues while the phone is locked, with a notification.
- **In-app updates:** new versions download and install from GitHub Releases.

## Compatibility

| Device | Host a room | Join and play |
|---|---|---|
| **Android phone** (Android 7.0+) | ✓ App | ✓ App or browser |
| **iPhone / iPad** | ✗ | ✓ Browser (Safari, Chrome, …) |
| **Laptop / PC** (Windows, macOS, Linux) | ✓ With the [Python server](python-server/), or the Linux app | ✓ Browser |

Everyone must be on the **same Wi-Fi network or the host's hotspot**. Internet access isn't needed.

Some features depend on where you play:

| Feature | Android app | Browser |
|---|---|---|
| Rooms nearby (auto-discovery) | ✓ | ✗ Open the host's address instead |
| Scan QR code | ✓ In the app | ✓ With the phone's camera app |
| Share invite | ✓ Share menu with QR image | Copy invite to clipboard |
| Buzz vibration | ✓ | Chrome on Android only; elsewhere the screen shakes |
| In-app updates | ✓ | Not needed: the page always comes from the host |

## How it works

```
 Host phone (Backbench app)
 ├─ HTTP game server ── serves the API and the web client (index.html)
 ├─ UDP announcer ───── "Rooms nearby" discovery on the local network
 └─ Flutter UI ──────── the host plays as a normal client

 Other players
 ├─ Backbench app ──┐
 └─ Any browser ────┴─ poll the host's JSON API once a second
```

- **One API everywhere:** the app's Dart server, the standalone Python server and both clients all speak the same small JSON API (`/api/create`, `/api/join`, `/api/state`, `/api/call`, …). Any client works with any server.
- **No background timers:** the server checks turn deadlines on each request. Because every client checks in once a second, timeouts resolve within about a second.
- **Discovery:** hosts broadcast their open rooms over UDP. Apps listen and list them under "Rooms nearby".
- **Updates:** the app reads `version.json` from the latest GitHub release, downloads the APK for the phone's processor type, checks its SHA-256, and hands it to Android's installer.

## Project layout

| Folder | What's inside |
|---|---|
| [`app/`](app/) | Flutter app (Android + Linux): game server, client UI, discovery, updater. See [`app/README.md`](app/README.md). |
| [`python-server/`](python-server/) | Standalone server (Python 3, standard library only) plus the browser client. |
| [`release-notes/`](release-notes/) | Notes for each GitHub release |

## Build it yourself

You need [Flutter](https://docs.flutter.dev/get-started/install) and the Android SDK.

```bash
cd app
flutter pub get
flutter test                      # game rules and screen tests
flutter run                       # on a connected phone (debug)
flutter run -d linux              # as a Linux desktop app
```

**Release APKs** are signed with a private key that isn't in this repo. To build your own, create a keystore and an `app/android/key.properties` (see the comments in `app/android/app/build.gradle.kts`). Then:

```bash
flutter build apk --release --split-per-abi   # one APK per processor type
flutter build apk --release                   # universal APK
python3 tool/make_release.py --notes "What changed"   # APKs + version.json for a GitHub release
```

**No app at all:** run `python3 python-server/server.py` on any computer, then open the address it prints in a browser.

## Tech

Flutter / Dart · Kotlin (Android platform code) · Python · vanilla HTML/CSS/JS · HTTP + JSON · UDP broadcast
