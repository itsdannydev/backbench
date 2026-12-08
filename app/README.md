# Backbench (Flutter)

The app hosts the Bingo server itself, so phones running the app and browsers can play in the same room on one Wi-Fi network or hotspot.

```
Host device (this app)
  Dart HTTP server on 0.0.0.0:<port>   (default 8000)
    GET  /              -> assets/web/index.html  (browser players)
    GET  /api/state     -+
    POST /api/<action>  -+-> BingoEngine (port of ../python-server/server.py, same JSON API)
  UDP discovery: announces on 41234, answers queries on 41235
  Flutter UI -> http://127.0.0.1:<port>/api/*
```

Because the API is identical, any client works with any server: the app, the browser page, or the original `server.py`.

## Run

```bash
flutter devices                 # find your phone's id
flutter run -d <phone-id>       # Android, with hot reload
flutter run -d linux            # desktop: host on your PC, phones join
dart run tool/serve.dart 8000   # headless server only, no UI
flutter test                    # engine tests
```

## Layout

| Path | What |
|---|---|
| `lib/server/engine.dart` | Game rules (port of `server.py`). Pure Dart. |
| `lib/server/bingo_server.dart` | HTTP routes and status codes, same as `server.py` |
| `lib/net/discovery.dart` | "Rooms nearby" over UDP broadcast |
| `lib/net/lan.dart` | LAN IP detection and address parsing |
| `lib/host/host_controller.dart` | Starts and stops the server, announcer, Android foreground service |
| `lib/client/` | API client and the room controller (polls every 1 s, like the web page) |
| `lib/ui/` | Home, lobby/game/results, QR scanner |
| `assets/web/index.html` | Web client served to browsers. A copy of `../python-server/index.html`: keep them in sync. |
| `android/.../MainActivity.kt` | Wi-Fi multicast lock (needed for discovery) and move-to-background |

## Notes

- The Android back button sends the app to the background (instead of closing it) while you're hosting or in a room, so the server keeps running.
- While hosting, a notification shows the address and has a **Stop server** button.
- If a firewall is running on the PC, open TCP 8000 and UDP 41234–41235.

## In-app updates

On Android the app checks `https://github.com/<updateRepo>/releases/latest/download/version.json`
at start-up (silently; nothing happens offline) and on "Check for updates" at the bottom of
the home screen. If the manifest's `build` is higher than the installed one, an
"Update available" card downloads the APK for the phone's processor type, verifies its size
and SHA-256, and hands it to Android's installer.

To publish an update:
1. Raise `version:` in `pubspec.yaml`, always increasing the number after `+` (1–999).
2. `flutter build apk --release --split-per-abi`
3. `python3 tool/make_release.py --notes "What changed\nAnother line"`
4. Upload everything in `build/release/v<version>/` as a GitHub release (the script prints
   the `gh release create` command). The repo must be public.

Updates must be signed with the same key as the installed app, so build releases on the
same PC (or set up a release keystore).
