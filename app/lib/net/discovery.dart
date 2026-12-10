// LAN discovery over UDP broadcast.
//
// Hosts listen on [queryPort] and broadcast an announcement to [announcePort]
// every 2 s. Clients listen on [announcePort] and also broadcast a query to
// [queryPort]; hosts answer queries by unicast, which gets through even on
// networks/phones that drop broadcast packets in one direction.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'lan.dart';

const int announcePort = 41234;
const int queryPort = 41235;
const String _hostTag = 'backbench-host';
const String _queryTag = 'backbench-find';

class DiscoveredRoom {
  final String code, host, word, phase;
  final String? game;
  final int players, waiting, max, n, size;
  DiscoveredRoom(
    this.code,
    this.host,
    this.players,
    this.waiting,
    this.max,
    this.phase,
    this.n,
    this.word, {
    this.game,
    this.size = 3,
  });
}

class DiscoveredServer {
  final String ip;
  final int port;
  List<DiscoveredRoom> rooms;
  DateTime lastSeen;
  DiscoveredServer(this.ip, this.port, this.rooms, this.lastSeen);
  String get baseUrl => 'http://$ip:$port';
}

Future<RawDatagramSocket> _bind(int port) async {
  try {
    return await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
      reuseAddress: true,
    );
  } on SocketException {
    // Port taken (e.g. a second instance on this machine): use any port.
    return RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  }
}

void _sendAll(
  RawDatagramSocket s,
  List<int> data,
  List<InternetAddress> to,
  int port,
) {
  for (final a in to) {
    try {
      s.send(data, a, port);
    } catch (_) {
      /* unreachable network: ignore */
    }
  }
}

/// A failed send (e.g. "Network is unreachable" while Wi-Fi or the hotspot
/// reconnects) is reported later as an error on the socket's stream, not
/// thrown by send(). Without an onError handler it would crash the app.
void _ignoreSocketError(Object _) {}

/// Runs on the hosting device.
class DiscoveryAnnouncer {
  RawDatagramSocket? _sock;
  Timer? _timer;

  Future<void> start(
    int httpPort,
    List<Map<String, dynamic>> Function() rooms,
  ) async {
    await stop();
    final sock = await _bind(queryPort);
    sock.broadcastEnabled = true;
    _sock = sock;
    List<int> packet() => utf8.encode(
      jsonEncode({'t': _hostTag, 'v': 1, 'port': httpPort, 'rooms': rooms()}),
    );

    sock.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      final dg = sock.receive();
      if (dg == null) return;
      try {
        final m = jsonDecode(utf8.decode(dg.data));
        if (m is Map && m['t'] == _queryTag) {
          sock.send(packet(), dg.address, dg.port);
        }
      } catch (_) {}
    }, onError: _ignoreSocketError);

    Future<void> announce() async {
      try {
        _sendAll(sock, packet(), await broadcastTargets(), announcePort);
      } catch (_) {
        /* no network right now: try again on the next tick */
      }
    }

    await announce();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => announce());
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _sock?.close();
    _sock = null;
  }
}

/// Runs on devices looking for games. Calls [onChange] when the list changes.
class DiscoveryListener {
  final void Function(List<DiscoveredServer>) onChange;
  final Map<String, DiscoveredServer> _found = {};
  RawDatagramSocket? _sock;
  Timer? _timer;

  DiscoveryListener(this.onChange);

  List<DiscoveredServer> get servers =>
      _found.values.toList()..sort((a, b) => a.ip.compareTo(b.ip));

  Future<void> start() async {
    await stop();
    final sock = await _bind(announcePort);
    sock.broadcastEnabled = true;
    _sock = sock;
    sock.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      final dg = sock.receive();
      if (dg != null) _onPacket(dg);
    }, onError: _ignoreSocketError);
    final query = utf8.encode(jsonEncode({'t': _queryTag, 'v': 1}));
    Future<void> tick() async {
      try {
        _sendAll(sock, query, await broadcastTargets(), queryPort);
      } catch (_) {
        /* no network right now: try again on the next tick */
      }
      final cutoff = DateTime.now().subtract(const Duration(seconds: 7));
      final before = _found.length;
      _found.removeWhere((_, s) => s.lastSeen.isBefore(cutoff));
      if (_found.length != before) onChange(servers);
    }

    await tick();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => tick());
  }

  void _onPacket(Datagram dg) {
    try {
      final m = jsonDecode(utf8.decode(dg.data));
      if (m is! Map || m['t'] != _hostTag) return;
      final port = m['port'];
      if (port is! int) return;
      final rooms = <DiscoveredRoom>[
        for (final r in (m['rooms'] as List? ?? const []))
          if (r is Map)
            DiscoveredRoom(
              '${r['code']}',
              '${r['host']}',
              (r['players'] as num?)?.toInt() ?? 0,
              (r['waiting'] as num?)?.toInt() ?? 0,
              (r['max'] as num?)?.toInt() ?? 10,
              '${r['phase'] ?? 'lobby'}',
              (r['n'] as num?)?.toInt() ?? 5,
              '${r['word']}',
              // Older hosts don't send a game: they only had Bingo.
              game: r.containsKey('game') ? r['game'] as String? : 'bingo',
              size: (r['size'] as num?)?.toInt() ?? 3,
            ),
      ];
      final ip = dg.address.address;
      final key = '$ip:$port';
      final s = _found[key];
      if (s == null) {
        _found[key] = DiscoveredServer(ip, port, rooms, DateTime.now());
      } else {
        s
          ..rooms = rooms
          ..lastSeen = DateTime.now();
      }
      onChange(servers);
    } catch (_) {}
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _sock?.close();
    _sock = null;
  }
}
