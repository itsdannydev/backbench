import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../host/android_bridge.dart';
import 'update_config.dart';

/// One downloadable update, picked for this phone's processor type.
class UpdateInfo {
  final String version;
  final int build;
  final String notes;
  final String abi;
  final Uri apkUrl;
  final String sha256;
  final int size;
  const UpdateInfo({
    required this.version,
    required this.build,
    required this.notes,
    required this.abi,
    required this.apkUrl,
    required this.sha256,
    required this.size,
  });
}

/// `--split-per-abi` builds use versionCode = abiCode * 1000 + build
/// (arm32 1, arm64 2, x86_64 4), so the build number is the last 3 digits.
int buildFromVersionCode(int versionCode) => versionCode % 1000;

/// Reads a `version.json` (see tool/make_release.py) and returns the update
/// for a phone that runs [currentBuild] and supports [abis] (best first), or
/// null when there is nothing newer or nothing that fits.
UpdateInfo? pickUpdate(
  Object? manifest, {
  required int currentBuild,
  required List<String> abis,
}) {
  if (manifest is! Map) return null;
  final build = manifest['build'];
  final version = manifest['version'];
  final apks = manifest['apks'];
  if (build is! int || version is! String || apks is! Map) return null;
  if (build <= currentBuild || build >= 1000) return null;
  for (final abi in [...abis, 'universal']) {
    final apk = apks[abi];
    if (apk is! Map) continue;
    final url = Uri.tryParse('${apk['url']}');
    final sha = apk['sha256'];
    final size = apk['size'];
    // Only https: the APK replaces the app, so never fetch it in the clear.
    if (url == null || url.scheme != 'https') continue;
    if (sha is! String || sha.length != 64 || size is! int || size <= 0) {
      continue;
    }
    final notes = manifest['notes'];
    return UpdateInfo(
      version: version,
      build: build,
      notes: notes is String ? notes.trim() : '',
      abi: abi,
      apkUrl: url,
      sha256: sha.toLowerCase(),
      size: size,
    );
  }
  return null;
}

enum UpdateStage {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  ready,
  installing,
  failed,
}

/// Checks GitHub for a newer APK, downloads it and hands it to Android's
/// installer. Android only; does nothing elsewhere or when [updateRepo] is
/// empty.
class Updater extends ChangeNotifier {
  UpdateStage stage = UpdateStage.idle;
  UpdateInfo? info;
  String currentVersion = '';
  int currentBuild = 0;

  /// 0..1 while downloading.
  double progress = 0;

  /// Shown under the card: errors and what to do next.
  String? message;

  /// "Later" was tapped: hide the card until the next app start.
  bool dismissed = false;

  File? _apk;
  bool _busy = false;

  static bool get supported => Platform.isAndroid && updateRepo.isNotEmpty;

  Updater() {
    AndroidBridge.onInstallResult = _installResult;
  }

  bool get showCard =>
      !dismissed &&
      info != null &&
      const {
        UpdateStage.available,
        UpdateStage.downloading,
        UpdateStage.ready,
        UpdateStage.installing,
        UpdateStage.failed,
      }.contains(stage);

  void _set(UpdateStage s, {String? msg}) {
    stage = s;
    message = msg;
    notifyListeners();
  }

  /// Looks for an update. [manual] reports "up to date" and errors; the
  /// automatic check at start-up stays silent (often there is no internet,
  /// e.g. on a hotspot).
  Future<void> check({bool manual = false}) async {
    if (!supported || _busy) return;
    if (const {
      UpdateStage.downloading,
      UpdateStage.installing,
    }.contains(stage)) {
      return;
    }
    _busy = true;
    if (manual) {
      dismissed = false;
      _set(UpdateStage.checking);
    }
    try {
      final app = await AndroidBridge.appInfo();
      if (app == null) throw const FormatException('App info unavailable');
      currentVersion = app.versionName;
      currentBuild = buildFromVersionCode(app.versionCode);
      final res = await http
          .get(Uri.parse(updateManifestUrl))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        throw HttpException('HTTP ${res.statusCode}');
      }
      final found = pickUpdate(
        jsonDecode(res.body),
        currentBuild: currentBuild,
        abis: app.abis,
      );
      if (found == null) {
        info = null;
        _set(manual ? UpdateStage.upToDate : UpdateStage.idle);
      } else {
        if (info?.build != found.build) _apk = null;
        info = found;
        _set(UpdateStage.available);
      }
    } catch (e) {
      if (manual) {
        _set(
          UpdateStage.failed,
          msg: 'Couldn\'t check for updates. Are you online?',
        );
      } else {
        _set(UpdateStage.idle);
      }
    } finally {
      _busy = false;
    }
  }

  void dismiss() {
    dismissed = true;
    notifyListeners();
  }

  /// Downloads the APK (once) and starts the install.
  Future<void> install() async {
    final up = info;
    if (up == null || _busy) return;
    _busy = true;
    try {
      _apk ??= await _download(up);
      if (_apk == null) return;
      if (!await AndroidBridge.canInstallApks()) {
        await AndroidBridge.openInstallSettings();
        _set(
          UpdateStage.ready,
          msg:
              'Allow "Install unknown apps" for Backbench, '
              'then come back and tap Install.',
        );
        return;
      }
      _set(UpdateStage.installing, msg: 'Follow the prompt to install.');
      final err = await AndroidBridge.installApk(_apk!.path);
      if (err != null) _set(UpdateStage.ready, msg: 'Install failed: $err');
    } finally {
      _busy = false;
    }
  }

  Future<File?> _download(UpdateInfo up) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/update-${up.build}-${up.abi}.apk');
    final client = http.Client();
    IOSink? sink;
    try {
      _set(UpdateStage.downloading);
      progress = 0;
      final res = await client
          .send(http.Request('GET', up.apkUrl))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      sink = file.openWrite();
      final digest = _DigestSink();
      final hasher = sha256.startChunkedConversion(digest);
      var got = 0;
      await for (final chunk in res.stream.timeout(
        const Duration(seconds: 30),
      )) {
        got += chunk.length;
        if (got > up.size) throw const FormatException('File too large');
        sink.add(chunk);
        hasher.add(chunk);
        progress = got / up.size;
        notifyListeners();
      }
      await sink.close();
      sink = null;
      hasher.close();
      if (got != up.size || digest.value.toString() != up.sha256) {
        throw const FormatException('Download was corrupted');
      }
      _set(UpdateStage.ready);
      return file;
    } catch (e) {
      await sink?.close();
      if (await file.exists()) await file.delete();
      _set(
        UpdateStage.failed,
        msg: e is FormatException
            ? '${e.message}. Try again.'
            : 'Download failed. Check your internet and try again.',
      );
      return null;
    } finally {
      client.close();
    }
  }

  /// Called by Android when the installer finishes without replacing the
  /// app (on success the app is restarted as the new version).
  void _installResult(bool aborted, String? error) {
    if (stage != UpdateStage.installing) return;
    _set(
      UpdateStage.ready,
      msg: aborted ? 'Install cancelled.' : 'Install failed: ${error ?? '?'}',
    );
  }

  /// For widget tests.
  @visibleForTesting
  void debugShow(UpdateInfo up, UpdateStage s, {double p = 0}) {
    info = up;
    progress = p;
    _set(s);
  }
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
