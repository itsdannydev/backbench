import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../client/models.dart';
import '../client/room_controller.dart';
import '../games/games.dart';
import '../host/host_controller.dart';
import 'invite.dart';
import 'settings_fields.dart';
import 'theme.dart';

class RoomScreen extends StatefulWidget {
  final RoomController room;
  final HostController host;
  const RoomScreen({super.key, required this.room, required this.host});
  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  RoomController get room => widget.room;
  HostController get host => widget.host;

  // Lobby settings editor (host only).
  final _word = TextEditingController();
  final _wordFocus = FocusNode();
  int _n = 5;
  int _max = 10;
  int _turn = 10;
  bool _dirty = false;
  int _urlIndex = 0;

  @override
  void dispose() {
    _word.dispose();
    _wordFocus.dispose();
    super.dispose();
  }

  Future<void> _leave() async {
    if (await confirm(context, 'Leave this room?')) await room.leave();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([room, host]),
        builder: (context, _) {
          final st = room.state;
          if (st == null) return _connecting();
          if (st.isWaiting) return _waitingRoom(st);
          if (st.phase == 'lobby') return _lobby(st);
          return Stack(
            children: [
              _Shake(trigger: room.buzzed, child: _game(st)),
              if (st.phase == 'over' && !room.overDismissed) _results(st),
            ],
          );
        },
      ),
    );
  }

  Widget _header() => Row(
    children: [
      const Expanded(child: Logo()),
      AnimatedOpacity(
        opacity: room.conn == Conn.none ? 0 : 1,
        duration: const Duration(milliseconds: 200),
        child: Tooltip(
          message: room.conn == Conn.bad ? 'Connection lost' : 'Connected',
          child: Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: room.conn == Conn.bad ? C.hit : C.ok,
            ),
          ),
        ),
      ),
    ],
  );

  Widget _connecting() => PageBody(
    children: [
      _header(),
      const SizedBox(height: 60),
      Center(
        child: room.conn == Conn.bad
            ? const Text(
                "Can't reach the server…",
                style: TextStyle(color: C.muted),
              )
            : const CircularProgressIndicator(color: C.accent),
      ),
      const SizedBox(height: 60),
      BigButton('Leave room', ghost: true, onPressed: room.leaveLocal),
    ],
  );

  // ------------------------------------------------------------------ lobby

  List<String> _shareUrls() {
    final s = room.session;
    if (s == null) return [];
    return s.hosted ? host.shareUrls : [s.base];
  }

  Widget _lobby(GameState st) {
    final isHost = st.isHost;
    if (isHost && !_dirty && !_wordFocus.hasFocus) {
      _n = st.n;
      _max = st.max;
      _turn = st.turnTime;
      if (_word.text != st.word) _word.text = st.word;
    }
    final enough = st.players.length >= 2;
    final bingo = st.game == 'bingo';
    return PageBody(
      children: [
        _header(),
        if (isHost && st.waiting.isNotEmpty) _requestsCard(st),
        _gameCard(st),
        _shareCard(st),
        Section(
          title: 'Settings',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!bingo)
                Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(text: 'Up to '),
                      TextSpan(
                        text: '${st.max}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const TextSpan(text: ' players'),
                    ],
                  ),
                ),
              if (bingo)
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '${st.n}×${st.n}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      TextSpan(
                        text: ' grid · numbers 1–${st.n * st.n} · word ',
                      ),
                      TextSpan(
                        text: st.word,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const TextSpan(text: ' · up to '),
                      TextSpan(
                        text: '${st.max}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const TextSpan(text: ' players · '),
                      TextSpan(
                        text: '${st.turnTime}s',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const TextSpan(text: ' per turn'),
                    ],
                  ),
                ),
              if (isHost) ...[
                if (bingo) ...[
                  const SizedBox(height: 12),
                  GridWordFields(
                    n: _n,
                    word: _word,
                    wordFocus: _wordFocus,
                    onN: (v) => setState(() {
                      _dirty = true;
                      _n = v;
                      GridWordFields.applyN(v, _word);
                    }),
                    onWordChanged: () => setState(() => _dirty = true),
                  ),
                ],
                const SizedBox(height: 12),
                MaxPlayersField(
                  value: _max,
                  onChanged: (v) => setState(() {
                    _dirty = true;
                    _max = v;
                  }),
                ),
                if (bingo) ...[
                  const SizedBox(height: 12),
                  TurnTimeField(
                    value: _turn,
                    onChanged: (v) => setState(() {
                      _dirty = true;
                      _turn = v;
                    }),
                  ),
                ],
                const SizedBox(height: 10),
                BigButton(
                  'Update settings',
                  ghost: true,
                  onPressed: () async {
                    if (await room.act('/api/settings', {
                      'n': _n,
                      'word': _word.text,
                      'max': _max,
                      'turn_time': _turn,
                    })) {
                      _dirty = false;
                      toast('Settings updated');
                    }
                  },
                ),
              ],
            ],
          ),
        ),
        Section(
          title: 'Players (${st.players.length}/${st.max})',
          child: Column(
            children: [
              for (final (i, p) in st.players.indexed)
                _PlayerRow(
                  divider: i > 0,
                  name: p.name,
                  you: p.id == st.me,
                  trailing: [
                    if (p.id == st.host) const Tag('host'),
                    if (!p.online) const Tag('offline', bad: true),
                  ],
                ),
              if (!isHost && st.waiting.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '${st.waiting.length} waiting for the host to let them in',
                    style: const TextStyle(color: C.muted, fontSize: 13),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        if (isHost)
          BigButton(
            'Start game',
            onPressed: enough && st.game != null
                ? () => room.act('/api/start')
                : null,
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(
            isHost
                ? (st.game == null
                      ? 'Choose a game first.'
                      : enough
                      ? 'Turn order is shuffled when you start.'
                      : 'Need at least 2 players.')
                : st.game == null
                ? 'Waiting for the host to choose a game…'
                : 'Waiting for the host to start…',
            textAlign: TextAlign.center,
            style: const TextStyle(color: C.muted, fontSize: 13),
          ),
        ),
        BigButton('Leave room', ghost: true, onPressed: _leave),
      ],
    );
  }

  /// Which game the room plays. The host taps it to choose.
  Widget _gameCard(GameState st) {
    final g = gameById(st.game);
    final isHost = st.isHost;
    final title = g?.name ?? (isHost ? 'Choose game' : 'No game yet');
    final sub = g == null
        ? (isHost ? 'Tap to pick what to play' : 'The host is choosing…')
        : (isHost ? 'Tap to change' : g.blurb);
    final row = Row(
      children: [
        GameIcon(st.game, size: 52),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 2),
              Text(sub, style: const TextStyle(color: C.muted, fontSize: 13)),
            ],
          ),
        ),
        if (isHost) const Icon(Icons.chevron_right, color: C.muted),
      ],
    );
    return Section(
      title: 'Game',
      child: !isHost
          ? row
          : Material(
              color: C.panel2,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () async {
                  final id = await pickGame(context, st.game);
                  if (id != null && id != room.state?.game) {
                    await room.act('/api/game', {'game': id});
                  }
                },
                child: Padding(padding: const EdgeInsets.all(10), child: row),
              ),
            ),
    );
  }

  Widget _requestsCard(GameState st) {
    return Section(
      title: 'Join requests (${st.waiting.length})',
      child: Column(
        children: [
          for (final (i, w) in st.waiting.indexed)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 6),
              decoration: BoxDecoration(
                border: i == 0
                    ? null
                    : const Border(top: BorderSide(color: C.panel2)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      w.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                  if (!w.online) const Tag('offline', bad: true),
                  const SizedBox(width: 8),
                  IconButton.outlined(
                    tooltip: 'Decline',
                    onPressed: () => room.act('/api/reject', {'id': w.id}),
                    icon: const Icon(Icons.close, size: 18),
                    color: C.muted,
                    style: IconButton.styleFrom(
                      side: const BorderSide(color: C.edge),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  const SizedBox(width: 6),
                  FilledButton(
                    onPressed: () => room.act('/api/accept', {'id': w.id}),
                    style: FilledButton.styleFrom(
                      backgroundColor: C.accent,
                      foregroundColor: C.accentInk,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: const Text(
                      'Accept',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ waiting room

  /// Shown to a player whose join request the host hasn't answered yet.
  Widget _waitingRoom(GameState st) {
    final host = st.players.where((p) => p.id == st.host).firstOrNull;
    final players = st.activePlayers;
    final sub = switch (st.phase) {
      'playing' =>
        'Game in progress (${st.called.length}/${st.n * st.n} '
            'called). You can join next round.',
      'over' => 'The game just finished.',
      _ => 'They\'re in the lobby.',
    };
    Widget stat(String value, String label) => Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: C.panel2,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: const TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w900,
                color: C.accent,
              ),
            ),
            Text(label, style: const TextStyle(fontSize: 12, color: C.muted)),
          ],
        ),
      ),
    );
    return Container(
      color: C.bg,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Material(
          color: C.panel,
          borderRadius: BorderRadius.circular(18),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(
                  child: SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: C.accent,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Waiting for ${host?.name ?? 'the host'} to let you in…',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Room ${st.code} · $sub',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: C.muted, fontSize: 13),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    stat('${players.length}/${st.max}', 'in the room'),
                    const SizedBox(width: 8),
                    stat('${st.waiting.length}', 'waiting'),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    stat(
                      st.queue != null ? '#${st.queue}' : '–',
                      'your place in line',
                    ),
                    const SizedBox(width: 8),
                    stat('${st.n}×${st.n}', 'word ${st.word}'),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in players)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: C.panel2,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          p.id == st.host ? '${p.name} ★' : p.name,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                BigButton('Cancel request', ghost: true, onPressed: room.leave),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _shareCard(GameState st) {
    final urls = _shareUrls();
    final i = urls.isEmpty ? 0 : _urlIndex.clamp(0, urls.length - 1);
    final url = urls.isEmpty ? null : urls[i];
    return Section(
      align: CrossAxisAlignment.center,
      child: Column(
        children: [
          const Text(
            'Room code',
            style: TextStyle(color: C.muted, fontSize: 13),
          ),
          Text(
            st.code,
            style: const TextStyle(
              fontSize: 72,
              height: 1.1,
              fontWeight: FontWeight.w900,
              letterSpacing: 8,
              color: C.accent,
            ),
          ),
          if (url == null)
            const Text(
              'No network found. Turn on your hotspot or join a Wi-Fi network.',
              textAlign: TextAlign.center,
              style: TextStyle(color: C.hit, fontSize: 13),
            )
          else ...[
            const Text(
              'Friends open this in a browser or scan it:',
              style: TextStyle(color: C.muted, fontSize: 13),
            ),
            const SizedBox(height: 4),
            SelectableText(
              url.replaceFirst('http://', ''),
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
            ),
            if (urls.length > 1)
              TextButton(
                onPressed: () =>
                    setState(() => _urlIndex = (i + 1) % urls.length),
                child: Text(
                  'Other address (${i + 1}/${urls.length})',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: QrImageView(
                data: '$url/?room=${st.code}',
                size: 180,
                padding: EdgeInsets.zero,
                backgroundColor: Colors.white,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'App players see this room under "Rooms nearby".',
              style: TextStyle(color: C.muted, fontSize: 12),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: BigButton(
                Platform.isAndroid ? 'Share invite' : 'Copy invite',
                icon: Platform.isAndroid ? Icons.share : Icons.copy,
                ghost: true,
                onPressed: () => shareInvite(url, st.code),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ game

  Widget _game(GameState st) {
    final me = st.mePlayer;
    final last = st.last;
    final myTurn = st.myTurn;
    return PageBody(
      children: [
        _header(),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Text.rich(
                TextSpan(
                  style: const TextStyle(color: C.muted, fontSize: 13),
                  children: [
                    const TextSpan(text: 'Room '),
                    TextSpan(
                      text: st.code,
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              Text(
                '${st.called.length}/${st.n * st.n} called',
                style: const TextStyle(color: C.muted, fontSize: 13),
              ),
            ],
          ),
        ),
        _WordRow(letters: st.letters, done: me?.letters ?? 0),
        if (st.isHost && st.waiting.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              '${st.waiting.length} waiting to join · '
              'you can let them in after this game',
              textAlign: TextAlign.center,
              style: const TextStyle(color: C.accent, fontSize: 13),
            ),
          ),
        _banner(st, me, last, myTurn),
        if (st.phase == 'playing' && st.turnLeft != null)
          _TurnTimer(
            turnKey: '${st.turn}:${st.called.length}',
            left: st.turnLeft!,
            total: st.turnTime,
            mine: myTurn,
            name: st.turnPlayer?.name ?? '',
          ),
        _Board(state: st, selected: room.selected, onTap: room.tapCell),
        if (myTurn)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: BigButton(
              room.selected == null
                  ? 'Tap a number on your board'
                  : 'Call ${room.selected}',
              onPressed: room.selected == null ? null : room.callSelected,
            ),
          ),
        const SizedBox(height: 6),
        Section(
          title: 'Players',
          child: Column(
            children: [
              for (final (i, p) in st.players.indexed)
                _PlayerRow(
                  divider: i > 0,
                  name: p.name,
                  you: p.id == st.me,
                  isTurn: p.id == st.turn,
                  trailing: [
                    if (st.phase == 'playing' &&
                        p.id == st.turn &&
                        p.id != st.me)
                      _BuzzButton(name: p.name, onTap: room.buzzCurrent),
                    _MiniWord(letters: st.letters, done: p.letters),
                    if (p.rank != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Text(medal(p.rank)),
                      ),
                    if (p.left)
                      const Tag('left', bad: true)
                    else if (!p.online)
                      const Tag('offline', bad: true),
                  ],
                ),
            ],
          ),
        ),
        Section(
          title: 'Log',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, l) in st.log.reversed.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    l,
                    style: TextStyle(
                      fontSize: 14,
                      color: i == 0 ? C.ink : C.muted,
                    ),
                  ),
                ),
            ],
          ),
        ),
        BigButton('Leave room', ghost: true, onPressed: _leave),
      ],
    );
  }

  Widget _banner(GameState st, PlayerView? me, int? last, bool myTurn) {
    var you = false;
    final List<InlineSpan> spans;
    final turnP = st.turnPlayer;
    if (st.phase == 'over') {
      spans = [
        const TextSpan(text: 'Game over · '),
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: GestureDetector(
            onTap: room.showResults,
            child: const Text(
              'See results',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
        ),
      ];
    } else if (me?.rank != null) {
      spans = [
        TextSpan(text: 'You finished ${medal(me!.rank)}! Watching the rest…'),
      ];
    } else if (myTurn) {
      you = true;
      spans = [const TextSpan(text: 'Your turn — pick a number')];
    } else if (turnP != null) {
      spans = [
        const TextSpan(text: 'Waiting for '),
        TextSpan(
          text: turnP.name,
          style: const TextStyle(fontWeight: FontWeight.w900),
        ),
        TextSpan(text: turnP.online ? '…' : ' (offline, will be skipped)…'),
      ];
    } else {
      spans = [const TextSpan(text: 'Waiting…')];
    }
    final showLast = st.phase != 'over' && last != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: you ? C.accent : C.panel,
        borderRadius: BorderRadius.circular(12),
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(
          color: you ? C.accentInk : C.ink,
          fontWeight: FontWeight.w700,
          fontSize: 15,
        ),
        child: Column(
          children: [
            Text.rich(TextSpan(children: spans), textAlign: TextAlign.center),
            if (showLast)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(text: 'Last called: '),
                      TextSpan(
                        text: '$last',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                  style: const TextStyle(
                    fontWeight: FontWeight.w400,
                    fontSize: 13,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ results

  Widget _results(GameState st) {
    final ranked = [...st.players]
      ..sort((a, b) => (a.rank ?? 99).compareTo(b.rank ?? 99));
    return Positioned.fill(
      child: Container(
        color: const Color(0xCC0A0814),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Material(
            color: C.panel,
            borderRadius: BorderRadius.circular(18),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionTitle('Results'),
                  const SizedBox(height: 10),
                  for (final (i, p) in ranked.indexed)
                    Container(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      decoration: BoxDecoration(
                        border: i == 0
                            ? null
                            : const Border(top: BorderSide(color: C.panel2)),
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 36,
                            child: Text(
                              medal(p.rank),
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 24),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(text: p.name),
                                  if (p.id == st.me)
                                    const TextSpan(
                                      text: ' (you)',
                                      style: TextStyle(color: C.muted),
                                    ),
                                ],
                              ),
                              style: const TextStyle(fontSize: 18),
                            ),
                          ),
                          if (p.left) const Tag('left', bad: true),
                        ],
                      ),
                    ),
                  const SizedBox(height: 16),
                  if (st.isHost)
                    BigButton(
                      st.waiting.isEmpty
                          ? 'Play again'
                          : 'Play again (${st.waiting.length} waiting to join)',
                      onPressed: () => room.act('/api/restart'),
                    )
                  else
                    const Text(
                      'Waiting for the host to start a new round…',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: C.muted, fontSize: 13),
                    ),
                  const SizedBox(height: 10),
                  BigButton(
                    'See boards',
                    ghost: true,
                    onPressed: room.dismissResults,
                  ),
                  const SizedBox(height: 10),
                  BigButton('Leave room', ghost: true, onPressed: _leave),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ pieces

class _PlayerRow extends StatelessWidget {
  final bool divider, you, isTurn;
  final String name;
  final List<Widget> trailing;
  const _PlayerRow({
    required this.divider,
    required this.name,
    required this.you,
    this.isTurn = false,
    this.trailing = const [],
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 9),
      decoration: BoxDecoration(
        border: divider ? const Border(top: BorderSide(color: C.panel2)) : null,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  if (isTurn)
                    const WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(
                        padding: EdgeInsets.only(right: 4),
                        child: Icon(
                          Icons.play_arrow,
                          size: 18,
                          color: C.accent,
                        ),
                      ),
                    ),
                  TextSpan(text: name),
                  if (you)
                    const TextSpan(
                      text: ' (you)',
                      style: TextStyle(
                        color: C.muted,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isTurn ? C.accent : C.ink,
                fontWeight: isTurn ? FontWeight.w800 : FontWeight.w400,
              ),
            ),
          ),
          ...trailing,
        ],
      ),
    );
  }
}

class _MiniWord extends StatelessWidget {
  final List<String> letters;
  final int done;
  const _MiniWord({required this.letters, required this.done});
  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          for (final (i, ch) in letters.indexed)
            i < done
                ? TextSpan(
                    text: ch,
                    style: const TextStyle(
                      color: C.hit,
                      fontWeight: FontWeight.w800,
                    ),
                  )
                : const TextSpan(text: '·'),
        ],
      ),
      style: const TextStyle(
        fontFamily: 'monospace',
        fontSize: 13,
        letterSpacing: 1.3,
        color: C.muted,
      ),
    );
  }
}

class _WordRow extends StatelessWidget {
  final List<String> letters;
  final int done;
  const _WordRow({required this.letters, required this.done});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final n = letters.length;
        final w = math.min(box.maxWidth, 492.0);
        final size = math.min(w / n - 6, 56.0);
        final font = math.min(w / n * .45, 26.0);
        return Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (final (i, ch) in letters.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: AnimatedRotation(
                    turns: i < done ? -4 / 360 : 0,
                    duration: const Duration(milliseconds: 300),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      width: size,
                      height: size,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: i < done ? C.hit : C.panel2,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        ch,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: font,
                          color: i < done ? Colors.white : C.ink,
                          decoration: i < done
                              ? TextDecoration.lineThrough
                              : null,
                          decorationThickness: 3,
                          decorationColor: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _Board extends StatelessWidget {
  final GameState state;
  final int? selected;
  final ValueChanged<int> onTap;
  const _Board({
    required this.state,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final board = state.board;
    if (board == null) return const SizedBox.shrink();
    final n = state.n;
    final called = state.called.toSet();
    final (:hit, :inLine) = completedCells(board, called, n);
    final last = state.last;
    final myTurn = state.myTurn;
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 5.0;
        final cell = (box.maxWidth - gap * (n - 1)) / n;
        Widget cellAt(int i) => _Cell(
          size: cell,
          value: board[i],
          hit: hit[i],
          inLine: inLine[i],
          last: board[i] == last,
          sel: board[i] == selected,
          myTurn: myTurn,
          onTap: () => onTap(board[i]),
        );
        return Column(
          children: [
            for (var r = 0; r < n; r++)
              Padding(
                padding: EdgeInsets.only(top: r == 0 ? 0 : gap),
                child: Row(
                  children: [
                    for (var c = 0; c < n; c++) ...[
                      if (c > 0) const SizedBox(width: gap),
                      Expanded(
                        child: AspectRatio(
                          aspectRatio: 1,
                          child: cellAt(r * n + c),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Cell extends StatelessWidget {
  final double size;
  final int value;
  final bool hit, inLine, last, sel, myTurn;
  final VoidCallback onTap;
  const _Cell({
    required this.size,
    required this.value,
    required this.hit,
    required this.inLine,
    required this.last,
    required this.sel,
    required this.myTurn,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    Color bg, fg;
    if (sel) {
      bg = C.accent;
      fg = C.accentInk;
    } else if (inLine) {
      bg = C.hit;
      fg = Colors.white;
    } else if (hit) {
      bg = C.cellHit;
      fg = C.cellHitInk;
    } else {
      bg = myTurn ? C.cellMyTurn : C.panel2;
      fg = C.ink;
    }
    return AnimatedScale(
      scale: sel ? 1.06 : 1,
      duration: const Duration(milliseconds: 150),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(9),
            border: last ? Border.all(color: Colors.white, width: 3) : null,
          ),
          child: CustomPaint(
            painter: hit ? _StrikePainter(fg) : null,
            child: Center(
              child: Text(
                '$value',
                style: TextStyle(
                  color: fg,
                  fontWeight: FontWeight.w800,
                  fontSize: size * 0.38,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The diagonal "crossed out" line from the web client's .cell.hit::after.
class _StrikePainter extends CustomPainter {
  final Color color;
  _StrikePainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final len = size.width * 0.72;
    final angle = -35 * math.pi / 180;
    final c = size.center(Offset.zero);
    final d = Offset(math.cos(angle), math.sin(angle)) * (len / 2);
    canvas.drawLine(
      c - d,
      c + d,
      Paint()
        ..color = color
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_StrikePainter old) => old.color != color;
}

/// Countdown for the current turn. Re-syncs with the server on each new turn
/// (or if it drifts), and animates smoothly between polls.
class _TurnTimer extends StatefulWidget {
  final String turnKey, name;
  final double left;
  final int total;
  final bool mine;
  const _TurnTimer({
    required this.turnKey,
    required this.left,
    required this.total,
    required this.mine,
    required this.name,
  });

  @override
  State<_TurnTimer> createState() => _TurnTimerState();
}

class _TurnTimerState extends State<_TurnTimer>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _now = Duration.zero; // ticker time (follows fake time in tests)
  Duration _deadline = Duration.zero;
  int _lastBuild = -1;
  bool _buzzed = false;

  @override
  void initState() {
    super.initState();
    _sync(force: true);
    _ticker = createTicker((elapsed) {
      _now = elapsed;
      // Rebuild ~10x a second for the bar, not every frame.
      final slot = elapsed.inMilliseconds ~/ 100;
      if (slot != _lastBuild) {
        _lastBuild = slot;
        setState(() {});
      }
    })..start();
  }

  double get _left => math.max(0, (_deadline - _now).inMilliseconds) / 1000;

  @override
  void didUpdateWidget(_TurnTimer old) {
    super.didUpdateWidget(old);
    _sync(force: old.turnKey != widget.turnKey);
  }

  void _sync({required bool force}) {
    final d = _now + Duration(milliseconds: (widget.left * 1000).round());
    if (force) _buzzed = false;
    if (force || (d - _deadline).inMilliseconds.abs() > 700) _deadline = d;
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = _left;
    final secs = left.ceil();
    final low = left <= 3;
    if (widget.mine && low && left > 0 && !_buzzed) {
      _buzzed = true;
      HapticFeedback.mediumImpact();
    }
    final color = low ? C.hit : C.accent;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: (left / widget.total).clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: C.panel2,
              color: color,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            left <= 0
                ? "Time's up! Picking a random number…"
                : widget.mine
                ? '${secs}s left to pick'
                : '${widget.name} has ${secs}s',
            style: TextStyle(fontSize: 12, color: low ? C.hit : C.muted),
          ),
        ],
      ),
    );
  }
}

/// "Teacher's coming!" — buzzes the current player's phone to hurry them up.
class _BuzzButton extends StatelessWidget {
  final String name;
  final VoidCallback onTap;
  const _BuzzButton({required this.name, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: "Teacher's coming! Buzz $name's phone to hurry them up",
      child: Padding(
        padding: const EdgeInsets.only(left: 6, right: 6),
        child: Material(
          color: C.hit,
          borderRadius: BorderRadius.circular(99),
          child: InkWell(
            borderRadius: BorderRadius.circular(99),
            onTap: onTap,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              child: Text(
                '👩‍🏫 Buzz',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shakes its child sideways whenever [trigger] changes (when you're buzzed).
class _Shake extends StatefulWidget {
  final int trigger;
  final Widget child;
  const _Shake({required this.trigger, required this.child});
  @override
  State<_Shake> createState() => _ShakeState();
}

class _ShakeState extends State<_Shake> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
  );

  @override
  void didUpdateWidget(_Shake old) {
    super.didUpdateWidget(old);
    if (widget.trigger != old.trigger) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) => Transform.translate(
        offset: Offset(
          math.sin(_c.value * math.pi * 8) * 8 * (1 - _c.value),
          0,
        ),
        child: child,
      ),
      child: widget.child,
    );
  }
}
