import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../client/room_controller.dart';
import '../games/games.dart';
import '../host/android_bridge.dart';
import '../host/host_controller.dart';
import '../net/discovery.dart';
import '../net/lan.dart';
import '../update/updater.dart';
import 'scan_screen.dart';
import 'theme.dart';

class HomeScreen extends StatefulWidget {
  final RoomController room;
  final HostController host;
  final Updater? updater;
  const HomeScreen({
    super.key,
    required this.room,
    required this.host,
    this.updater,
  });
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final _name = TextEditingController(text: widget.room.savedName);
  late final _addr = TextEditingController(text: widget.room.lastAddress);
  final _code = TextEditingController();
  final _nameFocus = FocusNode();
  List<DiscoveredServer> _servers = [];
  late final DiscoveryListener _listener;

  RoomController get room => widget.room;
  HostController get host => widget.host;
  Updater? get updater => widget.updater;

  @override
  void initState() {
    super.initState();
    _listener = DiscoveryListener((s) {
      if (mounted) setState(() => _servers = s);
    });
    AndroidBridge.acquireMulticast().then((_) => _listener.start());
  }

  @override
  void dispose() {
    _listener.stop();
    AndroidBridge.releaseMulticast();
    for (final c in [_name, _addr, _code]) {
      c.dispose();
    }
    _nameFocus.dispose();
    super.dispose();
  }

