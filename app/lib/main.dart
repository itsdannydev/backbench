import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_build.dart';
import 'client/room_controller.dart';
import 'host/android_bridge.dart';
import 'host/host_controller.dart';
import 'ui/home_screen.dart';
import 'update/updater.dart';
import 'ui/room_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  HostController.initForegroundTask();
  await loadAppBuild();
  final prefs = await SharedPreferences.getInstance();
  final room = RoomController(prefs);
  final host = HostController(prefs);
  try {
    await host.loadWebClient();
  } catch (_) {
    /* reported when hosting is attempted */
  }

  // If our own server stops, any room we were in on it is gone.
  host.onStopped = () {
    if (room.session?.hosted == true) room.leaveLocal();
  };

  // Resume the last room after a restart. A room hosted on this device died
  // with the previous process, so only resume rooms on other servers.
  final saved = room.loadSession();
  if (saved != null) {
    if (saved.hosted) {
      room.leaveLocal();
    } else {
      room.resume(saved);
    }
  }

  // Quietly look for a newer APK. Fails silently offline (e.g. on a hotspot).
  final updater = Updater();
  Future.delayed(const Duration(seconds: 2), updater.check);

  runApp(BingoApp(room: room, host: host, updater: updater));
}

class BingoApp extends StatelessWidget {
  final RoomController room;
  final HostController host;
  final Updater updater;
  const BingoApp({
    super.key,
    required this.room,
    required this.host,
    required this.updater,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Backbench',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      scaffoldMessengerKey: scaffoldMessengerKey,
      home: ListenableBuilder(
        listenable: Listenable.merge([room, host]),
        builder: (context, _) {
          final inRoom = room.session != null;
          // Back would close the app and kill a hosted server: send the app
          // to the background instead while hosting or in a room.
          return PopScope(
            canPop: !inRoom && !host.running,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) AndroidBridge.moveToBack();
            },
            child: inRoom
                ? RoomScreen(room: room, host: host)
                : HomeScreen(room: room, host: host, updater: updater),
          );
        },
      ),
    );
  }
}
