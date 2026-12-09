// Backbench Bingo game engine: a faithful port of server.py's game logic.
//
// Pure Dart (no Flutter imports) so it can run inside the app or headless
// via `dart run tool/serve.dart`. The JSON shapes produced here are the API
// contract shared with server.py and index.html; keep them in sync.
import 'dart:math';

const int minN = 5, maxN = 10;
const int minPlayers = 2;
const int defaultMaxPlayers = 10; // recommended for phones on a local network
const int maxPlayersLimit = 30; // highest "max players" before a game is chosen
const int minTurnTime = 5, maxTurnTime = 60;
const int defaultTurnTime = 10; // seconds a player has to call a number
const double turnGrace = 0.5; // allowance for network delay before auto-pick
const double buzzCooldown = 3; // seconds between buzzes from the same player
const double buzzBonus = 5; // extra seconds the first buzz of a turn gives
const int maxWaiting = 12; // join requests waiting for the host at once
const double offlineAfter = 6; // seconds without a poll -> offline
const double offlineGrace = 5; // then this long to reconnect before losing out
const double waitingDropAfter = 60; // stale join requests are dropped
const double roomIdleTtl = 3 * 3600; // idle rooms are deleted after 3 hours

/// Ids of the games a host can pick; more to come.
const List<String> gameIds = ['bingo', 'tictactoe'];

/// Highest "max players" each game allows.
const Map<String, int> gameMaxPlayers = {'bingo': 30, 'tictactoe': 2};
const Map<String, String> gameNames = {
  'bingo': 'Bingo',
  'tictactoe': 'Tic-tac-toe',
};

/// Default seconds per turn for each game.
const Map<String, int> gameTurnTime = {'bingo': 10, 'tictactoe': 20};

int defaultTurnTimeFor(String? game) => gameTurnTime[game] ?? defaultTurnTime;

int maxPlayersFor(String? game) => gameMaxPlayers[game] ?? maxPlayersLimit;

/// Recommended max for phones on a local network: 10, or less if the game
/// allows fewer.
int recommendedMaxFor(String? game) =>
    min(defaultMaxPlayers, maxPlayersFor(game));

// Tic-tac-toe settings
const int tttMinSize = 3, tttMaxSize = 7;
const int tttMinRounds = 2, tttMaxRounds = 10, tttDefaultRounds = 2;
const double tttRoundPause = 3; // seconds to show a finished round's board

int tttDefaultWin(int size) => size == 3 ? 3 : 4;

String? cleanGame(Object? g) {
  if (g == null || g == '') return null;
  if (g is! String || !gameIds.contains(g)) throw GameError('Unknown game.');
  return g;
}

class GameError implements Exception {
  final String message;
  final int status;
  GameError(this.message, [this.status = 400]);
  @override
  String toString() => message;
}

final Random _rng = Random.secure();

/// Seconds since epoch, like Python's time.time(). Overridable for tests.
double Function() clock = () => DateTime.now().microsecondsSinceEpoch / 1e6;

