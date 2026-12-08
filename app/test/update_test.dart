import 'package:flutter_test/flutter_test.dart';
import 'package:backbench/update/updater.dart';

Map<String, Object?> manifest({int build = 3, Map<String, Object?>? apks}) => {
  'version': '1.0.2',
  'build': build,
  'notes': '  New timer\nFaster lobby  ',
  'apks': apks ?? {'arm64-v8a': apk('arm64'), 'armeabi-v7a': apk('arm32')},
};

Map<String, Object?> apk(String name, {String scheme = 'https'}) => {
  'url': '$scheme://github.com/o/r/releases/download/v1.0.2/$name.apk',
  'sha256': 'AB' * 32,
  'size': 1234,
};

void main() {
  const arm64 = ['arm64-v8a', 'armeabi-v7a', 'armeabi'];

  test('split-per-abi versionCode maps back to the build number', () {
    expect(buildFromVersionCode(2003), 3);
    expect(buildFromVersionCode(1003), 3);
    expect(buildFromVersionCode(3), 3);
  });

  test('offers a newer build for the best matching ABI', () {
    final u = pickUpdate(manifest(), currentBuild: 2, abis: arm64)!;
    expect(u.build, 3);
    expect(u.abi, 'arm64-v8a');
    expect(u.apkUrl.path, endsWith('arm64.apk'));
    expect(u.sha256, 'ab' * 32);
    expect(u.notes, 'New timer\nFaster lobby');
  });

  test('falls back to older ABIs, then universal', () {
    final old = pickUpdate(
      manifest(),
      currentBuild: 1,
      abis: ['armeabi-v7a', 'armeabi'],
    )!;
    expect(old.abi, 'armeabi-v7a');
    final uni = pickUpdate(
      manifest(apks: {'universal': apk('all')}),
      currentBuild: 1,
      abis: arm64,
    )!;
    expect(uni.abi, 'universal');
    expect(pickUpdate(manifest(), currentBuild: 1, abis: ['x86_64']), isNull);
  });

  test('nothing when same, older or malformed', () {
    expect(pickUpdate(manifest(), currentBuild: 3, abis: arm64), isNull);
    expect(pickUpdate(manifest(), currentBuild: 9, abis: arm64), isNull);
    expect(pickUpdate('nope', currentBuild: 1, abis: arm64), isNull);
    expect(pickUpdate({'build': 5}, currentBuild: 1, abis: arm64), isNull);
    expect(
      pickUpdate(manifest(build: 1000), currentBuild: 1, abis: arm64),
      isNull,
    );
  });

  test('refuses plain http and bad checksums', () {
    expect(
      pickUpdate(
        manifest(apks: {'arm64-v8a': apk('a', scheme: 'http')}),
        currentBuild: 1,
        abis: arm64,
      ),
      isNull,
    );
    final bad = apk('a')..['sha256'] = 'short';
    expect(
      pickUpdate(
        manifest(apks: {'arm64-v8a': bad}),
        currentBuild: 1,
        abis: arm64,
      ),
      isNull,
    );
  });
}
