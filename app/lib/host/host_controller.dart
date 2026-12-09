import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_build.dart';
import '../net/discovery.dart';
import '../net/lan.dart';
import '../server/bingo_server.dart';
import 'android_bridge.dart';

const int defaultPort = 8000;

/// Owns this device's game server: HTTP server + LAN announcer + (on Android)
/// a foreground service so the OS doesn't kill it while the app is in the
/// background.
class HostController extends ChangeNotifier {
  final SharedPreferences prefs;
  HostController(this.prefs);

  BingoServer? _server;
  final DiscoveryAnnouncer _announcer = DiscoveryAnnouncer();
  List<LanAddress> addresses = [];
  Timer? _refresh;
  bool starting = false;

  /// Called when the server stops (e.g. from the notification button).
  VoidCallback? onStopped;

  bool get running => _server?.running ?? false;
  int get port => prefs.getInt('bingo-port') ?? defaultPort;
  set port(int p) => prefs.setInt('bingo-port', p);
  String get localBase => 'http://127.0.0.1:$port';
  int get roomCount => _server?.engine.rooms.length ?? 0;

  /// URLs other devices can use, best first.
  List<String> get shareUrls => [
    for (final a in addresses) 'http://${a.ip}:$port',
  ];

  Uint8List? _webClient;

  /// The browser page served to web players. Loaded once (at startup, from
  /// main) so a running app doesn't depend on its asset files afterwards.
  Future<Uint8List> loadWebClient() async {
    final cached = _webClient;
    if (cached != null) return cached;
    try {
      final data = await rootBundle.load('assets/web/index.html');
      return _webClient = data.buffer.asUint8List();
    } catch (_) {
      throw 'The web page is missing from this build. '
          'Stop the app and run it again.';
    }
  }

  /// Starts the server if needed. Throws a user-readable message on failure.
  Future<void> ensureRunning() async {
    if (running) return;
    if (starting) throw 'Server is starting…';
    starting = true;
    notifyListeners();
    try {
      final html = await loadWebClient();
      final server = BingoServer(indexHtml: html, build: appBuild);
      try {
        await server.start(port);
      } on SocketException {
        throw 'Port $port is busy. Change it in settings (⚙).';
      }
      _server = server;
      await AndroidBridge.acquireMulticast();
      await _announcer.start(port, server.engine.lobbySummaries);
      await refreshAddresses();
      _refresh = Timer.periodic(const Duration(seconds: 5), (_) async {
        await refreshAddresses();
        notifyListeners(); // room count
      });
      await _startForegroundService();
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  Future<void> refreshAddresses() async {
    addresses = await lanAddresses();
    notifyListeners();
  }

  Future<void> stop() async {
    if (!running) return;
    _refresh?.cancel();
    _refresh = null;
    await _announcer.stop();
    await AndroidBridge.releaseMulticast();
    await _server?.stop();
    _server = null;
    await _stopForegroundService();
    notifyListeners();
    onStopped?.call();
  }

  // ------------------------------------------------------------ Android FGS

  static void initForegroundTask() {
    if (!Platform.isAndroid) return;
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'game_server',
        channelName: 'Game server',
        channelDescription: 'Shown while this phone is hosting games.',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
        // The server lives in the app's main isolate, so the service only
        // makes sense while the app's task exists.
        allowAutoRestart: false,
        stopWithTask: true,
      ),
    );
  }

  Future<void> _startForegroundService() async {
    if (!Platform.isAndroid) return;
    try {
      final perm = await FlutterForegroundTask.checkNotificationPermission();
      if (perm != NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
      FlutterForegroundTask.addTaskDataCallback(_onTaskData);
      final url = shareUrls.isNotEmpty ? shareUrls.first : 'port $port';
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'Backbench server running',
          notificationText: url,
        );
        return;
      }
      await FlutterForegroundTask.startService(
        serviceId: 4242,
        notificationTitle: 'Backbench server running',
        notificationText: '$url · tap to return',
        notificationButtons: const [
          NotificationButton(id: 'stop', text: 'Stop server'),
        ],
        callback: serverTaskCallback,
      );
    } catch (e) {
      debugPrint('foreground service failed: $e');
    }
  }

  Future<void> _stopForegroundService() async {
    if (!Platform.isAndroid) return;
    FlutterForegroundTask.removeTaskDataCallback(_onTaskData);
    try {
      await FlutterForegroundTask.stopService();
    } catch (_) {}
  }

  void _onTaskData(Object data) {
    if (data == 'stop') stop();
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

// Runs in the foreground service's own isolate; it only relays notification
// taps back to the app, where the server actually runs.
@pragma('vm:entry-point')
void serverTaskCallback() {
  FlutterForegroundTask.setTaskHandler(_ServerTaskHandler());
}

class _ServerTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'stop') FlutterForegroundTask.sendDataToMain('stop');
  }

  @override
  void onNotificationPressed() => FlutterForegroundTask.launchApp();
}
