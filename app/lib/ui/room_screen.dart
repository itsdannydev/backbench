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
  int _size = 3, _win = 3, _rounds = 2; // tic-tac-toe
  bool _dirty = false;
  Timer? _applyTimer;
  List<TourEntry>? _queue; // tournament queue as the host last edited it
  bool _queueBusy = false;
  int _urlIndex = 0;

  int get _wordLen => _word.text.replaceAll(RegExp(r'\s'), '').runes.length;

  /// Settings apply as soon as they change. Quick taps are batched, and a
  /// Bingo grid/word change waits until the word fits the grid.
  void _change(VoidCallback f) {
    setState(() {
      _dirty = true;
      f();
    });
    _applyTimer?.cancel();
    _applyTimer = Timer(const Duration(milliseconds: 400), _applySettings);
  }

  Future<void> _applySettings() async {
    final st = room.state;
    if (st == null || !st.isHost || st.phase != 'lobby') return;
    final g = st.game == 'championship' ? st.champ?.game : st.game;
    final bingo = g == 'bingo';
    final ttt = g == 'tictactoe';
    final wordOk = _wordLen == _n;
    final body = <String, dynamic>{
      if (bingo && wordOk) ...{'n': _n, 'word': _word.text},
      if (ttt) ...{'size': _size, 'win': _win, 'rounds': _rounds},
      if (st.maxLimit > 2) 'max': _max.clamp(2, st.maxLimit),
      if (st.game != 'tournament') 'turn_time': _turn,
    };
    await room.act('/api/settings', body);
    // Pick up the server's values again (also undoes a rejected change),
    // unless the word is still being typed.
    if (mounted && (!bingo || wordOk)) setState(() => _dirty = false);
  }

  @override
  void dispose() {
    _guess.dispose();
    _applyTimer?.cancel();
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
          final live = room.state;
          if (live == null) return _connecting();
          if (live.isWaiting) return _waitingRoom(live);
          // My own results stay up until I tap "Back to room".
          final st = room.shown ?? live;
          final Widget page = st.phase == 'lobby' || st.phase == 'starting'
              ? _lobby(st)
              : st.champ?.running == true
              ? _champPage(st)
              : _gamePage(st, live);
          if (live.phase != 'starting') return page;
          return Stack(
            children: [
              page,
              _StartingPopup(state: live, room: room),
            ],
          );
        },
      ),
    );
  }

  Widget _gamePage(GameState st, GameState live) {
    final Widget game = switch (st.game) {
      'tictactoe' when st.ttt != null => _tttGame(st),
      'bingo' || null => _game(st),
      _ => _unknownGame(st),
    };
    return Stack(
      children: [
        _Shake(trigger: room.buzzed, child: game),
        if (st.phase == 'over' && !room.overDismissed)
          st.tour?.running == true
              ? _TourResults(
                  key: ValueKey('tour-${st.tour!.index}'),
                  state: st,
                  live: live,
                  room: room,
                  onLeave: _leave,
                  gameResult: st.game == 'tictactoe' ? _tttResult(st) : null,
                )
              : _results(st),
      ],
    );
  }

  Widget _header() => Row(
    children: [
      Expanded(
        // BINGO inside Bingo rooms, the app name everywhere else.
        child: switch (room.state?.game) {
          'bingo' => const Logo(),
          _ => const BrandLogo(),
        },
      ),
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
      if (room.state?.tour?.running == true && !room.state!.isWaiting) ...[
        const SizedBox(width: 2),
        IconButton(
          tooltip: 'Leaderboard',
          onPressed: _showLeaderboard,
          icon: const Icon(Icons.emoji_events_outlined, size: 22),
          color: C.accent,
          visualDensity: VisualDensity.compact,
        ),
      ],
      if (room.state?.champ?.running == true) ...[
        const SizedBox(width: 2),
        IconButton(
          tooltip: 'Bracket',
          onPressed: _showBracket,
          icon: const Icon(Icons.account_tree_outlined, size: 22),
          color: C.accent,
          visualDensity: VisualDensity.compact,
        ),
      ],
      if (room.state?.isHost == true && !room.state!.isWaiting) ...[
        const SizedBox(width: 2),
        _RequestsBell(state: room.state!, room: room),
      ],
      if (room.state != null) ...[
        const SizedBox(width: 2),
        IconButton(
          tooltip: 'Leave room',
          onPressed: _leave,
          icon: const Icon(Icons.logout, size: 22),
          color: C.muted,
          visualDensity: VisualDensity.compact,
        ),
      ],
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
      final t = st.ttt;
      if (t != null) {
        _size = t.size;
        _win = t.win;
        _rounds = t.rounds;
      }
    }
    final enough = st.players.length >= 2;
    final champ = st.game == 'championship' ? st.champ : null;
    // The game whose settings show: the room's, or the championship's.
    final playGame = champ != null ? champ.game : st.game;
    final bingo = playGame == 'bingo';
    final ttt = playGame == 'tictactoe' ? st.ttt : null;
    final tour = st.game == 'tournament' ? st.tour : null;
    if (!_queueBusy) _queue = tour?.queue;
    return PageBody(
      bottom: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isHost)
            BigButton(
              tour != null
                  ? 'Start tournament'
                  : champ != null
                  ? 'Start championship'
                  : 'Start game',
              onPressed:
                  enough &&
                      st.game != null &&
                      (tour == null || tour.queue.isNotEmpty) &&
                      (champ == null || champ.game != null)
                  ? () => room.act('/api/start')
                  : null,
            ),
          Padding(
            padding: EdgeInsets.only(top: isHost ? 6 : 2),
            child: Text(
              isHost
                  ? (st.game == null
                        ? 'Choose a game first.'
                        : !enough
                        ? 'Need at least 2 players.'
                        : tour != null && tour.queue.isEmpty
                        ? 'Add a game first.'
                        : tour != null
                        ? 'The games are played in this order.'
                        : champ != null && champ.game == null
                        ? 'Choose the game for the matches.'
                        : champ != null
                        ? 'Players are drawn into a random bracket.'
                        : ttt != null
                        ? 'Who starts round 1 is random. Then you take turns.'
                        : 'Turn order is shuffled when you start.')
                  : st.game == null
                  ? 'Waiting for the host to choose a game…'
                  : 'Waiting for the host to start…',
              textAlign: TextAlign.center,
              style: const TextStyle(color: C.muted, fontSize: 13),
            ),
          ),
        ],
      ),
      children: [
        _header(),
        _shareCard(st),
        _gameCard(st),
        Section(
          title: 'Settings',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (ttt != null)
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '${ttt.size}×${ttt.size}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const TextSpan(text: ' grid · '),
                      TextSpan(
                        text: '${ttt.win} in a row',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const TextSpan(text: ' · '),
                      TextSpan(
                        text: '${ttt.rounds} rounds',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const TextSpan(text: ' · '),
                      TextSpan(
                        text: '${st.turnTime}s',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const TextSpan(text: ' per turn'),
                    ],
                  ),
                ),
              if (champ != null) ...[
                _champGameRow(st),
                const SizedBox(height: 10),
              ],
              if (!bingo && ttt == null)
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
              if (tour != null) ...[const SizedBox(height: 12), _tourQueue(st)],
              if (isHost) ...[
                if (bingo) ...[
                  const SizedBox(height: 12),
                  GridWordFields(
                    n: _n,
                    word: _word,
                    wordFocus: _wordFocus,
                    onN: (v) => _change(() {
                      _n = v;
                      GridWordFields.applyN(v, _word);
                    }),
                    onWordChanged: () => _change(() {}),
                  ),
                  if (_wordLen != _n)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'Grid and word apply once the word has $_n letters.',
                        style: const TextStyle(fontSize: 12, color: C.hit),
                      ),
                    ),
                ],
                if (ttt != null) ...[
                  const SizedBox(height: 12),
                  TttFields(
                    size: _size,
                    win: _win,
                    rounds: _rounds,
                    onChanged: (size, win, rounds) => _change(() {
                      _size = size;
                      _win = win;
                      _rounds = rounds;
                    }),
                  ),
                ],
                const SizedBox(height: 12),
                MaxPlayersField(
                  value: _max.clamp(2, st.maxLimit),
                  limit: st.maxLimit,
                  onChanged: (v) => _change(() => _max = v),
                ),
                if (bingo || ttt != null) ...[
                  const SizedBox(height: 12),
                  TurnTimeField(
                    value: _turn,
                    hint: ttt != null
                        ? "If a player doesn't move in time, a random cell is "
                              'played for them.'
                        : "If a player doesn't pick in time, a random number "
                              'is called for them.',
                    onChanged: (v) => _change(() => _turn = v),
                  ),
                ],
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
      ],
    );
  }

  /// Which game the room plays. The host taps it to choose.
  Widget _gameCard(GameState st) {
    final g = gameById(st.game);
    final isHost = st.isHost;
    final unknown = g == null && st.game != null;
    final title = unknown
        ? 'Unknown game'
        : g?.name ?? (isHost ? 'Choose game' : 'No game yet');
    final sub = unknown
        ? 'Update Backbench to play this game'
        : g == null
        ? (isHost ? 'Tap to pick what to play' : 'The host is choosing…')
        : g.id == 'championship'
        ? 'Knockout · up to 8 players${isHost ? ' · tap to change' : ''}'
        : g.id == 'tournament'
        ? '${st.tour?.queue.length ?? 0} '
              '${st.tour?.queue.length == 1 ? 'game' : 'games'}'
              '${isHost ? ' · tap to change' : ''}'
        : (isHost ? 'Tap to change · ${g.players}' : g.blurb);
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
                  final id = await pickGame(
                    context,
                    st.game,
                    players: st.activePlayers.length,
                  );
                  if (id != null && id != room.state?.game) {
                    await room.act('/api/game', {'game': id});
                  }
                },
                child: Padding(padding: const EdgeInsets.all(10), child: row),
              ),
            ),
    );
  }

  /// Championship: which game every match plays. The host taps to choose.
  Widget _champGameRow(GameState st) {
    final c = st.champ!;
    final g = gameById(c.game);
    final row = Row(
      children: [
        GameIcon(c.game, size: 40),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                g == null ? 'Game for the matches' : 'Every match: ${g.name}',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              Text(
                g == null
                    ? (st.isHost ? 'Tap to choose' : 'The host is choosing…')
                    : 'Players go 1v1; winners go through.',
                style: const TextStyle(color: C.muted, fontSize: 12.5),
              ),
            ],
          ),
        ),
        if (st.isHost) const Icon(Icons.chevron_right, color: C.muted),
      ],
    );
    if (!st.isHost) return row;
    return Material(
      color: C.panel2,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          final id = await pickGame(
            context,
            c.game,
            withTournament: false,
            title: 'Game for the matches',
          );
          if (id != null && id != room.state?.champ?.game) {
            await room.act('/api/champ', {'game': id});
          }
        },
        child: Padding(padding: const EdgeInsets.all(10), child: row),
      ),
    );
  }

  // ----------------------------------------------------------- championship

  String _nameOf(GameState st, String? id) =>
      st.players.where((p) => p.id == id).firstOrNull?.name ?? '—';

  Widget _champPage(GameState st) {
    final c = st.champ!;
    if (st.phase == 'playing') {
      final mine = c.myMatch;
      final match = st.match;
      if (match != null && mine != null) {
        final top = _matchStrip(
          '${c.roundName(mine)} · vs ${_nameOf(st, mine.opponentOf(st.me))}',
        );
        return _Shake(
          trigger: room.buzzed,
          child: match.game == 'tictactoe' && match.ttt != null
              ? _tttGame(match, top: top)
              : _game(match, top: top),
        );
      }
      if (mine != null && mine.state == 'tiebreak') {
        return _tieBreakPage(st, mine);
      }
      final w = st.watch;
      final wm = c.watching == null
          ? null
          : c.matches.where((m) => m.id == c.watching).firstOrNull;
      if (w != null && wm != null) return _watchPage(st, w, wm);
    }
    return _champLobby(st);
  }

  /// A strip under the header: what you're looking at, plus extras.
  Widget _matchStrip(String text, {List<Widget> actions = const []}) =>
      Container(
        margin: const EdgeInsets.only(top: 6, bottom: 2),
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        decoration: BoxDecoration(
          color: C.panel2,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            const Icon(Icons.account_tree_outlined, size: 16, color: C.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                maxLines: 2, // "Watching Ann vs Bob · Ann's board" is long
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            ...actions,
          ],
        ),
      );

  Widget _watchPage(GameState st, GameState w, ChampMatchView m) {
    final c = st.champ!;
    final names = '${_nameOf(st, m.a)} vs ${_nameOf(st, m.b)}';
    final top = _matchStrip(
      w.game == 'bingo'
          ? "Watching $names · ${_nameOf(st, c.watchSide)}'s board"
          : 'Watching $names · ${c.roundName(m)}',
      actions: [
        if (w.game == 'bingo')
          IconButton(
            tooltip:
                "Show ${_nameOf(st, c.watchSide == m.a ? m.b : m.a)}'s "
                'board',
            onPressed: () => room.act('/api/watch', {
              'match': m.id,
              'side': c.watchSide == m.a ? m.b : m.a,
            }),
            icon: const Icon(Icons.swap_horiz, size: 20),
            color: C.accent,
            visualDensity: VisualDensity.compact,
          ),
        TextButton(
          onPressed: () => room.act('/api/watch', {'match': null}),
          child: const Text('Stop'),
        ),
      ],
    );
    return w.game == 'tictactoe' && w.ttt != null
        ? _tttGame(w, top: top)
        : _game(w, top: top);
  }

  final _guess = TextEditingController();

  Widget _tieBreakPage(GameState st, ChampMatchView m) {
    final tb = m.tb;
    final other = m.opponentOf(st.me);
    final otherName = _nameOf(st, other);
    final mineGuess = tb?.mine;
    final last = tb?.lastSecret;
    String? lastText;
    if (tb != null && last != null) {
      final g1 = tb.lastGuesses[st.me], g2 = tb.lastGuesses[other];
      lastText =
          'Last try: the number was $last. '
          'You ${g1 ?? 'didn\'t guess'}, $otherName ${g2 ?? 'didn\'t guess'}'
          ' - still level, so again!';
    }
    Future<void> send() async {
      final v = int.tryParse(_guess.text.trim());
      if (v == null || v < 1 || v > 1000) {
        toast('Guess a number from 1 to 1000.');
        return;
      }
      if (await room.act('/api/guess', {'guess': v})) _guess.clear();
    }

    return PageBody(
      children: [
        _header(),
        _matchStrip('${st.champ!.roundName(m)} · vs $otherName'),
        Section(
          title: 'Tie-break',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                "You and $otherName are level. There's a secret number from "
                '1 to 1000: the closest guess wins.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15),
              ),
              const SizedBox(height: 14),
              Center(
                child: _Countdown(
                  key: ValueKey('tb-${tb?.round}'),
                  seconds: tb?.left ?? 0,
                  total: 5,
                ),
              ),
              const SizedBox(height: 14),
              if (mineGuess == null) ...[
                TextField(
                  controller: _guess,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                  ),
                  decoration: const InputDecoration(hintText: '1 – 1000'),
                  onSubmitted: (_) => send(),
                ),
                const SizedBox(height: 10),
                BigButton('Guess', onPressed: send),
              ] else
                Text(
                  'Your guess: $mineGuess · '
                  '${tb!.guessed.contains(other) ? 'revealing…' : 'waiting for $otherName…'}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              if (mineGuess == null && tb!.guessed.contains(other))
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '$otherName has guessed.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: C.muted, fontSize: 13),
                  ),
                ),
              if (lastText != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    lastText,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: C.muted, fontSize: 13),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// Bracket, what's next for me, and the matches I can watch.
  Widget _champLobby(GameState st) {
    final c = st.champ!;
    final live = [
      for (final m in c.matches)
        if (m.live && !m.has(st.me)) m,
    ];
    return PageBody(
      bottom: c.done || c.ended
          ? BigButton('Back to room', onPressed: () => room.act('/api/restart'))
          : st.isHost
          ? BigButton(
              'End championship',
              ghost: true,
              onPressed: () async {
                if (await confirm(
                  context,
                  'End the championship for everyone?',
                )) {
                  await room.act('/api/restart');
                }
              },
            )
          : null,
      children: [
        _header(),
        _champStatus(st),
        Section(
          title: 'Bracket',
          child: _Bracket(
            champ: c,
            names: {for (final p in st.players) p.id: p.name},
            me: st.me,
            onWatch: _watchMatch,
          ),
        ),
        if (live.isNotEmpty)
          Section(
            title: 'Live matches',
            child: Column(
              children: [
                for (final (i, m) in live.indexed)
                  _PlayerRow(
                    divider: i > 0,
                    name:
                        '${_nameOf(st, m.a)} vs ${_nameOf(st, m.b)}'
                        ' · ${c.roundName(m)}',
                    you: false,
                    trailing: [
                      if (m.state == 'tiebreak') const Tag('tie-break'),
                      TextButton(
                        onPressed: () => _watchMatch(m.id),
                        child: const Text('Watch'),
                      ),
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
              for (final (i, l) in st.log.reversed.take(6).indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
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
      ],
    );
  }

  Future<void> _watchMatch(int id) async {
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
    await room.act('/api/watch', {'match': id});
  }

  /// The card at the top of the championship screen.
  Widget _champStatus(GameState st) {
    final c = st.champ!;
    Widget card(List<Widget> children) => Section(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: children,
      ),
    );
    const big = TextStyle(fontSize: 20, fontWeight: FontWeight.w900);
    const muted = TextStyle(color: C.muted, fontSize: 13.5);
    if (c.ended) {
      return card([
        const Text('Championship ended', style: big),
        const SizedBox(height: 4),
        const Text(
          'The host ended the championship. The bracket shows where it stopped.',
          textAlign: TextAlign.center,
          style: muted,
        ),
      ]);
    }
    if (c.done) {
      final f = c.finalMatch, t3 = c.thirdMatch;
      Widget place(String label, String? id, {bool first = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('$label  ', style: muted),
            Flexible(
              child: Text(
                _nameOf(st, id),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: first ? 22 : 16,
                  fontWeight: FontWeight.w900,
                  color: first ? C.accent : C.ink,
                ),
              ),
            ),
          ],
        ),
      );
      final champId = f?.winner;
      return card([
        const Icon(Icons.emoji_events, color: C.accent, size: 44),
        Text(
          champId == null
              ? 'Championship over'
              : champId == st.me
              ? 'You are the champion!'
              : '${_nameOf(st, champId)} is the champion!',
          textAlign: TextAlign.center,
          style: big,
        ),
        const SizedBox(height: 10),
        place('Champion', champId, first: true),
        if (f?.loser != null) place('Runner-up', f!.loser),
        if (t3?.winner != null) place('3rd place', t3!.winner),
      ]);
    }
    final mine = c.myMatch;
    final last = c.lastDoneOf(st.me);
    String? lastLine;
    if (last != null) {
      final other = _nameOf(st, last.opponentOf(st.me));
      final score = last.score.isEmpty ? '' : ' ${last.winnerScore}';
      lastLine = last.how == 'dropped'
          ? 'You and $other both lost connection.'
          : last.winner == st.me
          ? (last.how == 'left' || last.how == 'walkover'
                ? '$other is out - you go through.'
                : 'You beat $other$score'
                      '${last.how == 'tiebreak' ? ' on the tie-break' : ''}.')
          : '$other beat you$score'
                '${last.how == 'tiebreak' ? ' on the tie-break' : ''}.';
    }
    if (mine == null) {
      return card([
        const Text("You're out", style: big),
        const SizedBox(height: 4),
        Text(
          '${lastLine ?? ''} Watch the other matches below.'.trim(),
          textAlign: TextAlign.center,
          style: muted,
        ),
      ]);
    }
    final otherId = mine.opponentOf(st.me);
    final known = mine.aKnown && mine.bKnown;
    String opponent() {
      if (known) return 'vs ${_nameOf(st, otherId)}';
      // Opponent not decided yet: name the match they come from.
      final side = mine.a == st.me && mine.aKnown ? 1 : 0;
      final from = mine.third
          ? c.at(c.rounds - 2, side)
          : c.at(mine.round - 1, mine.slot * 2 + side);
      if (from == null) return 'Opponent to be decided';
      return 'vs the ${mine.third ? 'loser' : 'winner'} of '
          '${_nameOf(st, from.a)} and ${_nameOf(st, from.b)}';
    }

    return card([
      Text(
        mine.third
            ? 'Your 3rd-place match'
            : 'Your ${c.roundName(mine).toLowerCase()}',
        style: muted,
      ),
      const SizedBox(height: 2),
      Text(opponent(), textAlign: TextAlign.center, style: big),
      if (mine.state == 'ready' && mine.startLeft != null) ...[
        const SizedBox(height: 12),
        _Countdown(
          key: ValueKey('ready-${mine.id}'),
          seconds: mine.startLeft!,
          label: (s) => 'Match starting in ${s}s',
        ),
        const SizedBox(height: 10),
        if (mine.go.contains(st.me))
          const Text('Waiting for opponent to join…', style: muted)
        else
          BigButton('Start now', onPressed: () => room.act('/api/go')),
      ] else if (!known) ...[
        const SizedBox(height: 6),
        const Text(
          'Watch a live match while you wait.',
          textAlign: TextAlign.center,
          style: muted,
        ),
      ],
      if (lastLine != null) ...[
        const SizedBox(height: 8),
        Text(lastLine, textAlign: TextAlign.center, style: muted),
      ],
    ]);
  }

  void _showBracket() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: C.panel,
      isScrollControlled: true,
      builder: (c) => ListenableBuilder(
        listenable: room,
        builder: (c, _) {
          final st = room.state;
          final ch = st?.champ;
          if (st == null || ch == null || !ch.running) {
            return const SizedBox(height: 80);
          }
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Bracket',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 12),
                  _Bracket(
                    champ: ch,
                    names: {for (final p in st.players) p.id: p.name},
                    me: st.me,
                    onWatch: _watchMatch,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Tap a live match to watch it.',
                    style: TextStyle(color: C.muted, fontSize: 12.5),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------ tournament

  Future<void> _setQueue(List<TourEntry> q) async {
    setState(() {
      _queue = q;
      _queueBusy = true;
    });
    await room.act('/api/tour', {
      'queue': [for (final e in q) e.toJson()],
    });
    if (mounted) setState(() => _queueBusy = false);
  }

  static final _ids = math.Random();

  Future<void> _addTourGame(GameState st) async {
    final id = await pickGame(
      context,
      null,
      players: st.activePlayers.length,
      withTournament: false,
      title: 'Add a game',
    );
    if (id == null) return;
    final e = TourEntry(
      id: _ids.nextInt(1 << 24).toRadixString(16),
      game: id,
      turnTime: id == 'tictactoe' ? 20 : 10,
    );
    await _setQueue([...?_queue, e]);
  }

  /// The tournament's games, in order. The host can reorder them by
  /// dragging, open each one's settings, and add more.
  Widget _tourQueue(GameState st) {
    final q = (st.isHost ? _queue : null) ?? st.tour?.queue ?? const [];
    Widget row(int i, {required bool edit}) {
      final e = q[i];
      return Container(
        key: ValueKey(e.id),
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(8, 8, 2, 8),
        decoration: BoxDecoration(
          color: C.panel2,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            GameIcon(e.game, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    gameById(e.game)?.name ?? 'Unknown game',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    e.summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: C.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            if (edit) ...[
              IconButton(
                tooltip: 'Game settings',
                onPressed: () => _editTourGame(st, i),
                icon: const Icon(Icons.settings, size: 20),
                color: C.muted,
                visualDensity: VisualDensity.compact,
              ),
              IconButton(
                tooltip: 'Remove game',
                onPressed: () => _setQueue([
                  for (final x in q)
                    if (x.id != e.id) x,
                ]),
                icon: const Icon(Icons.close, size: 20),
                color: C.muted,
                visualDensity: VisualDensity.compact,
              ),
              ReorderableDragStartListener(
                index: i,
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Icon(Icons.drag_handle, color: C.muted),
                ),
              ),
            ],
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const FieldLabel('Games, in order'),
        if (q.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              st.isHost
                  ? 'No games yet. Add the games to play.'
                  : 'The host is adding games…',
              style: const TextStyle(color: C.muted, fontSize: 13),
            ),
          ),
        if (st.isHost)
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: q.length,
            proxyDecorator: (child, _, _) =>
                Material(color: Colors.transparent, child: child),
            onReorderItem: (from, to) {
              final list = [...q];
              list.insert(to, list.removeAt(from));
              _setQueue(list);
            },
            itemBuilder: (c, i) => row(i, edit: true),
          )
        else
          for (var i = 0; i < q.length; i++) row(i, edit: false),
        if (st.isHost)
          OutlinedButton.icon(
            onPressed: q.length >= 20 ? null : () => _addTourGame(st),
            icon: const Icon(Icons.add),
            label: const Text('Add game'),
            style: OutlinedButton.styleFrom(
              foregroundColor: C.accent,
              side: const BorderSide(color: C.edge),
              padding: const EdgeInsets.symmetric(vertical: 12),
            ),
          ),
        const SizedBox(height: 10),
        const Text(
          'Points each game: 1st 10 · 2nd 7 · 3rd 5 · 4th 2 · after that 2, '
          'but last place gets 0 (from 5 players).',
          style: TextStyle(color: C.muted, fontSize: 12),
        ),
      ],
    );
  }

  /// Settings sheet for one queued game, with "Remove".
  Future<void> _editTourGame(GameState st, int i) async {
    final q = _queue ?? st.tour?.queue ?? const [];
    if (i >= q.length) return;
    var e = q[i];
    final word = TextEditingController(text: e.word);
    final focus = FocusNode();
    final result = await showModalBottomSheet<Object>(
      context: context,
      backgroundColor: C.panel,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, setSheet) {
          final len = word.text.replaceAll(RegExp(r'\s'), '').runes.length;
          final wordOk = e.game != 'bingo' || len == e.n;
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(c).viewInsets.bottom,
            ),
            child: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        GameIcon(e.game, size: 40),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Game ${i + 1}: ${gameById(e.game)?.name ?? e.game}',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    if (e.game == 'bingo') ...[
                      GridWordFields(
                        n: e.n,
                        word: word,
                        wordFocus: focus,
                        onN: (v) => setSheet(() {
                          e = e.copyWith(n: v);
                          GridWordFields.applyN(v, word);
                        }),
                        onWordChanged: () => setSheet(() {}),
                      ),
                      if (!wordOk)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'The word needs ${e.n} letters.',
                            style: const TextStyle(fontSize: 12, color: C.hit),
                          ),
                        ),
                    ],
                    if (e.game == 'tictactoe')
                      TttFields(
                        size: e.size,
                        win: e.win,
                        rounds: e.rounds,
                        onChanged: (size, win, rounds) => setSheet(
                          () => e = e.copyWith(
                            size: size,
                            win: win,
                            rounds: rounds,
                          ),
                        ),
                      ),
                    const SizedBox(height: 12),
                    TurnTimeField(
                      value: e.turnTime,
                      hint: e.game == 'tictactoe'
                          ? "If a player doesn't move in time, a random cell "
                                'is played for them.'
                          : "If a player doesn't pick in time, a random "
                                'number is called for them.',
                      onChanged: (v) =>
                          setSheet(() => e = e.copyWith(turnTime: v)),
                    ),
                    const SizedBox(height: 18),
                    BigButton(
                      'Done',
                      onPressed: wordOk
                          ? () => Navigator.pop(
                              c,
                              e.copyWith(
                                word: word.text
                                    .replaceAll(RegExp(r'\s'), '')
                                    .toUpperCase(),
                              ),
                            )
                          : null,
                    ),
                    const SizedBox(height: 4),
                    TextButton.icon(
                      onPressed: () => Navigator.pop(c, 'remove'),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('Remove from tournament'),
                      style: TextButton.styleFrom(foregroundColor: C.hit),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    word.dispose();
    focus.dispose();
    if (!mounted || result == null) return;
    final now = _queue ?? q;
    final at = now.indexWhere((x) => x.id == e.id);
    if (at < 0) return;
    await _setQueue([
      for (final (j, x) in now.indexed)
        if (j != at) x else if (result is TourEntry) result,
    ]);
  }

  void _showLeaderboard() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: C.panel,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => ListenableBuilder(
        listenable: room,
        builder: (c, _) {
          final st = room.state;
          final t = st?.tour;
          if (st == null || t == null || !t.running) {
            return const SizedBox(height: 80);
          }
          final cur = t.current;
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionTitle('Leaderboard'),
                  const SizedBox(height: 4),
                  Text(
                    t.done
                        ? 'Tournament over'
                        : 'Game ${t.index + 1} of ${t.queue.length}'
                              '${cur == null ? '' : ' · ${gameById(cur.game)?.name ?? cur.game}'}',
                    style: const TextStyle(color: C.muted, fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  for (final (i, (place, x)) in t.ranked.indexed)
                    _StandingRow(
                      place: place,
                      name: x.name,
                      you: x.id == st.me,
                      left: x.left,
                      divider: i > 0,
                      trailing: Text(
                        '${x.total} pts',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------ waiting room

  /// Shown to a player whose join request the host hasn't answered yet.
  Widget _waitingRoom(GameState st) {
    final host = st.players.where((p) => p.id == st.host).firstOrNull;
    final players = st.activePlayers;
    final champ = st.champ, tour = st.tour;
    // A championship of tic-tac-toe shows the matches' grid too.
    final ttt =
        st.game == 'tictactoe' || (champ != null && champ.game == 'tictactoe')
        ? st.ttt
        : null;
    final gameName = gameById(st.game)?.name;
    final sub = switch (st.phase) {
      'playing' when champ != null && champ.running =>
        'Championship in progress. You can join once it ends.',
      'playing' when tour != null && tour.running =>
        'Tournament in progress (game ${tour.index + 1} of '
            '${tour.queue.length}). You can join once it ends.',
      'playing' when ttt != null =>
        '$gameName in progress (round ${ttt.round} of ${ttt.rounds}).',
      'playing' =>
        'Game in progress (${st.called.length}/${st.n * st.n} '
            'called). You can join next round.',
      'over' => 'The game just finished.',
      _ when gameName != null => 'They\'re in the lobby. Game: $gameName.',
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
                    if (ttt != null)
                      stat('${ttt.size}×${ttt.size}', '${ttt.win} in a row')
                    else if (st.game == null ||
                        (champ != null && champ.game == null))
                      stat('?', 'game not chosen yet')
                    else if (st.game == 'tournament' && tour != null)
                      stat('${tour.queue.length}', 'games queued')
                    else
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

  /// Compact invite row; the QR code and sharing live in a bottom sheet.
  Widget _shareCard(GameState st) {
    final urls = _shareUrls();
    final i = urls.isEmpty ? 0 : _urlIndex.clamp(0, urls.length - 1);
    final url = urls.isEmpty ? null : urls[i];
    return Section(
      title: 'Invite',
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Room code',
                  style: TextStyle(color: C.muted, fontSize: 12),
                ),
                Text(
                  st.code,
                  style: const TextStyle(
                    fontSize: 30,
                    height: 1.1,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 4,
                    color: C.accent,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                url == null
                    ? 'No network found. Turn on your hotspot or join a Wi-Fi.'
                    : url.replaceFirst('http://', ''),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: url == null ? C.hit : C.muted,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: url == null ? null : () => _showInvite(st),
              icon: const Icon(Icons.qr_code_2, size: 20),
              label: const Text(
                'Invite',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: C.accent,
                foregroundColor: C.accentInk,
                // Very narrow screens: a tighter button so the row fits.
                padding: box.maxWidth < 300
                    ? const EdgeInsets.symmetric(horizontal: 6)
                    : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Big code, address(es), QR code and the share button.
  void _showInvite(GameState st) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: C.panel,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, setSheet) {
          final urls = _shareUrls();
          if (urls.isEmpty) return const SizedBox(height: 120);
          final i = _urlIndex.clamp(0, urls.length - 1);
          final url = urls[i];
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                children: [
                  Text(
                    st.code,
                    style: const TextStyle(
                      fontSize: 64,
                      height: 1.1,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 8,
                      color: C.accent,
                    ),
                  ),
                  const Text(
                    'Friends open this in a browser or scan it:',
                    style: TextStyle(color: C.muted, fontSize: 13),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    url.replaceFirst('http://', ''),
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 17,
                    ),
                  ),
                  if (urls.length > 1)
                    TextButton(
                      onPressed: () {
                        setState(() => _urlIndex = (i + 1) % urls.length);
                        setSheet(() {});
                      },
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
                      size: 200,
                      padding: EdgeInsets.zero,
                      backgroundColor: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'App players also see this room under "Rooms nearby".',
                    style: TextStyle(color: C.muted, fontSize: 12),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: BigButton(
                      Platform.isAndroid ? 'Share invite' : 'Copy invite',
                      icon: Platform.isAndroid ? Icons.share : Icons.copy,
                      onPressed: () =>
                          shareInvite(url, st.code, gameById(st.game)?.name),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------------ game

  Widget _game(GameState st, {Widget? top}) {
    final me = st.mePlayer;
    final last = st.last;
    final myTurn = st.myTurn;
    return PageBody(
      children: [
        _header(),
        ?top,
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
        _banner(st, me, last, myTurn),
        if (st.phase == 'playing' && st.turnLeft != null)
          _TurnTimer(
            turnKey: '${st.turn}:${st.called.length}',
            left: st.turnLeft!,
            total: st.turnTime,
            mine: myTurn,
            name: st.turnPlayer?.name ?? '',
            timeUp: "Time's up! Picking a random number…",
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
                        (p.id != st.me || st.spectating))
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

  // ------------------------------------------------------------ tic-tac-toe

  String _tttResult(GameState st) {
    final ps = st.players;
    final winners = ps.where((p) => p.rank == 1).toList();
    if (winners.length == 1) {
      final w = winners.first;
      final others = ps.where((p) => p.id != w.id);
      final score = others.isEmpty ? '' : ' ${w.score}–${others.first.score}';
      return w.id == st.me ? 'You win$score!' : '${w.name} wins$score';
    }
    if (winners.length == 2) {
      return 'Draw ${winners[0].score}–${winners[1].score}';
    }
    return 'Game over';
  }

  Widget _tttGame(GameState st, {Widget? top}) {
    final t = st.ttt!;
    final myTurn = st.myTurn;
    final cells = t.cells ?? const <String?>[];
    final turnP = st.turnPlayer;
    final filled = cells.where((c) => c != null).length;
    final sel = room.selectedCell;
    return PageBody(
      children: [
        _header(),
        ?top,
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
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Round ${t.round} of ${t.rounds} · ${t.win} in a row',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: const TextStyle(color: C.muted, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
        _TttScores(state: st),
        _tttBanner(st),
        if (st.phase == 'playing' && st.turnLeft != null)
          _TurnTimer(
            turnKey: '${st.turn}:${t.round}:$filled',
            left: st.turnLeft!,
            total: st.turnTime,
            mine: myTurn,
            name: turnP?.name ?? '',
            timeUp: "Time's up! Playing a random cell…",
          ),
        _TttBoard(
          view: t,
          selected: sel,
          myTurn: myTurn,
          myMark: t.markOf(st.me),
          onTap: room.tapTttCell,
        ),
        if (myTurn)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: BigButton(
              sel == null
                  ? 'Tap a cell'
                  : 'Place ${t.markOf(st.me)} on ${_cellName(sel, t.size)}',
              onPressed: sel == null ? null : room.placeSelected,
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
                        (p.id != st.me || st.spectating))
                      _BuzzButton(name: p.name, onTap: room.buzzCurrent),
                    if (p.rank != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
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
      ],
    );
  }

  static String _cellName(int cell, int size) =>
      '${String.fromCharCode(65 + cell % size)}${cell ~/ size + 1}';

  Widget _tttBanner(GameState st) {
    final t = st.ttt!;
    var you = false;
    final List<InlineSpan> spans;
    String? sub;
    final turnP = st.turnPlayer;
    if (st.phase == 'over') {
      spans = [
        TextSpan(text: '${_tttResult(st)} · '),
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
    } else if (t.pause) {
      final line = t.line;
      final winner = line == null
          ? null
          : st.players
                .where((p) => t.markOf(p.id) == t.cells?[line.first])
                .firstOrNull;
      spans = [
        TextSpan(
          text: winner == null
              ? 'Round ${t.round} is a draw'
              : winner.id == st.me
              ? 'You win round ${t.round}!'
              : '${winner.name} wins round ${t.round}',
        ),
      ];
      sub = 'Next round starting…';
    } else if (st.myTurn) {
      you = true;
      spans = [TextSpan(text: 'Your turn — place your ${t.markOf(st.me)}')];
    } else if (turnP != null) {
      spans = [
        const TextSpan(text: 'Waiting for '),
        TextSpan(
          text: turnP.name,
          style: const TextStyle(fontWeight: FontWeight.w900),
        ),
        TextSpan(text: turnP.online ? '…' : ' (offline)…'),
      ];
    } else {
      spans = [const TextSpan(text: 'Waiting…')];
    }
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
            if (sub != null)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  sub,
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

  Widget _unknownGame(GameState st) => PageBody(
    children: [
      _header(),
      const SizedBox(height: 40),
      const Text(
        "This room is playing a game your version of Backbench doesn't have "
        'yet. Update the app to join in.',
        textAlign: TextAlign.center,
        style: TextStyle(color: C.muted),
      ),
      const SizedBox(height: 30),
      BigButton('Leave room', ghost: true, onPressed: _leave),
    ],
  );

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
                  if (st.game == 'tictactoe') ...[
                    const SizedBox(height: 6),
                    Text(
                      _tttResult(st),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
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
                          if (st.game == 'tictactoe')
                            Text(
                              '${p.score} ${p.score == 1 ? 'win' : 'wins'}',
                              style: const TextStyle(
                                color: C.muted,
                                fontSize: 14,
                              ),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 16),
                  BigButton(
                    st.isHost && st.waiting.isNotEmpty
                        ? 'Back to room (${st.waiting.length} waiting to join)'
                        : 'Back to room',
                    onPressed: () => room.act('/api/restart'),
                  ),
                  const SizedBox(height: 10),
                  BigButton(
                    st.game == 'tictactoe' ? 'See board' : 'See boards',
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
      child: LayoutBuilder(
        builder: (context, box) => Row(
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
            // On narrow phones the tags (offline, letters, Buzz...) can be wider
            // than the row: shrink them to fit rather than overflow.
            if (trailing.isNotEmpty)
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * 0.72),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: trailing,
                  ),
                ),
              ),
          ],
        ),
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
  final String turnKey, name, timeUp;
  final double left;
  final int total;
  final bool mine;
  const _TurnTimer({
    required this.turnKey,
    required this.left,
    required this.total,
    required this.mine,
    required this.name,
    required this.timeUp,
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
                ? widget.timeUp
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

// ------------------------------------------------------------ tic-tac-toe

/// X vs O scoreboard: both players, their mark this round and rounds won.
class _TttScores extends StatelessWidget {
  final GameState state;
  const _TttScores({required this.state});

  @override
  Widget build(BuildContext context) {
    final st = state;
    final t = st.ttt!;
    final ps = [...st.players]
      ..sort((a, b) => t.markOf(b.id).compareTo(t.markOf(a.id)));
    Widget side(PlayerView p) {
      final mark = t.markOf(p.id);
      final turn = p.id == st.turn;
      return Expanded(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
          decoration: BoxDecoration(
            color: C.panel,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: turn ? C.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            children: [
              _Mark(mark, size: 26),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  p.id == st.me ? '${p.name} (you)' : p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: turn ? FontWeight.w800 : FontWeight.w500,
                  ),
                ),
              ),
              Text(
                '${p.score}',
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w900,
                  color: C.accent,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 12),
      child: Column(
        children: [
          Row(
            children: [
              for (final (i, p) in ps.indexed) ...[
                if (i > 0) const SizedBox(width: 8),
                side(p),
              ],
            ],
          ),
          if (t.draws > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${t.draws} ${t.draws == 1 ? 'draw' : 'draws'}',
                style: const TextStyle(color: C.muted, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}

/// An X (yellow) or O (red), drawn rather than typed so it looks the same
/// on every phone.
class _Mark extends StatelessWidget {
  final String mark;
  final double size;
  final double opacity;
  final Color? color; // overrides the usual yellow X / red O
  const _Mark(this.mark, {required this.size, this.opacity = 1, this.color});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(painter: _MarkPainter(mark, opacity, color)),
  );
}

class _MarkPainter extends CustomPainter {
  final String mark;
  final double opacity;
  final Color? color;
  _MarkPainter(this.mark, this.opacity, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = size.center(Offset.zero);
    final w = math.max(2.0, s * 0.12);
    if (mark == 'X') {
      final p = Paint()
        ..color = (color ?? C.accent).withValues(alpha: opacity)
        ..strokeWidth = w
        ..strokeCap = StrokeCap.round;
      final d = s * 0.34;
      canvas.drawLine(c - Offset(d, d), c + Offset(d, d), p);
      canvas.drawLine(c - Offset(d, -d), c + Offset(d, -d), p);
    } else {
      canvas.drawCircle(
        c,
        s * 0.34,
        Paint()
          ..color = (color ?? C.hit).withValues(alpha: opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = w,
      );
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      old.mark != mark || old.opacity != opacity || old.color != color;
}

class _TttBoard extends StatelessWidget {
  final TttView view;
  final int? selected;
  final bool myTurn;
  final String myMark;
  final ValueChanged<int> onTap;
  const _TttBoard({
    required this.view,
    required this.selected,
    required this.myTurn,
    required this.myMark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cells = view.cells;
    if (cells == null) return const SizedBox.shrink();
    final n = view.size;
    final line = view.line?.toSet() ?? const <int>{};
    final gap = n > 5 ? 4.0 : 6.0;
    final decided = line.isNotEmpty;
    Widget cellBody(
      int i,
      String? mark,
      bool inLine,
      bool sel,
      BoxConstraints box,
      Color winBg,
      Color winInk,
    ) => GestureDetector(
      onTap: () => onTap(i),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          color: inLine
              ? winBg
              : sel || (myTurn && mark == null && !view.pause)
              ? C.cellMyTurn
              : C.panel2,
          borderRadius: BorderRadius.circular(n > 5 ? 7 : 10),
          border: sel
              ? Border.all(color: C.accent, width: 2.5)
              : i == view.last && !inLine
              ? Border.all(color: Colors.white, width: 2.5)
              : null,
          boxShadow: inLine
              ? [BoxShadow(color: winBg.withValues(alpha: 0.6), blurRadius: 14)]
              : null,
        ),
        child: Center(
          child: mark != null
              ? _Mark(
                  mark,
                  size: box.maxWidth * 0.7,
                  color: inLine ? winInk : null,
                )
              : sel
              ? _Mark(myMark, size: box.maxWidth * 0.7, opacity: 0.45)
              : null,
        ),
      ),
    );

    Widget cellAt(int i) {
      final mark = cells[i];
      final inLine = line.contains(i);
      final sel = i == selected && mark == null;
      // Winning cells are filled with the winner's colour and pop out;
      // everything else fades back so the line is obvious at a glance.
      final winBg = mark == 'X' ? C.accent : C.hit;
      final winInk = mark == 'X' ? C.accentInk : Colors.white;
      return LayoutBuilder(
        builder: (context, box) => AnimatedOpacity(
          duration: const Duration(milliseconds: 250),
          opacity: decided && !inLine ? 0.3 : 1,
          child: AnimatedScale(
            duration: const Duration(milliseconds: 250),
            scale: inLine ? 1.06 : 1,
            child: cellBody(i, mark, inLine, sel, box, winBg, winInk),
          ),
        ),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          children: [
            for (var r = 0; r < n; r++)
              Padding(
                padding: EdgeInsets.only(top: r == 0 ? 0 : gap),
                child: Row(
                  children: [
                    for (var c = 0; c < n; c++) ...[
                      if (c > 0) SizedBox(width: gap),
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
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ join requests

/// Bell in the host's header with the number of people asking to join.
/// Tapping it opens a dropdown with Accept / Decline for each request; the
/// list stays live while open.
class _RequestsBell extends StatelessWidget {
  final GameState state;
  final RoomController room;
  const _RequestsBell({required this.state, required this.room});

  @override
  Widget build(BuildContext context) {
    final st = state;
    final n = st.waiting.length;
    final inLobby = st.phase == 'lobby';
    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      style: MenuStyle(
        backgroundColor: const WidgetStatePropertyAll(C.panel),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: C.edge),
          ),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(12)),
      ),
      menuChildren: [
        SizedBox(
          width: 280,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                n == 0 ? 'No join requests' : 'Join requests ($n)',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                ),
              ),
              if (!inLobby && n > 0)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'You can let them in after this game.',
                    style: TextStyle(color: C.muted, fontSize: 12),
                  ),
                ),
              for (final (i, w) in st.waiting.indexed)
                Container(
                  margin: const EdgeInsets.only(top: 6),
                  padding: const EdgeInsets.only(top: 6),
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
                          style: const TextStyle(fontSize: 15),
                        ),
                      ),
                      if (!w.online) const Tag('offline', bad: true),
                      IconButton(
                        tooltip: 'Decline',
                        onPressed: () => room.act('/api/reject', {'id': w.id}),
                        icon: const Icon(Icons.close, size: 18),
                        color: C.muted,
                        visualDensity: VisualDensity.compact,
                      ),
                      FilledButton(
                        onPressed: inLobby
                            ? () => room.act('/api/accept', {'id': w.id})
                            : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: C.accent,
                          foregroundColor: C.accentInk,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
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
        ),
      ],
      builder: (context, controller, _) => IconButton(
        tooltip: n == 0 ? 'Join requests' : '$n waiting to join',
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        color: n > 0 ? C.accent : C.muted,
        visualDensity: VisualDensity.compact,
        icon: Badge(
          isLabelVisible: n > 0,
          label: Text('$n'),
          backgroundColor: C.hit,
          child: Icon(
            n > 0 ? Icons.notifications_active : Icons.notifications_none,
            size: 22,
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ tournament

class _StandingRow extends StatelessWidget {
  final int? place;
  final String name;
  final bool you, left, divider;
  final Widget trailing;
  const _StandingRow({
    required this.place,
    required this.name,
    required this.you,
    required this.left,
    required this.divider,
    required this.trailing,
  });

  @override
  Widget build(BuildContext context) => Container(
    height: _TourResults.rowHeight,
    decoration: BoxDecoration(
      border: divider ? const Border(top: BorderSide(color: C.panel2)) : null,
    ),
    child: Row(
      children: [
        SizedBox(
          width: 36,
          child: Text(
            place == null ? '–' : medal(place),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: (place ?? 99) <= 3 ? 22 : 15),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: name),
                if (you)
                  const TextSpan(
                    text: ' (you)',
                    style: TextStyle(color: C.muted),
                  ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 17),
          ),
        ),
        if (left) const Tag('left', bad: true),
        const SizedBox(width: 8),
        trailing,
      ],
    ),
  );
}

/// After each tournament game: first that game's places and points, then
/// the rows slide into the overall standings.
class _TourResults extends StatefulWidget {
  static const double rowHeight = 52;
  final GameState state; // the finished game (frozen until I go back)
  final GameState live; // the room right now
  final RoomController room;
  final VoidCallback onLeave;
  final String? gameResult; // e.g. "Match drawn 1–1" for tic-tac-toe
  const _TourResults({
    super.key,
    required this.state,
    required this.live,
    required this.room,
    required this.onLeave,
    this.gameResult,
  });

  @override
  State<_TourResults> createState() => _TourResultsState();
}

class _TourResultsState extends State<_TourResults> {
  bool overall = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => overall = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.state;
    final t = st.tour!;
    final room = widget.room;
    final cur = t.current;
    final gameName = gameById(cur?.game)?.name ?? 'Game';
    // This game's order: by place, players who left at the end.
    final byGame = [...t.standings]
      ..sort((a, b) => (a.place ?? 1 << 20).compareTo(b.place ?? 1 << 20));
    final ranked = t.ranked;
    final overallPos = {for (final (i, (_, x)) in ranked.indexed) x.id: i};
    final overallPlace = {for (final (p, x) in ranked) x.id: p};
    final gamePos = {for (final (i, x) in byGame.indexed) x.id: i};
    final top = ranked.isEmpty ? 0 : ranked.first.$2.total;
    final winners = [
      for (final (p, x) in ranked)
        if (p == 1) x.name,
    ];
    final next = t.index + 1 < t.queue.length ? t.queue[t.index + 1] : null;

    final String title, sub;
    if (!overall) {
      title = '$gameName results';
      sub = widget.gameResult ?? 'Game ${t.index + 1} of ${t.queue.length}';
    } else if (t.done) {
      title = winners.length == 1
          ? '${winners.first} wins the tournament!'
          : '${winners.join(' and ')} share the win!';
      sub = 'Final standings · $top pts';
    } else {
      title = 'Standings';
      sub = 'After game ${t.index + 1} of ${t.queue.length}';
    }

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
                  Row(
                    children: [
                      Icon(
                        Icons.emoji_events,
                        color: overall && t.done ? C.accent : C.muted,
                        size: 20,
                      ),
                      const SizedBox(width: 6),
                      SectionTitle(overall ? 'Tournament' : 'Game results'),
                    ],
                  ),
                  const SizedBox(height: 6),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    child: Column(
                      key: ValueKey(overall),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          sub,
                          style: const TextStyle(color: C.muted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: _TourResults.rowHeight * byGame.length,
                    child: Stack(
                      children: [
                        for (final x in byGame)
                          AnimatedPositioned(
                            key: ValueKey(x.id),
                            duration: const Duration(milliseconds: 700),
                            curve: Curves.easeInOutCubic,
                            left: 0,
                            right: 0,
                            top:
                                _TourResults.rowHeight *
                                (overall ? overallPos[x.id]! : gamePos[x.id]!),
                            child: _StandingRow(
                              place: overall ? overallPlace[x.id] : x.place,
                              name: x.name,
                              you: x.id == st.me,
                              left: x.left,
                              divider:
                                  (overall
                                      ? overallPos[x.id]!
                                      : gamePos[x.id]!) >
                                  0,
                              trailing: _points(x),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (!t.done && widget.live.phase == 'lobby') ...[
                    const Text(
                      'The host ended the tournament.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: C.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 10),
                    BigButton(
                      'Back to room',
                      onPressed: () => room.act('/api/restart'),
                    ),
                  ] else if (t.done)
                    BigButton(
                      st.isHost && st.waiting.isNotEmpty
                          ? 'Back to room (${st.waiting.length} waiting to join)'
                          : 'Back to room',
                      onPressed: () => room.act('/api/restart'),
                    )
                  else if (st.isHost)
                    BigButton(
                      'Next game: ${gameById(next?.game)?.name ?? 'Game'}',
                      onPressed: () => room.act('/api/next'),
                    )
                  else
                    const Text(
                      'Waiting for the host to start the next game…',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: C.muted, fontSize: 13),
                    ),
                  const SizedBox(height: 10),
                  BigButton(
                    st.game == 'tictactoe' ? 'See board' : 'See boards',
                    ghost: true,
                    onPressed: room.dismissResults,
                  ),
                  if (!t.done && st.isHost && widget.live.phase == 'over') ...[
                    const SizedBox(height: 10),
                    BigButton(
                      'End tournament',
                      ghost: true,
                      onPressed: () async {
                        if (await confirm(
                          context,
                          'End the tournament now?',
                          ok: 'End',
                        )) {
                          await room.act('/api/restart');
                        }
                      },
                    ),
                  ],
                  const SizedBox(height: 10),
                  BigButton(
                    'Leave room',
                    ghost: true,
                    onPressed: widget.onLeave,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// "+7" for this game. In the overall view the total counts up from
  /// before this game, so the change is visible even if nobody moves.
  Widget _points(TourStanding x) {
    final gained = x.gained;
    if (!overall) {
      return Text(
        gained == null ? '' : '+$gained',
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (gained != null && gained > 0)
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 1, end: 0.55),
            duration: const Duration(milliseconds: 900),
            builder: (c, v, _) => Opacity(
              opacity: v,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: C.accent.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '+$gained',
                  style: const TextStyle(
                    color: C.accent,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(width: 8),
        TweenAnimationBuilder<double>(
          tween: Tween(
            begin: (x.total - (gained ?? 0)).toDouble(),
            end: x.total.toDouble(),
          ),
          duration: const Duration(milliseconds: 900),
          curve: Curves.easeOutCubic,
          builder: (c, v, _) => SizedBox(
            width: 58,
            child: Text(
              '${v.round()} pts',
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------ starting

/// The host started a game while not everyone was back in the room: a short
/// countdown. Players still on their results can jump in with "Go now".
class _StartingPopup extends StatelessWidget {
  final GameState state;
  final RoomController room;
  const _StartingPopup({required this.state, required this.room});

  @override
  Widget build(BuildContext context) {
    final st = state;
    final out = [
      for (final p in st.players)
        if (!p.back && !p.left) p.name,
    ];
    final ready = st.back;
    return Positioned.fill(
      child: Container(
        color: const Color(0xCC0A0814),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Material(
            color: C.panel,
            borderRadius: BorderRadius.circular(18),
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    ready
                        ? 'Waiting for all players to join…'
                        : 'The host has started the next game',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Center(child: _Countdown(seconds: st.startLeft ?? 0)),
                  const SizedBox(height: 10),
                  Text(
                    ready
                        ? (out.isEmpty
                              ? 'Starting…'
                              : 'Still on the results: ${out.join(', ')}')
                        : "You'll be taken to it in a moment.",
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: C.muted, fontSize: 13),
                  ),
                  if (!ready) ...[
                    const SizedBox(height: 16),
                    BigButton(
                      'Go now',
                      onPressed: () => room.act('/api/ready'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Big ticking number, kept smooth between polls.
class _Countdown extends StatefulWidget {
  final double seconds;
  final double total; // for the ring: a full ring is this many seconds
  final String Function(int left)? label; // text instead of the ring
  const _Countdown({
    super.key,
    required this.seconds,
    this.total = 3,
    this.label,
  });
  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> {
  late DateTime _end;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _end = _endFor(widget.seconds);
    _tick = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => setState(() {}),
    );
  }

  DateTime _endFor(double s) =>
      DateTime.now().add(Duration(milliseconds: (s * 1000).round()));

  @override
  void didUpdateWidget(_Countdown old) {
    super.didUpdateWidget(old);
    final fresh = _endFor(widget.seconds);
    if (fresh.difference(_end).inMilliseconds.abs() > 700) _end = fresh;
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ms = _end.difference(DateTime.now()).inMilliseconds;
    final left = (ms / 1000).ceil().clamp(0, 99);
    final frac = (ms / (widget.total * 1000)).clamp(0.0, 1.0);
    if (widget.label != null) {
      return Text(
        widget.label!(left),
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w800,
          color: C.accent,
        ),
      );
    }
    return SizedBox(
      width: 72,
      height: 72,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CircularProgressIndicator(
            value: frac,
            strokeWidth: 5,
            color: C.accent,
            backgroundColor: C.panel2,
          ),
          Center(
            child: Text(
              '$left',
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w900,
                color: C.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------ bracket

/// Knockout bracket: rounds as columns, lines joining each pair of matches
/// into the next. Scrolls sideways when it doesn't fit.
class _Bracket extends StatelessWidget {
  final ChampView champ;
  final Map<String, String> names;
  final String me;
  final void Function(int matchId) onWatch;
  const _Bracket({
    required this.champ,
    required this.names,
    required this.me,
    required this.onWatch,
  });

  static const double boxW = 150, boxH = 58, gapX = 30, unit = 74, labelH = 22;

  @override
  Widget build(BuildContext context) {
    final c = champ;
    final rounds = c.rounds;
    if (rounds == 0) return const SizedBox.shrink();
    final first = 1 << (rounds - 1); // matches in round 1
    final body = first * unit;
    double cy(int round, int slot) {
      final count = first >> round;
      return labelH + (body / count) * (slot + 0.5);
    }

    final third = c.thirdMatch;
    final thirdY = cy(rounds - 1, 0) + boxH / 2 + 34 + boxH / 2;
    final double height = math.max(
      labelH + body,
      third == null ? 0.0 : thirdY + boxH / 2 + 4,
    );
    final width = rounds * (boxW + gapX) - gapX;
    final boxes = <Widget>[];
    for (var r = 0; r < rounds; r++) {
      final m0 = c.at(r, 0);
      boxes.add(
        Positioned(
          left: r * (boxW + gapX),
          top: 0,
          width: boxW,
          child: Text(
            m0 == null ? '' : c.roundName(m0),
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: C.muted,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
    }
    for (final m in c.matches) {
      final x = m.round * (boxW + gapX);
      final y = m.third ? thirdY : cy(m.round, m.slot);
      if (m.third) {
        boxes.add(
          Positioned(
            left: x,
            top: y - boxH / 2 - 16,
            width: boxW,
            child: const Text(
              '3rd place',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: C.muted,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        );
      }
      boxes.add(
        Positioned(
          left: x,
          top: y - boxH / 2,
          width: boxW,
          height: boxH,
          child: _MatchBox(
            match: m,
            names: names,
            me: me,
            onTap: m.live && !m.has(me) ? () => onWatch(m.id) : null,
          ),
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(painter: _BracketLines(c, cy, boxW, gapX)),
            ),
            ...boxes,
          ],
        ),
      ),
    );
  }
}

class _BracketLines extends CustomPainter {
  final ChampView c;
  final double Function(int round, int slot) cy;
  final double boxW, gapX;
  _BracketLines(this.c, this.cy, this.boxW, this.gapX);

  @override
  void paint(Canvas canvas, Size size) {
    final dim = Paint()
      ..color = C.edge
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final lit = Paint()
      ..color = C.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final m in c.matches) {
      if (m.third || m.round == 0) continue;
      final x0 = (m.round - 1) * (boxW + gapX) + boxW;
      final xm = x0 + gapX / 2, x1 = x0 + gapX;
      final y = cy(m.round, m.slot);
      for (final k in [0, 1]) {
        final f = c.at(m.round - 1, m.slot * 2 + k);
        if (f == null) continue;
        final fy = cy(f.round, f.slot);
        final won = f.state == 'done' && f.winner != null;
        canvas.drawPath(
          Path()
            ..moveTo(x0, fy)
            ..lineTo(xm, fy)
            ..lineTo(xm, y)
            ..lineTo(x1, y),
          won ? lit : dim,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BracketLines old) => true;
}

class _MatchBox extends StatelessWidget {
  final ChampMatchView match;
  final Map<String, String> names;
  final String me;
  final VoidCallback? onTap;
  const _MatchBox({
    required this.match,
    required this.names,
    required this.me,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final m = match;
    final mine = m.has(me);
    Widget row(String? id, bool known) {
      final done = m.state == 'done';
      final won = done && id != null && id == m.winner;
      final lost = done && id != null && id == m.loser;
      final text = !known
          ? 'TBD'
          : id == null
          ? (m.round == 0 && !m.third ? 'Bye' : '—')
          : (names[id] ?? '?');
      return Expanded(
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: won || id == me
                      ? FontWeight.w800
                      : FontWeight.w500,
                  color: !known || id == null
                      ? C.muted
                      : won
                      ? C.accent
                      : lost
                      ? C.muted
                      : C.ink,
                  decoration: lost ? TextDecoration.lineThrough : null,
                  fontStyle: !known ? FontStyle.italic : null,
                ),
              ),
            ),
            if (won) const Icon(Icons.check, size: 14, color: C.accent),
          ],
        ),
      );
    }

    final label = switch (m.state) {
      'playing' => 'LIVE',
      'tiebreak' => 'TIE-BREAK',
      'ready' => 'STARTING',
      'done' when m.how == 'bye' => '',
      'done' when m.how == 'left' || m.how == 'walkover' => 'WALKOVER',
      'done' when m.how == 'dropped' => 'NO WINNER',
      'done' when m.score.isNotEmpty => m.score,
      _ => '',
    };
    final box = Material(
      color: C.panel2,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(9, 5, 8, 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: mine
                  ? C.accent
                  : m.live
                  ? C.hit
                  : C.edge,
              width: mine || m.live ? 1.6 : 1,
            ),
          ),
          child: Column(children: [row(m.a, m.aKnown), row(m.b, m.bKnown)]),
        ),
      ),
    );
    if (label.isEmpty) return box;
    // The state tag sits on the box's top edge, clear of the names.
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: box),
        Positioned(
          right: 8,
          top: -7,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: m.live ? C.hit : C.panel,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: m.live ? C.hit : C.edge),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w800,
                color: m.live ? Colors.white : C.muted,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
