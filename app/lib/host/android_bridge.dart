import 'dart:io';

import 'package:flutter/services.dart';

/// Small Android-only helpers implemented in MainActivity.kt.
class AndroidBridge {
  static const _ch = MethodChannel('backbench/net');
  static int _lockUsers = 0;

  /// Many phones drop UDP broadcast packets unless a Wi-Fi multicast lock is
  /// held. Reference-counted: call [releaseMulticast] once per acquire.
  static Future<void> acquireMulticast() async {
    if (!Platform.isAndroid) return;
    if (_lockUsers++ == 0) {
      try {
        await _ch.invokeMethod('acquireMulticastLock');
      } catch (_) {}
    }
  }

  static Future<void> releaseMulticast() async {
    if (!Platform.isAndroid || _lockUsers == 0) return;
    if (--_lockUsers == 0) {
      try {
        await _ch.invokeMethod('releaseMulticastLock');
      } catch (_) {}
    }
  }

  /// Vibrates with [pattern] (off/on milliseconds). Android only.
  static Future<void> vibrate([
    List<int> pattern = const [0, 200, 100, 200, 100, 400],
  ]) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('vibrate', {'pattern': pattern});
    } catch (_) {
      // Native side missing (e.g. app hot-restarted after an update):
      // fall back to Flutter's basic vibration.
      await HapticFeedback.vibrate();
    }
  }

  /// Installer results arrive from Android: (aborted, error message).
  static void Function(bool aborted, String? error)? onInstallResult;
  static bool _listening = false;

  static void _listen() {
    if (_listening) return;
    _listening = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'installResult') {
        final a = call.arguments as Map?;
        onInstallResult?.call(a?['aborted'] == true, a?['message'] as String?);
      }
      return null;
    });
  }

  /// The installed version and the processor types this phone supports.
  static Future<AppInfo?> appInfo() async {
    if (!Platform.isAndroid) return null;
    _listen();
    final m = await _ch.invokeMapMethod<String, Object?>('appInfo');
    if (m == null) return null;
    return AppInfo(
      versionName: '${m['versionName'] ?? ''}',
      versionCode: (m['versionCode'] as num?)?.toInt() ?? 0,
      abis: [for (final a in (m['abis'] as List? ?? const [])) '$a'],
    );
  }

  /// Whether the user allowed this app to install APKs.
  static Future<bool> canInstallApks() async =>
      await _ch.invokeMethod<bool>('canInstallApks') ?? false;

  /// Opens the "Install unknown apps" setting for this app.
  static Future<void> openInstallSettings() =>
      _ch.invokeMethod('openInstallSettings');

  /// Hands an APK to Android's installer, which asks the user to confirm.
  /// Returns an error message, or null once the prompt is on its way.
  static Future<String?> installApk(String path) async {
    _listen();
    try {
      await _ch.invokeMethod('installApk', {'path': path});
      return null;
    } on PlatformException catch (e) {
      return e.message ?? e.code;
    } on MissingPluginException {
      return 'needs a full app restart';
    }
  }

  /// Like pressing Home: keeps the app (and its server) alive.
  static Future<void> moveToBack() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('moveToBack');
    } catch (_) {}
  }
}

class AppInfo {
  final String versionName;
  final int versionCode;
  final List<String> abis;
  const AppInfo({
    required this.versionName,
    required this.versionCode,
    required this.abis,
  });
}
