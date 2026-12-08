import 'dart:io';

class LanAddress {
  final String ip;
  final String iface;
  const LanAddress(this.ip, this.iface);
}

/// IPv4 addresses other devices could reach us on, best guess first
/// (Wi-Fi / hotspot interfaces and 192.168.x.x ranked above mobile data).
Future<List<LanAddress>> lanAddresses() async {
  List<NetworkInterface> ifaces;
  try {
    ifaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
  } catch (_) {
    return [];
  }
  final out = <LanAddress>[];
  for (final i in ifaces) {
    for (final a in i.addresses) {
      final ip = a.address;
      if (ip.startsWith('127.') || ip.startsWith('169.254.')) continue;
      out.add(LanAddress(ip, i.name));
    }
  }
  int score(LanAddress a) {
    final n = a.iface.toLowerCase();
    var s = 0;
    if (RegExp(r'^(wlan|swlan|ap|softap|wl|wifi|eth|en|br)').hasMatch(n)) {
      s += 10;
    }
    if (RegExp(r'^(rmnet|ccmni|pdp|tun|ppp|wg|v4-|dummy|docker|veth|virbr)')
        .hasMatch(n)) {
      s -= 20;
    }
    if (a.ip.startsWith('192.168.')) {
      s += 5;
    } else if (a.ip.startsWith('10.') || a.ip.startsWith('172.')) {
      s += 2;
    }
    return s;
  }

  out.sort((a, b) => score(b).compareTo(score(a)));
  return out;
}

/// Broadcast targets for UDP discovery. Dart doesn't expose netmasks, so we
/// assume /24 (true for home routers and phone hotspots) plus the global one.
Future<List<InternetAddress>> broadcastTargets() async {
  final set = <String>{'255.255.255.255'};
  for (final a in await lanAddresses()) {
    final p = a.ip.split('.');
    if (p.length == 4) set.add('${p[0]}.${p[1]}.${p[2]}.255');
  }
  return [for (final s in set) InternetAddress(s)];
}

/// Parses what a player typed or scanned: "192.168.1.5", "192.168.1.5:8000",
/// "http://192.168.1.5:8000/?room=427". Returns (baseUrl, roomCode?) or null.
(String, String?)? parseServerAddress(String input, {int defaultPort = 8000}) {
  var s = input.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'http://$s';
  final Uri u;
  try {
    u = Uri.parse(s);
  } catch (_) {
    return null;
  }
  if (u.host.isEmpty || u.scheme != 'http') return null;
  final port = u.hasPort ? u.port : defaultPort;
  final room = u.queryParameters['room'];
  final host = u.host.contains(':') ? '[${u.host}]' : u.host;
  return (
    'http://$host:$port',
    room != null && RegExp(r'^\d{3}$').hasMatch(room) ? room : null,
  );
}
