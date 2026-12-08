// Quick self-test: announcer + listener on this machine should find each other.
//   dart run tool/discovery_check.dart
import 'dart:async';
import 'dart:io';

import 'package:backbench/net/discovery.dart';

Future<void> main() async {
  final announcer = DiscoveryAnnouncer();
  await announcer.start(
    8000,
    () => [
      {'code': '42', 'host': 'Tester', 'players': 1, 'n': 5, 'word': 'BINGO'},
    ],
  );
  final found = Completer<List<DiscoveredServer>>();
  final listener = DiscoveryListener((s) {
    if (s.isNotEmpty && !found.isCompleted) found.complete(s);
  });
  await listener.start();
  try {
    final s = await found.future.timeout(const Duration(seconds: 8));
    for (final x in s) {
      stdout.writeln(
        'found ${x.baseUrl} rooms=${x.rooms.map((r) => '${r.code}/${r.host}').toList()}',
      );
    }
  } on TimeoutException {
    stdout.writeln(
      'nothing found (firewall blocking UDP $announcePort/$queryPort?)',
    );
  }
  await listener.stop();
  await announcer.stop();
}