String _hex(int bytes) => List.generate(
  bytes,
  (_) => _rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

String _urlsafe(int bytes) {
  const a = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  // token_urlsafe(16) -> 22 chars of base64url
  final len = (bytes * 4 / 3).ceil();
  return List.generate(len, (_) => a[_rng.nextInt(64)]).join();
}

class Player {
  final String id = _hex(4);
  final String token = _urlsafe(16);
  final String name;
  double seen = clock();
  bool left = false;
  List<int>? board;
  int? rank;
  bool pending = false; // true while waiting for the host to accept
  int buzz = 0; // times this player has been buzzed ("teacher's coming!")
  String? buzzFrom; // who buzzed them last
  double buzzedAt = 0; // when this player last buzzed someone (rate limit)
  int wins = 0; // tic-tac-toe rounds won this match
  Player(this.name);

  bool get online => !left && clock() - seen < offlineAfter;
}

class Room {
  final String code;
  int n;
  int maxPlayers;
  int turnTime = defaultTurnTime;
  String word;
  String? game; // null until the host picks one in the lobby
  String phase = 'lobby'; // lobby | playing | over
  String host;
  List<Player> players;
  List<Player> order = [];
  int turn = 0;
  double turnSince = 0;
  List<int> called = [];
  Set<int> calledSet = {};
  List<String> log = [];
  int v = 0;
  double active = clock();
  List<Player> waiting = [];
  final Map<String, String> denied = {}; // token -> message, insertion order
  double? bonusFor; // turnSince of the turn that already got buzz time
  int maxPref; // host's chosen max, restored when switching games

  // Tic-tac-toe
  int tSize = 3, tWin = 3, tRounds = tttDefaultRounds;
  int tRound = 0; // 1-based while playing
  List<String?> tCells = []; // 'X', 'O' or null
  List<int>? tLine; // winning cells of the round just finished
  int? tLast; // last cell played
  int tDraws = 0;
  double? tPauseSince; // set between rounds

  Room(this.code, this.n, this.word, this.maxPlayers, Player first)
    : host = first.id,
      maxPref = maxPlayers,
      players = [first];

  void touch() {
    v += 1;
    active = clock();
  }

  void addLog(String msg) {
    log.add(msg);
    if (log.length > 30) log.removeRange(0, log.length - 30);
  }

  List<Player> get competing =>
      order.where((p) => p.rank == null && !p.left).toList();

  int get rankedCount => order.where((p) => p.rank != null).length;

  List<Player> get activePlayers => players.where((p) => !p.left).toList();
}

// ---------------------------------------------------------------- helpers

/// Python str() of a JSON value, for the handful of places server.py does it.
String _str(Object? v) {
  if (v == null) return 'None';
  if (v is bool) return v ? 'True' : 'False';
  return v.toString();
}

/// Python truthiness for `x or ""`.
bool _truthy(Object? v) =>
    !(v == null ||
        v == false ||
        v == 0 ||
        v == '' ||
        (v is List && v.isEmpty) ||
        (v is Map && v.isEmpty));

String _collapseWs(String s) =>
    s.split(RegExp(r'\s+')).where((x) => x.isNotEmpty).join(' ');

String _takeRunes(String s, int k) => String.fromCharCodes(s.runes.take(k));

/// Python int(x) for JSON values; null if it would raise.
int? _pyInt(Object? v) {
  if (v is bool) return v ? 1 : 0;
  if (v is int) return v;
  if (v is double) return v.isFinite ? v.truncate() : null;
  if (v is String) return int.tryParse(v.trim().replaceAll('_', ''));
  return null;
}

String cleanName(Object? name) {
  final s = _takeRunes(_collapseWs(_truthy(name) ? _str(name) : ''), 16);
  if (s.isEmpty) throw GameError('Enter your name.');
  return s;
}

(int, String) cleanSettings(Object? nRaw, Object? wordRaw) {
  final n = _pyInt(nRaw);
  if (n == null) throw GameError('Grid size must be a number.');
  if (n < minN || n > maxN) {
    throw GameError('Grid size must be between $minN and $maxN.');
  }
  var word = (_truthy(wordRaw) ? _str(wordRaw) : '')
      .replaceAll(RegExp(r'\s+'), '')
      .toUpperCase();
  if (word.isEmpty && n == 5) word = 'BINGO';
  final len = word.runes.length;
  if (len != n) {
    throw GameError('The word must have exactly $n letters (it has $len).');
  }
  return (n, word);
}

int cleanTurnTime(Object? raw) {
  final v = _pyInt(raw);
  if (v == null) throw GameError('Turn time must be a number.');
  if (v < minTurnTime || v > maxTurnTime) {
    throw GameError(
      'Turn time must be between $minTurnTime and $maxTurnTime seconds.',
    );
  }
  return v;
}

int cleanMax(
  Object? raw, [
  int currentPlayers = 0,
  int limit = maxPlayersLimit,
]) {
  final v = _pyInt(raw);
  if (v == null) throw GameError('Max players must be a number.');
  if (v < minPlayers || v > limit) {
    throw GameError(
      limit == minPlayers
          ? 'This game is for exactly $limit players.'
          : 'Max players must be between $minPlayers and $limit.',
    );
  }
  if (v < currentPlayers) {
    throw GameError('There are already $currentPlayers players in the room.');
  }
  return v;
}

(int, int, int) cleanTtt(Object? sizeRaw, Object? winRaw, Object? roundsRaw) {
  final size = _pyInt(sizeRaw);
  if (size == null) throw GameError('Grid size must be a number.');
  if (size < tttMinSize || size > tttMaxSize) {
    throw GameError('Grid size must be between $tttMinSize and $tttMaxSize.');
  }
  final win = _pyInt(winRaw);
  if (win == null) throw GameError('Marks in a row must be a number.');
  if (win < 3 || win > size) {
    throw GameError('Marks in a row must be between 3 and $size.');
  }
  final rounds = _pyInt(roundsRaw);
  if (rounds == null ||
      rounds < tttMinRounds ||
      rounds > tttMaxRounds ||
      rounds.isOdd) {
    throw GameError(
      'Rounds must be an even number from $tttMinRounds to $tttMaxRounds.',
    );
  }
  return (size, win, rounds);
}

/// "B2"-style name of a tic-tac-toe cell: column letter, row number.
String tttCellName(int cell, int size) =>
    '${String.fromCharCode(65 + cell % size)}${cell ~/ size + 1}';

/// The run of equal marks through [cell] if it is at least [win] long.
List<int>? tttWinLine(List<String?> cells, int size, int win, int cell) {
  final mark = cells[cell];
  if (mark == null) return null;
  final r0 = cell ~/ size, c0 = cell % size;
  for (final (dr, dc) in const [(0, 1), (1, 0), (1, 1), (1, -1)]) {
    final run = [cell];
    for (final sign in const [-1, 1]) {
      var r = r0 + dr * sign, c = c0 + dc * sign;
      while (r >= 0 &&
          r < size &&
          c >= 0 &&
          c < size &&
          cells[r * size + c] == mark) {
        run.add(r * size + c);
        r += dr * sign;
        c += dc * sign;
      }
    }
    if (run.length >= win) return run..sort();
  }
  return null;
}

int countLines(List<int> board, Set<int> called, int n) {
  bool hit(int r, int c) => called.contains(board[r * n + c]);
  var lines = 0;
  for (var r = 0; r < n; r++) {
    if (List.generate(n, (c) => hit(r, c)).every((x) => x)) lines++;
  }
  for (var c = 0; c < n; c++) {
    if (List.generate(n, (r) => hit(r, c)).every((x) => x)) lines++;
  }
  if (List.generate(n, (i) => hit(i, i)).every((x) => x)) lines++;
  if (List.generate(n, (i) => hit(i, n - 1 - i)).every((x) => x)) lines++;
  return lines;
}

// ---------------------------------------------------------------- engine

typedef Json = Map<String, dynamic>;
typedef _Action = Object? Function(Room room, Player p, Json d);

class BingoEngine {
  final Map<String, Room> rooms = {};

  void _purgeIdleRooms() {
    final t = clock();
    rooms.removeWhere((_, r) => t - r.active > roomIdleTtl);
  }

  String _newCode() {
    _purgeIdleRooms();
    final free = [
      for (var i = 100; i < 1000; i++)
        if (!rooms.containsKey('$i')) '$i',
    ];
    if (free.isEmpty) throw GameError('All room codes are in use.', 503);
    return free[_rng.nextInt(free.length)];
  }

  Room _getRoom(Object? code) {
    final key = (_truthy(code) ? _str(code) : '').trim();
    final room = rooms[key];
    if (room == null) throw GameError('Room not found.', 404);
    return room;
  }

  Player _getPlayer(Room room, Object? token) {
    for (final p in room.players) {
      if (p.token == token && !p.left) return p;
    }
    for (final p in room.waiting) {
      if (p.token == token) return p;
    }
    final denied = room.denied[token];
    if (denied != null) throw GameError(denied, 403);
    throw GameError('You are not in this room.', 403);
  }

  Player _findWaiting(Room room, Object? id) {
    for (final w in room.waiting) {
      if (w.id == id) return w;
    }
    throw GameError('That join request is gone.');
  }

  /// Drop join requests from people who stopped polling (closed the page).
  void _purgeWaiting(Room room) {
    final t = clock();
    final before = room.waiting.length;
    room.waiting.removeWhere((w) => t - w.seen > waitingDropAfter);
    if (room.waiting.length != before) room.touch();
  }

  void _requireHost(Room room, Player p) {
    if (room.host != p.id) throw GameError('Only the host can do that.', 403);
  }

  // -------------------------------------------------------------- game flow

  void _advanceTurn(Room room) {
    final order = room.order;
    final k = order.length;
    final start = room.turn;
    for (final wantOnline in [true, false]) {
      for (var step = 1; step <= k; step++) {
        final i = (start + step) % k;
        final p = order[i];
        if (p.rank == null && !p.left && (!wantOnline || p.online)) {
          room.turn = i;
          room.turnSince = clock();
          return;
        }
      }
    }
  }

  void _finishGame(Room room) {
    room.phase = 'over';
    if (room.game == 'tictactoe') return _tttFinish(room);
    final left = room.competing;
    final ranked = room.rankedCount;
    // Lone player still in: they take the next place.
    if (left.length == 1 && ranked < 3) left[0].rank = ranked + 1;
    room.addLog('Game over!');
  }

  void _maybeEndOrAdvance(Room room) {
    if (room.rankedCount >= 3 || room.competing.length <= 1) {
      _finishGame(room);
    } else {
      _advanceTurn(room);
    }
  }

  void _skipStuckTurn(Room room) {
    if (room.phase != 'playing') return;
    final cur = room.order[room.turn];
    // Give a disconnected player [offlineGrace] seconds to come back, counted
    // from when they were first seen offline (or from the turn's start).
    final offlineSince = max(room.turnSince, cur.seen + offlineAfter);
    final stuck =
        cur.left ||
        cur.rank != null ||
        (!cur.online && clock() - offlineSince >= offlineGrace);
    if (stuck) {
      final before = room.turn;
      _advanceTurn(room);
      if (room.turn != before) {
        room.addLog('${cur.name} is offline - turn skipped');
        room.touch();
      }
    }
  }

  /// Out of time: call a random uncalled number for the current player.
  void _autoCallIfTimedOut(Room room) {
    if (room.phase != 'playing') return;
    if (clock() - room.turnSince <= room.turnTime + turnGrace) return;
    // Disconnected players get skipped (_skipStuckTurn), not a random call.
    if (!room.order[room.turn].online) return;
    final n = room.n;
    final remaining = [
      for (var x = 1; x <= n * n; x++)
        if (!room.calledSet.contains(x)) x,
    ];
    if (remaining.isEmpty) return;
    _callNumber(
      room,
      room.order[room.turn],
      remaining[_rng.nextInt(remaining.length)],
      auto: true,
    );
    room.touch();
  }

  /// Two players left and one has been disconnected for longer than the
  /// grace period: the one still connected wins.
  void _forfeitIfDisconnected(Room room) {
    if (room.phase != 'playing') return;
    final c = room.competing;
    if (c.length != 2) return;
    final lost = c
        .where(
          (p) => !p.online && clock() - p.seen >= offlineAfter + offlineGrace,
        )
        .toList();
    if (lost.length != 1) return;
    final loser = lost.first;
    final winner = c.firstWhere((p) => !identical(p, loser));
    room.phase = 'over';
    room.tPauseSince = null;
    if (room.game == 'tictactoe') {
      winner.rank = 1;
      loser.rank = 2;
    } else {
      winner.rank = room.rankedCount + 1;
    }
    room.addLog('${loser.name} lost connection - ${winner.name} wins');
    room.addLog('Game over!');
    room.touch();
  }

  /// Time-based rules; run on every request since there's no timer thread.
  void _tick(Room room) {
    _forfeitIfDisconnected(room);
    if (room.game == 'tictactoe') {
      _tttNextRoundIfDue(room);
      _tttAutoMoveIfTimedOut(room);
      return;
    }
    _skipStuckTurn(room);
    _autoCallIfTimedOut(room);
  }

  // ---------------------------------------------------------- tic-tac-toe

  void _tttStartRound(Room room, int round) {
    final size = room.tSize;
    room
      ..tRound = round
      ..tCells = List<String?>.filled(size * size, null)
      ..tLine = null
      ..tLast = null
      ..tPauseSince = null
      ..turn = (round - 1) % 2
      ..turnSince = clock();
    final starter = room.order[room.turn];
    room.addLog('Round $round of ${room.tRounds} · ${starter.name} (X) starts');
  }

  void _tttNextRoundIfDue(Room room) {
    final since = room.tPauseSince;
    if (room.phase != 'playing' || since == null) return;
    if (clock() - since < tttRoundPause) return;
    _tttStartRound(room, room.tRound + 1);
    room.touch();
  }

  void _tttAutoMoveIfTimedOut(Room room) {
    if (room.phase != 'playing' || room.tPauseSince != null) return;
    if (clock() - room.turnSince <= room.turnTime + turnGrace) return;
    final empty = [
      for (var i = 0; i < room.tCells.length; i++)
        if (room.tCells[i] == null) i,
    ];
    if (empty.isEmpty) return;
    _tttPlace(
      room,
      room.order[room.turn],
      empty[_rng.nextInt(empty.length)],
      auto: true,
    );
    room.touch();
  }

  void _tttPlace(Room room, Player p, int cell, {bool auto = false}) {
    final mark = room.order.indexOf(p) == (room.tRound - 1) % 2 ? 'X' : 'O';
    room.tCells[cell] = mark;
    room.tLast = cell;
    final name = tttCellName(cell, room.tSize);
    room.addLog(
      auto
          ? "Time's up - $name played for ${p.name}"
          : '${p.name} played $name',
    );
    final line = tttWinLine(room.tCells, room.tSize, room.tWin, cell);
    if (line != null) {
      p.wins += 1;
      room.tLine = line;
      room.addLog('${p.name} wins round ${room.tRound}!');
      _tttEndRound(room);
    } else if (!room.tCells.contains(null)) {
      room.tDraws += 1;
      room.addLog('Round ${room.tRound} is a draw');
      _tttEndRound(room);
    } else {
      room.turn = 1 - room.turn;
      room.turnSince = clock();
    }
  }

  void _tttEndRound(Room room) {
    if (room.tRound >= room.tRounds) {
      _finishGame(room);
    } else {
      room.tPauseSince = clock();
    }
  }

  void _tttFinish(Room room) {
    room.tPauseSince = null;
    final inGame = room.order.where((q) => !q.left).toList();
    if (inGame.length == 1) {
      inGame[0].rank = 1;
      room.addLog('${inGame[0].name} wins - the other player left');
    } else if (inGame.length == 2) {
      final a = inGame[0], b = inGame[1];
      if (a.wins == b.wins) {
        a.rank = 1;
        b.rank = 1;
        room.addLog('Match drawn ${a.wins}–${b.wins}');
      } else {
        final (w, l) = a.wins > b.wins ? (a, b) : (b, a);
        w.rank = 1;
        l.rank = 2;
        room.addLog('${w.name} wins the match ${w.wins}–${l.wins}!');
      }
    }
    room.addLog('Game over!');
  }

  Json? _tttView(Room room) {
    if (room.game != 'tictactoe') return null;
    final started = room.phase != 'lobby' && room.tRound > 0;
    return {
      'size': room.tSize,
      'win': room.tWin,
      'rounds': room.tRounds,
      'round': started ? room.tRound : 0,
      'cells': started ? List<String?>.of(room.tCells) : null,
      'x': started && room.order.length == 2
          ? room.order[(room.tRound - 1) % 2].id
          : null,
      'line': room.tLine == null ? null : List<int>.of(room.tLine!),
      'last': room.tLast,
      'draws': room.tDraws,
      'pause': room.tPauseSince != null,
    };
  }

  Json _view(Room room, Player me) {
    final playing = room.phase != 'lobby';
    final called = playing ? room.calledSet : <int>{};
    final n = room.n;
    final src = playing ? room.order : room.players;
    final turning = room.phase == 'playing' && room.tPauseSince == null;
    return {
      'code': room.code,
      'game': room.game,
      'n': n,
      'word': room.word,
      'max': room.maxPlayers,
      'max_limit': maxPlayersFor(room.game),
      'turn_time': room.turnTime,
      'turn_left': turning
          ? (max(0.0, room.turnTime - (clock() - room.turnSince)) * 10)
                    .round() /
                10
          : null,
      'phase': room.phase,
      'me': me.id,
      'host': room.host,
      'players': [
        for (final q in src)
          {
            'id': q.id,
            'name': q.name,
            'online': q.online,
            'left': q.left,
            'letters': min(
              playing && q.board != null ? countLines(q.board!, called, n) : 0,
              n,
            ),
            'rank': q.rank,
            'score': q.wins,
          },
      ],
      'turn': turning ? room.order[room.turn].id : null,
      'called': List<int>.of(room.called),
      'board': playing && !me.pending ? me.board : null,
      'log': room.log.length > 8
          ? room.log.sublist(room.log.length - 8)
          : List<String>.of(room.log),
      'v': room.v,
      'status': me.pending ? 'waiting' : 'in',
      'buzz': me.buzz,
      'buzz_from': me.buzzFrom,
      'queue': me.pending ? room.waiting.indexOf(me) + 1 : null,
      'waiting': [
        for (final w in room.waiting)
          {'id': w.id, 'name': w.name, 'online': w.online},
      ],
      'ttt': _tttView(room),
    };
  }

  // -------------------------------------------------------------- API

  Json create(Json d) {
    final name = cleanName(d['name']);
    final (n, word) = cleanSettings(d.containsKey('n') ? d['n'] : 5, d['word']);
    final game = cleanGame(d['game']);
    final maxPlayers = cleanMax(
      d.containsKey('max') ? d['max'] : recommendedMaxFor(game),
      0,
      maxPlayersFor(game),
    );
    final turnTime = cleanTurnTime(
      d.containsKey('turn_time') ? d['turn_time'] : defaultTurnTimeFor(game),
    );
    final code = _newCode();
    final p = Player(name);
    rooms[code] = Room(code, n, word, maxPlayers, p)
      ..turnTime = turnTime
      ..game = game;
    return {'code': code, 'token': p.token};
  }

  /// Ask to join. The player waits until the host accepts (`_accept`).
  Json join(Json d) {
    final room = _getRoom(d['code']);
    final name = cleanName(d['name']);
    _purgeWaiting(room);
    final taken = [...room.activePlayers, ...room.waiting];
    if (taken.any((p) => p.name.toLowerCase() == name.toLowerCase())) {
      throw GameError('Someone in the room already has that name.');
    }
    if (room.activePlayers.length >= room.maxPlayers) {
      throw GameError('Room is full.');
    }
    if (room.waiting.length >= maxWaiting) {
      throw GameError('Too many people are waiting. Try again later.');
    }
    final p = Player(name)..pending = true;
    room.waiting.add(p);
    room.touch();
    return {'code': room.code, 'token': p.token};
  }

  Json state(Object? code, Object? token) {
    final room = _getRoom(code);
    final p = _getPlayer(room, token);
    p.seen = clock();
    _purgeWaiting(room);
    _tick(room);
    return _view(room, p);
  }

  void _settings(Room room, Player p, Json d) {
    _requireHost(room, p);
    if (room.phase != 'lobby') {
      throw GameError('Settings can only change in the lobby.');
    }
    // Each group is optional: clients send the settings of the chosen game.
    final bingo = d.containsKey('n') || d.containsKey('word')
        ? cleanSettings(d['n'], d['word'])
        : null;
    final ttt =
        d.containsKey('size') || d.containsKey('win') || d.containsKey('rounds')
        ? cleanTtt(
            d.containsKey('size') ? d['size'] : room.tSize,
            d.containsKey('win') ? d['win'] : room.tWin,
            d.containsKey('rounds') ? d['rounds'] : room.tRounds,
          )
        : null;
    final maxPlayers = d.containsKey('max')
        ? cleanMax(
            d['max'],
            room.activePlayers.length,
            maxPlayersFor(room.game),
          )
        : null;
    final turnTime = d.containsKey('turn_time')
        ? cleanTurnTime(d['turn_time'])
        : null;
    if (bingo != null) {
      room
        ..n = bingo.$1
        ..word = bingo.$2;
    }
    if (ttt != null) {
      room
        ..tSize = ttt.$1
        ..tWin = ttt.$2
        ..tRounds = ttt.$3;
    }
    if (maxPlayers != null && maxPlayers != room.maxPlayers) {
      room.maxPlayers = maxPlayers;
      room.maxPref = maxPlayers;
    }
    if (turnTime != null) room.turnTime = turnTime;
  }

  /// Host picks which game the room plays (lobby only).
  void _game(Room room, Player p, Json d) {
    _requireHost(room, p);
    if (room.phase != 'lobby') {
      throw GameError('The game can only change in the lobby.');
    }
    final game = cleanGame(d['game']);
    final limit = maxPlayersFor(game), k = room.activePlayers.length;
    if (k > limit) {
      throw GameError(
        '${gameNames[game]} is for up to $limit players. '
        'There are $k in the room.',
      );
    }
    // Switch to the new game's default turn time, unless the host changed it.
    if (room.turnTime == defaultTurnTimeFor(room.game)) {
      room.turnTime = defaultTurnTimeFor(game);
    }
    room.game = game;
    room.maxPlayers = min(room.maxPref, limit);
  }

  void _start(Room room, Player p, Json d) {
    _requireHost(room, p);
    if (room.phase != 'lobby') throw GameError('Game already started.');
    if (room.game == null) throw GameError('Choose a game first.');
    final players = room.players.where((q) => !q.left).toList();
    if (players.length < minPlayers) {
      throw GameError('Need at least $minPlayers players.');
    }
    if (players.length > maxPlayersFor(room.game)) {
      throw GameError(
        '${gameNames[room.game]} is for up to '
        '${maxPlayersFor(room.game)} players.',
      );
    }
    if (room.game == 'tictactoe') {
      for (final q in players) {
        q
          ..board = null
          ..rank = null
          ..wins = 0;
      }
      room
        ..order = (List.of(players)..shuffle(_rng))
        ..called = []
        ..calledSet = {}
        ..phase = 'playing'
        ..log = []
        ..tDraws = 0;
      _tttStartRound(room, 1);
      return;
    }
    final n = room.n;
    for (final q in players) {
      q.board = List.generate(n * n, (i) => i + 1)..shuffle(_rng);
      q.rank = null;
    }
    room
      ..order = (List.of(players)..shuffle(_rng))
      ..turn = 0
      ..turnSince = clock()
      ..called = []
      ..calledSet = {}
      ..phase = 'playing'
      ..log = [];
    room.addLog('Turn order: ${room.order.map((q) => q.name).join(' → ')}');
  }

  void _call(Room room, Player p, Json d) {
    if (room.phase != 'playing' || room.game != 'bingo') {
      throw GameError('The game is not running.');
    }
    if (!identical(room.order[room.turn], p)) {
      throw GameError("It's not your turn.");
    }
    final n = room.n;
    final num = _pyInt(d['num']);
    if (num == null) throw GameError('Pick a number.');
    if (num < 1 || num > n * n) throw GameError('Number out of range.');
    if (room.calledSet.contains(num)) {
      throw GameError('$num was already called.');
    }
    _callNumber(room, p, num);
  }

  void _callNumber(Room room, Player p, int num, {bool auto = false}) {
    final n = room.n;
    room.called.add(num);
    room.calledSet.add(num);
    room.addLog(
      auto ? "Time's up - $num picked for ${p.name}" : '${p.name} called $num',
    );

    final newly = room.order
        .where(
          (q) =>
              q.rank == null &&
              !q.left &&
              countLines(q.board!, room.calledSet, n) >= n,
        )
        .toList();
    if (newly.isNotEmpty) {
      final rank = room.rankedCount + 1;
      for (final q in newly) {
        q.rank = rank; // simultaneous finishers share the place
      }
      final names = newly.map((q) => q.name).join(', ');
      room.addLog('$names got ${room.word}! (place $rank)');
    }
    _maybeEndOrAdvance(room);
  }

  /// Tic-tac-toe move: put my mark in a cell.
  void _place(Room room, Player p, Json d) {
    if (room.phase != 'playing' || room.game != 'tictactoe') {
      throw GameError('The game is not running.');
    }
    if (room.tPauseSince != null) {
      throw GameError('The next round is about to start.');
    }
    if (!identical(room.order[room.turn], p)) {
      throw GameError("It's not your turn.");
    }
    final cell = _pyInt(d['cell']);
    if (cell == null) throw GameError('Pick a cell.');
    if (cell < 0 || cell >= room.tCells.length) {
      throw GameError('Cell out of range.');
    }
    if (room.tCells[cell] != null) throw GameError('That cell is taken.');
    _tttPlace(room, p, cell);
  }

  /// "Teacher's coming!": vibrate the current player's phone to hurry them.
  void _buzz(Room room, Player p, Json d) {
    if (room.phase != 'playing') throw GameError('The game is not running.');
    if (room.tPauseSince != null) {
      throw GameError('The next round is about to start.');
    }
    final target = room.order[room.turn];
    if (identical(target, p)) {
      throw GameError("It's your turn - you can't buzz yourself.");
    }
    if (clock() - p.buzzedAt < buzzCooldown) {
      throw GameError('Easy! Wait a moment before buzzing again.');
    }
    p.buzzedAt = clock();
    target.buzz += 1;
    target.buzzFrom = p.name;
    // The first buzz of a turn gives the player extra time, but never more
    // than the host's turn time in total (so turns can't be stretched forever).
    double bonus = 0;
    if (room.bonusFor != room.turnSince) {
      bonus = min(buzzBonus, max(0.0, clock() - room.turnSince));
      room.turnSince += bonus;
      room.bonusFor = room.turnSince;
    }
    final extra = bonus >= 1 ? ' (+${bonus.floor()}s)' : '';
    room.addLog("${p.name} buzzed ${target.name} - teacher's coming!$extra");
  }

  void _accept(Room room, Player p, Json d) {
    _requireHost(room, p);
    final w = _findWaiting(room, d['id']);
    if (room.phase != 'lobby') {
      throw GameError('You can let people in once this game ends.');
    }
    if (room.activePlayers.length >= room.maxPlayers) {
      throw GameError('Room is full.');
    }
    room.waiting.remove(w);
    w.pending = false;
    room.players.add(w);
  }

  void _reject(Room room, Player p, Json d) {
    _requireHost(room, p);
    final w = _findWaiting(room, d['id']);
    room.waiting.remove(w);
    room.denied[w.token] = 'The host declined your request.';
    while (room.denied.length > 50) {
      room.denied.remove(room.denied.keys.first);
    }
  }

  /// Returns true if the player is gone from the room (or the room deleted).
  bool _leave(Room room, Player p, Json d) {
    if (p.pending) {
      // cancelling a join request
      room.waiting.remove(p);
      room.touch();
      return true;
    }
    if (room.phase == 'lobby') {
      room.players.remove(p);
    } else {
      p.left = true;
      room.addLog('${p.name} left');
    }
    final remaining = room.players.where((q) => !q.left).toList();
    if (remaining.isEmpty) {
      rooms.remove(room.code);
      return true;
    }
    if (room.host == p.id) {
      room.host = remaining[0].id;
      room.addLog('${remaining[0].name} is now the host');
    }
    if (room.phase == 'playing') {
      if (room.competing.length <= 1) {
        _finishGame(room);
      } else if (identical(room.order[room.turn], p)) {
        _advanceTurn(room);
      }
    }
    return false;
  }

  /// "Back to room": anyone can take the room back to the lobby once a game
  /// is over.
  void _restart(Room room, Player p, Json d) {
    if (room.phase != 'over') throw GameError('The game is still running.');
    room.players = room.players.where((q) => !q.left).toList();
    for (final q in room.players) {
      q.board = null;
      q.rank = null;
      q.wins = 0;
    }
    room
      ..phase = 'lobby'
      ..tRound = 0
      ..tCells = []
      ..tLine = null
      ..tLast = null
      ..tDraws = 0
      ..tPauseSince = null
      ..order = []
      ..turn = 0
      ..called = []
      ..calledSet = {}
      ..log = [];
  }

  /// POST `/api/<action>`
  Json runAction(String path, Json d) {
    if (path == '/api/create') return create(d);
    if (path == '/api/join') return join(d);
    final _Action? action = switch (path) {
      '/api/settings' => _settings,
      '/api/game' => _game,
      '/api/start' => _start,
      '/api/call' => _call,
      '/api/place' => _place,
      '/api/leave' => _leave,
      '/api/restart' => _restart,
      '/api/accept' => _accept,
      '/api/reject' => _reject,
      '/api/buzz' => _buzz,
      _ => null,
    };
    if (action == null) throw GameError('Unknown endpoint.', 404);
    final room = _getRoom(d['code']);
    final p = _getPlayer(room, d['token']);
    p.seen = clock();
    if (p.pending && path != '/api/leave') {
      throw GameError('Wait for the host to let you in.', 403);
    }
    _purgeWaiting(room);
    _tick(room);
    if (action(room, p, d) == true) return {'gone': true};
    room.touch();
    return p.left ? {'gone': true} : _view(room, p);
  }

  /// Room list for LAN discovery announcements (not part of server.py).
  List<Json> lobbySummaries() {
    return [
      for (final r in rooms.values)
        {
          'code': r.code,
          'host': r.players
              .firstWhere((p) => p.id == r.host, orElse: () => r.players.first)
              .name,
          'players': r.activePlayers.length,
          'max': r.maxPlayers,
          'waiting': r.waiting.length,
          'phase': r.phase,
          'game': r.game,
          'n': r.n,
          'word': r.word,
          'size': r.tSize,
          'rounds': r.tRounds,
        },
    ];
  }
}
