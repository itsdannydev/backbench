// Headless Bingo server (no Flutter UI): handy for testing on a PC.
//
//   dart run tool/serve.dart            # port 8000
//   dart run tool/serve.dart 9000       # custom port
import 'dart:io';

import 'package:backbench/net/discovery.dart';
import 'package:backbench/net/lan.dart';
import 'package:backbench/server/bingo_server.dart';

Future<void> main(List<String> args) async {
  final port = args.isNotEmpty ? int.parse(args[0]) : 8000;
  final here = File.fromUri(Platform.script).parent.parent.path;
  final html = await File('$here/assets/web/index.html').readAsBytes();
  final server = BingoServer(indexHtml: html);
  await server.start(port);
  final announcer = DiscoveryAnnouncer();
  await announcer.start(port, server.engine.lobbySummaries);

  stdout.writeln('\n  BINGO server (Dart) running on port $port');
  stdout.writeln('  On this machine:  http://localhost:$port');
  for (final a in await lanAddresses()) {
    stdout.writeln('  For friends:      http://${a.ip}:$port   (${a.iface})');
  }
  stdout.writeln('\n  Ctrl+C to stop.\n');
  ProcessSignal.sigint.watch().first.then((_) async {
    await announcer.stop();
    await server.stop();
    exit(0);
  });
}