  String? _myName() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      toast('Enter your name first');
      _nameFocus.requestFocus();
      return null;
    }
    room.savedName = name;
    return name;
  }

  Future<void> _create() async {
    final name = _myName();
    if (name == null) return;
    try {
      await host.ensureRunning();
    } catch (e) {
      toast('$e');
      return;
    }
    await room.enter(host.localBase, '/api/create', {
      'name': name,
    }, hosted: true);
  }

  Future<void> _join(String base, String code) async {
    final name = _myName();
    if (name == null) return;
    if (!RegExp(r'^\d{3}$').hasMatch(code)) {
      toast('Enter the 3-digit room code');
      return;
    }
    // Joining a room on our own server: talk to it over loopback.
    final own =
        host.running &&
        (host.shareUrls.contains(base) || base == host.localBase);
    await room.enter(own ? host.localBase : base, '/api/join', {
      'name': name,
      'code': code,
    }, hosted: own);
  }

  Future<void> _joinTyped() async {
    final parsed = parseServerAddress(_addr.text, defaultPort: defaultPort);
    if (parsed == null) {
      toast('Enter the host address, e.g. 192.168.43.1:8000');
      return;
    }
    final (base, qrRoom) = parsed;
    room.lastAddress = _addr.text.trim();
    var code = _code.text.trim();
    if (code.isEmpty && qrRoom != null) code = qrRoom;
    await _join(base, code);
  }

  Future<void> _scan() async {
    final v = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const ScanScreen()),
    );
    if (v == null || !mounted) return;
    final parsed = parseServerAddress(v, defaultPort: defaultPort);
    if (parsed == null) {
      toast('That QR code is not a Backbench room');
      return;
    }
    final (base, code) = parsed;
    setState(() {
      _addr.text = base.replaceFirst('http://', '');
      if (code != null) _code.text = code;
    });
    if (code != null && _name.text.trim().isNotEmpty) {
      await _join(base, code);
    } else if (code == null) {
      toast('Now enter the room code');
    }
  }

  Future<void> _settings() async {
    final ctrl = TextEditingController(text: '${host.port}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Server port'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              enabled: !host.running,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              maxLength: 5,
              buildCounter: noCounter,
            ),
            const SizedBox(height: 10),
            Text(
              host.running
                  ? 'Stop the server to change the port.'
                  : 'Port this device hosts on (default $defaultPort). '
                        'Use 1024–65535.',
              style: const TextStyle(color: C.muted, fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          if (!host.running)
            TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Save'),
            ),
        ],
      ),
    );
    final p = int.tryParse(ctrl.text);
    if (ok == true) {
      if (p == null || p < 1024 || p > 65535) {
        toast('Port must be 1024–65535');
      } else {
        host.port = p;
        setState(() {});
      }
    }
  }

  Future<void> _stopServer() async {
    final n = host.roomCount;
    if (n > 0 &&
        !await confirm(
          context,
          'Stop the server? $n room${n == 1 ? '' : 's'} will end for everyone.',
          ok: 'Stop',
        )) {
      return;
    }
    await host.stop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([room, host, ?updater]),
        builder: (context, _) => PageBody(
          children: [
            Row(
              children: [
                const Expanded(child: BrandLogo()),
                IconButton(
                  onPressed: _settings,
                  icon: const Icon(Icons.settings, color: C.muted),
                  tooltip: 'Settings',
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (updater?.showCard == true) _updateCard(updater!),
            Section(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const FieldLabel('Your name'),
                  TextField(
                    controller: _name,
                    focusNode: _nameFocus,
                    maxLength: 16,
                    buildCounter: noCounter,
                    textCapitalization: TextCapitalization.words,
                    style: const TextStyle(fontSize: 17),
                    decoration: const InputDecoration(hintText: 'e.g. Riya'),
                  ),
                ],
              ),
            ),
            if (host.running) _serverCard(),
            _nearbyCard(),
            _joinCard(),
            _hostCard(),
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Everyone joins the same Wi-Fi or the host\'s hotspot. '
                'Players without the app can open the host\'s address in a browser.',
                textAlign: TextAlign.center,
                style: TextStyle(color: C.muted, fontSize: 13),
              ),
            ),
            if (updater != null && Updater.supported) _versionLine(updater!),
          ],
        ),
      ),
    );
  }

  Widget _updateCard(Updater u) {
    final up = u.info!;
    final mb = (up.size / (1024 * 1024)).toStringAsFixed(1);
    final busy =
        u.stage == UpdateStage.downloading || u.stage == UpdateStage.installing;
    final label = switch (u.stage) {
      UpdateStage.downloading => 'Downloading…',
      UpdateStage.installing => 'Installing…',
      UpdateStage.ready => 'Install',
      UpdateStage.failed => 'Try again',
      _ => 'Update ($mb MB)',
    };
    return Section(
      title: 'Update available',
      trailing: Tag('v${up.version}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (up.notes.isNotEmpty)
            Text(up.notes, style: const TextStyle(fontSize: 14, height: 1.35)),
          if (u.stage == UpdateStage.downloading) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: u.progress,
                minHeight: 6,
                color: C.accent,
                backgroundColor: C.edge,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${(u.progress * 100).round()}% of $mb MB',
              style: const TextStyle(color: C.muted, fontSize: 13),
            ),
          ],
          if (u.message != null) ...[
            const SizedBox(height: 10),
            Text(
              u.message!,
              style: const TextStyle(color: C.muted, fontSize: 13),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: BigButton(
                  'Later',
                  ghost: true,
                  onPressed: busy ? null : u.dismiss,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: BigButton(label, onPressed: busy ? null : u.install),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _versionLine(Updater u) {
    final v = u.currentVersion.isEmpty ? '' : 'Version ${u.currentVersion} · ';
    return Center(
      child: TextButton(
        onPressed: u.stage == UpdateStage.checking
            ? null
            : () async {
                await u.check(manual: true);
                if (u.stage == UpdateStage.upToDate) {
                  toast('You have the latest version.');
                } else if (u.stage == UpdateStage.failed && u.info == null) {
                  toast(u.message ?? 'Couldn\'t check for updates.');
                }
              },
        child: Text(
          u.stage == UpdateStage.checking
              ? 'Checking for updates…'
              : '${v}Check for updates',
          style: const TextStyle(color: C.muted, fontSize: 13),
        ),
      ),
    );
  }

  Widget _serverCard() {
    final urls = host.shareUrls;
    return Section(
      title: 'This device is hosting',
      trailing: const Icon(Icons.circle, color: C.ok, size: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            urls.isEmpty ? 'No network found' : urls.first,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          Text(
            '${host.roomCount} room${host.roomCount == 1 ? '' : 's'} open',
            style: const TextStyle(color: C.muted, fontSize: 13),
          ),
          const SizedBox(height: 10),
          BigButton('Stop server', ghost: true, onPressed: _stopServer),
        ],
      ),
    );
  }

  Widget _nearbyCard() {
    final rows = <Widget>[];
    for (final s in _servers) {
      for (final r in s.rooms) {
        rows.add(
          _NearbyRow(
            server: s,
            room: r,
            onJoin: room.busy ? null : () => _join(s.baseUrl, r.code),
          ),
        );
      }
    }
    return Section(
      title: 'Rooms nearby',
      trailing: const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2, color: C.muted),
      ),
      child: rows.isEmpty
          ? Text(
              _servers.isEmpty
                  ? 'Looking for games on this network…'
                  : 'Found a server but no open rooms yet.',
              style: const TextStyle(color: C.muted, fontSize: 14),
            )
          : Column(children: rows),
    );
  }

  Widget _joinCard() {
    return Section(
      title: 'Join by address',
      trailing: Platform.isAndroid
          ? TextButton.icon(
              onPressed: _scan,
              icon: const Icon(Icons.qr_code_scanner, size: 18),
              label: const Text('Scan QR'),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _addr,
            keyboardType: TextInputType.url,
            autocorrect: false,
            style: const TextStyle(fontSize: 17),
            decoration: const InputDecoration(hintText: '192.168.43.1:8000'),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _code,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  maxLength: 3,
                  buildCounter: noCounter,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 5,
                  ),
                  decoration: const InputDecoration(hintText: '000'),
                  onSubmitted: (_) => _joinTyped(),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: BigButton(
                  'Join',
                  onPressed: room.busy ? null : _joinTyped,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _hostCard() {
    return Section(
      title: 'Host a room',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'You\'ll choose the game and settings once the room is open.',
            style: TextStyle(color: C.muted, fontSize: 13),
          ),
          const SizedBox(height: 14),
          BigButton(
            host.starting ? 'Starting server…' : 'Create room',
            onPressed: room.busy || host.starting ? null : _create,
          ),
          const SizedBox(height: 6),
          Text(
            host.running
                ? 'Uses the server already running on this device.'
                : 'Starts a server on this device (port ${host.port}).',
            textAlign: TextAlign.center,
            style: const TextStyle(color: C.muted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _NearbyRow extends StatelessWidget {
  final DiscoveredServer server;
  final DiscoveredRoom room;
  final VoidCallback? onJoin;
  const _NearbyRow({required this.server, required this.room, this.onJoin});

  @override
  Widget build(BuildContext context) {
    final status = switch (room.phase) {
      'playing' => 'game in progress',
      'over' => 'game finished',
      _ => '${room.players}/${room.max} players',
    };
    final waiting = room.waiting > 0 ? ' · ${room.waiting} waiting' : '';
    final game = switch (room.game) {
      'bingo' => 'Bingo ${room.n}×${room.n} · ${room.word}',
      'tictactoe' => 'Tic-tac-toe ${room.size}×${room.size}',
      null => 'No game yet',
      final id => gameById(id)?.name ?? 'Unknown game',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 64,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: C.panel2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              room.code,
              style: const TextStyle(
                color: C.accent,
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${room.host}\'s room',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  '$game · $status$waiting',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: C.muted, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: onJoin,
            style: FilledButton.styleFrom(
              backgroundColor: C.accent,
              foregroundColor: C.accentInk,
            ),
            child: const Text(
              'Join',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }
}
