# Python server (no app needed)

The original Backbench Bingo server: one Python file, standard library only.
Run it on any PC with Python 3 to host rooms without the Flutter app:

    python3 server.py

Browsers open the address it prints; app players can join it with
"Join by address". It serves the `index.html` next to it.

`index.html` is the same web page as `../app/assets/web/index.html`, and
`server.py` follows the same game rules and JSON API as the app's server
(`../app/lib/server/engine.dart`). Keep them in sync so crossplay works.
