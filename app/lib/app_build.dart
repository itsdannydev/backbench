import 'dart:convert';
import 'dart:io';

import 'host/android_bridge.dart';
import 'update/updater.dart' show buildFromVersionCode;

/// This app's build number: the "+N" of `version:` in pubspec.yaml. Sent to
/// game servers with every request so they know what this client supports.
/// Stays 1 if it can't be read (the oldest build that sends a number).
int appBuild = 1;

Future<void> loadAppBuild() async {
  try {
    if (Platform.isAndroid) {
      final info = await AndroidBridge.appInfo();
      if (info != null && info.versionCode > 0) {
        appBuild = buildFromVersionCode(info.versionCode);
      }
      return;
    }
    // Desktop builds carry Flutter's version.json next to the assets.
    final exe = File(Platform.resolvedExecutable).parent.path;
    final f = File('$exe/data/flutter_assets/version.json');
    final j = jsonDecode(await f.readAsString());
    final b = int.tryParse('${j['build_number']}');
    if (b != null && b > 0) appBuild = b;
  } catch (_) {
    /* keep the default */
  }
}
