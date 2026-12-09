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
/// First app build whose client handles per-player "Back to room" and the
/// start countdown. Clients send their build number with every request;
/// 1.0.0 sent none (counted as 0). A feature that needs client support
/// compares against the build that introduced it.
const int backToRoomBuild = 1;

/// Remembers the build a client reported (ignored if missing or garbled).
void _noteBuild(Player p, Object? build) {
  final b = build is num ? build.toInt() : int.tryParse('${build ?? ''}');
  if (b != null && b >= 0) p.build = b;
}

const double startCountdown = 3; // wait this long for players still on results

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
  if (g == tournamentId) return tournamentId;
  if (g is! String || !gameIds.contains(g)) throw GameError('Unknown game.');
  return g;
}

// Tournaments: the host queues up games; each is played in turn and players
// earn points by their place in it.
const String tournamentId = 'tournament';
const int tourMaxGames = 20;

/// Points for a place in one tournament game. 1st-4th are fixed; from 5th
/// down it's 2, except whoever is (jointly) last gets 0.
int tourPoints(int place, int lastPlace) => switch (place) {
  1 => 10,
  2 => 7,
  3 => 5,
  4 => 2,
  _ => place == lastPlace ? 0 : 2,
};

/// Competition ranking ("1, 1, 3"): 1 + how many have a strictly better key.
/// Lower keys are better.
List<int> placesFor(List<List<int>> keys) {
  int cmp(List<int> a, List<int> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return a[i].compareTo(b[i]);
    }
    return 0;
  }

  return [for (final k in keys) 1 + keys.where((o) => cmp(o, k) < 0).length];
}

class TourEntry {
  String id;
  final String game;
  int n = 5, size = 3, win = 3, rounds = tttDefaultRounds;
  String word = 'BINGO';
  int turnTime;
  TourEntry(this.id, this.game) : turnTime = defaultTurnTimeFor(game);

  Json toJson() => {
    'id': id,
    'game': game,
    if (game == 'bingo') ...{'n': n, 'word': word},
    if (game == 'tictactoe') ...{'size': size, 'win': win, 'rounds': rounds},
    'turn_time': turnTime,
  };
}

/// Parse and check one queued game sent by the host.
TourEntry cleanTourEntry(Object? raw) {
  if (raw is! Map) throw GameError('Bad game in the queue.');
  final game = raw['game'];
  if (game is! String || !gameIds.contains(game)) {
    throw GameError('Unknown game in the queue.');
  }
  final id = raw['id'];
  final e = TourEntry(
    id is String && id.isNotEmpty && id.length <= 12 ? id : _hex(3),
    game,
  );
  if (game == 'bingo') {
    final (n, word) = cleanSettings(
      raw.containsKey('n') ? raw['n'] : 5,
      raw['word'],
    );
    e
      ..n = n
      ..word = word;
  } else if (game == 'tictactoe') {
    final size = raw.containsKey('size') ? raw['size'] : 3;
    final (sz, win, rounds) = cleanTtt(
      size,
      raw.containsKey('win') ? raw['win'] : tttDefaultWin(_pyInt(size) ?? 3),
      raw.containsKey('rounds') ? raw['rounds'] : tttDefaultRounds,
    );
    e
      ..size = sz
      ..win = win
      ..rounds = rounds;
  }
  if (raw.containsKey('turn_time')) {
    e.turnTime = cleanTurnTime(raw['turn_time']);
  }
  return e;
}

class Tour {
  List<TourEntry> queue = [];
  int index = -1; // game being played (or just finished); -1 before start
  int scored = -1; // last game whose points were added
  bool done = false;
  final Map<String, int> total = {}; // player id -> points
  final Map<String, int> gained = {}; // points from the last scored game
  final Map<String, int> place = {}; // place in the last scored game
  // Room settings from before the tournament, put back afterwards.
  late (int, String, int, int, int, int) saved;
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
  // Back in the room after the last game (tapped "Back to room" / "Go now").
  // Everyone is reset to false when a game ends.
  bool back = true;
  // The app build the player's client reported (the "+N" in pubspec.yaml).
  // 0 = sent nothing: a 1.0.0 client, which predates this field.
  int build = 0;
  Player(this.name);

  /// Whether this player's client handles per-player "Back to room" and the
  /// start countdown. Older clients just follow the room, as 1.0.0 did.
  bool get handlesBack => build >= backToRoomBuild;

  bool get online => !left && clock() - seen < offlineAfter;
}

class Room {
  final String code;
  int n;
  int maxPlayers;
  int turnTime = defaultTurnTime;
  String word;
  String? game; // null until the host picks one in the lobby
  String phase = 'lobby'; // lobby | starting | playing | over
  // While 'starting': what to start, where from, and when at the latest.
  String startKind = 'game'; // game | tour | next
  String startFrom = 'lobby'; // lobby | over
  double startAt = 0;
  bool overMarked = false; // players' "back" flags were reset for this game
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

  Tour? tour; // set while the room's game is a tournament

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

/// Highest "max players" the room's game allows. For a tournament, the
/// smallest of the queued games' limits.
int roomLimit(Room room) {
  final t = room.tour;
  if (t == null) return maxPlayersFor(room.game);
  return t.queue.fold(maxPlayersLimit, (m, e) => min(m, maxPlayersFor(e.game)));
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
    _startIfDue(room);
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
    final started =
        (room.phase == 'playing' || room.phase == 'over') && room.tRound > 0;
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
    // Old clients don't know 'starting': they stay where the start came from.
    final phase = room.phase == 'starting' && !me.handlesBack
        ? room.startFrom
        : room.phase;
    final playing = room.phase == 'playing' || room.phase == 'over';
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
      'max_limit': roomLimit(room),
      'turn_time': room.turnTime,
      'turn_left': turning
          ? (max(0.0, room.turnTime - (clock() - room.turnSince)) * 10)
                    .round() /
                10
          : null,
      'phase': phase,
      'start_left': phase == 'starting'
          ? (max(0.0, room.startAt - clock()) * 10).round() / 10
          : null,
      'start_from': phase == 'starting' ? room.startFrom : null,
      'back': me.back,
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
            'back': q.back,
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
      'tour': _tourView(room),
    };
  }

  Json? _tourView(Room room) {
    final t = room.tour;
    if (t == null) return null;
    final running = t.index >= 0;
    return {
      'queue': [for (final e in t.queue) e.toJson()],
      'index': t.index,
      'scored': t.scored == t.index && running,
      'done': t.done,
      'standings': running
          ? [
              for (final q in room.players)
                if (t.total.containsKey(q.id))
                  {
                    'id': q.id,
                    'name': q.name,
                    'left': q.left,
                    'total': t.total[q.id],
                    'gained': t.gained[q.id],
                    'place': t.place[q.id],
                  },
            ]
          : <Json>[],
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
    _noteBuild(p, d['build']);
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
    _noteBuild(p, d['build']);
    room.waiting.add(p);
    room.touch();
    return {'code': room.code, 'token': p.token};
  }

  Json state(Object? code, Object? token, [Object? build]) {
    final room = _getRoom(code);
    final p = _getPlayer(room, token);
    p.seen = clock();
    _noteBuild(p, build);
    _purgeWaiting(room);
    _tick(room);
    _afterUpdate(room);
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
        ? cleanMax(d['max'], room.activePlayers.length, roomLimit(room))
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
    if (game == tournamentId) {
      room.tour ??= Tour();
      room.game = game;
      room.maxPlayers = min(room.maxPref, roomLimit(room));
      return;
    }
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
    room.tour = null;
    room.game = game;
    room.maxPlayers = min(room.maxPref, limit);
  }

  /// Host replaces the tournament's queue of games (lobby only).
  void _tourQueue(Room room, Player p, Json d) {
    _requireHost(room, p);
    final t = room.tour;
    if (t == null) throw GameError('Choose Tournament first.');
    if (room.phase != 'lobby') {
      throw GameError('The games can only change in the lobby.');
    }
    final raw = d['queue'];
    if (raw is! List) throw GameError('Bad queue.');
    if (raw.length > tourMaxGames) {
      throw GameError('A tournament can have up to $tourMaxGames games.');
    }
    final queue = [for (final e in raw) cleanTourEntry(e)];
    final k = room.activePlayers.length;
    for (final e in queue) {
      final limit = maxPlayersFor(e.game);
      if (k > limit) {
        throw GameError(
          '${gameNames[e.game]} is for up to $limit players. '
          'There are $k in the room.',
        );
      }
    }
    final seen = <String>{};
    for (final e in queue) {
      if (!seen.add(e.id)) e.id = _hex(3);
    }
    t.queue = queue;
    room.maxPlayers = min(room.maxPref, roomLimit(room));
  }

  /// Put a queued game's settings on the room and start it.
  void _tourStartGame(Room room) {
    final t = room.tour!;
    final e = t.queue[t.index];
    room
      ..game = e.game
      ..n = e.n
      ..word = e.word
      ..tSize = e.size
      ..tWin = e.win
      ..tRounds = e.rounds
      ..turnTime = e.turnTime;
    _resetGame(room);
    _startGame(room, room.activePlayers);
  }

  /// Once a tournament game is over, add everyone's points for it.
  void _tourScore(Room room) {
    final t = room.tour;
    if (t == null || t.index < 0 || room.phase != 'over') return;
    // Everyone else left: nothing more to play.
    if (room.activePlayers.length < 2) t.done = true;
    if (t.scored == t.index) return;
    t.scored = t.index;
    final n = room.n;
    final inGame = room.order.where((q) => !q.left).toList();
    // Finished players by their place; the rest (Bingo) by letters crossed.
    final places = placesFor([
      for (final q in inGame)
        [
          q.rank ?? 1 << 20,
          q.rank != null || q.board == null
              ? 0
              : -min(countLines(q.board!, room.calledSet, n), n),
        ],
    ]);
    final last = places.isEmpty ? 0 : places.reduce(max);
    t.gained.clear();
    t.place.clear();
    for (final (i, q) in inGame.indexed) {
      final pts = tourPoints(places[i], last);
      t.place[q.id] = places[i];
      t.gained[q.id] = pts;
      t.total[q.id] = (t.total[q.id] ?? 0) + pts;
    }
    if (t.index >= t.queue.length - 1 || room.activePlayers.length < 2) {
      t.done = true;
    }
  }

  /// Host starts the next game of the tournament.
  void _tourNext(Room room, Player p, Json d) {
    _requireHost(room, p);
    final t = room.tour;
    if (t == null || t.index < 0) throw GameError('No tournament is running.');
    if (room.phase != 'over') throw GameError('The game is still running.');
    if (t.done) throw GameError('The tournament is over.');
    if (room.activePlayers.length < 2) {
      t.done = true;
      return;
    }
    _launch(room, p, 'next', 'over');
  }

  /// "Go now": I'm ready for the game the host just started.
  void _ready(Room room, Player p, Json d) {
    p.back = true;
  }

  void _start(Room room, Player p, Json d) {
    _requireHost(room, p);
    if (room.phase != 'lobby') throw GameError('Game already started.');
    if (room.game == null) throw GameError('Choose a game first.');
    final players = room.players.where((q) => !q.left).toList();
    if (players.length < minPlayers) {
      throw GameError('Need at least $minPlayers players.');
    }
    final t = room.tour;
    if (t != null) {
      if (t.queue.isEmpty) throw GameError('Add a game first.');
      for (final e in t.queue) {
        if (players.length > maxPlayersFor(e.game)) {
          throw GameError(
            '${gameNames[e.game]} is for up to '
            '${maxPlayersFor(e.game)} players.',
          );
        }
      }
      _launch(room, p, 'tour', 'lobby');
      return;
    }
    if (players.length > maxPlayersFor(room.game)) {
      throw GameError(
        '${gameNames[room.game]} is for up to '
        '${maxPlayersFor(room.game)} players.',
      );
    }
    _launch(room, p, 'game', 'lobby');
  }

  /// Start right away if everyone is back in the room; otherwise give the
  /// others [startCountdown] seconds (or until they all tap "Go now").
  void _launch(Room room, Player p, String kind, String from) {
    p.back = true;
    room
      ..startKind = kind
      ..startFrom = from;
    if (room.activePlayers.every((q) => q.back)) {
      _begin(room);
    } else {
      room
        ..phase = 'starting'
        ..startAt = clock() + startCountdown;
    }
  }

  void _startIfDue(Room room) {
    if (room.phase != 'starting') return;
    if (clock() >= room.startAt || room.activePlayers.every((q) => q.back)) {
      _begin(room);
      room.touch();
    }
  }

  void _begin(Room room) {
    final t = room.tour;
    if (room.activePlayers.length < minPlayers) {
      // Everyone else left during the countdown.
      room.phase = room.startFrom;
      if (room.startFrom == 'over' && t != null) t.done = true;
      return;
    }
    for (final q in room.players) {
      q.back = true;
    }
    if (room.startKind == 'next' && t != null) {
      t.index += 1;
      _tourStartGame(room);
    } else if (room.startKind == 'tour' && t != null) {
      _tourBegin(room);
    } else {
      _startGame(room, room.activePlayers);
    }
  }

  void _tourBegin(Room room) {
    final t = room.tour!;
    t
      ..index = 0
      ..scored = -1
      ..done = false
      ..saved = (
        room.n,
        room.word,
        room.tSize,
        room.tWin,
        room.tRounds,
        room.turnTime,
      );
    t.total
      ..clear()
      ..addAll({for (final q in room.activePlayers) q.id: 0});
    t.gained.clear();
    t.place.clear();
    _tourStartGame(room);
  }

  void _startGame(Room room, List<Player> players) {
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
      throw GameError(
        room.tour != null
            ? 'You can let people in after the tournament.'
            : 'You can let people in once this game ends.',
      );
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
    if (room.phase == 'lobby' ||
        (room.phase == 'starting' && room.startFrom == 'lobby')) {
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
  ///
  /// Only the player who taps it goes back: the others keep seeing their
  /// results until they tap it too.
  void _restart(Room room, Player p, Json d) {
    if (room.phase == 'lobby' || room.phase == 'starting') {
      p.back = true;
      return;
    }
    if (room.phase != 'over') throw GameError('The game is still running.');
    final t = room.tour;
    if (t != null && t.index >= 0) {
      if (!t.done) _requireHost(room, p); // ending a tournament early
      final (n, word, size, win, rounds, turnTime) = t.saved;
      room
        ..game = tournamentId
        ..n = n
        ..word = word
        ..tSize = size
        ..tWin = win
        ..tRounds = rounds
        ..turnTime = turnTime;
      t
        ..index = -1
        ..scored = -1
        ..done = false;
      t.total.clear();
      t.gained.clear();
      t.place.clear();
    }
    room.players = room.players.where((q) => !q.left).toList();
    _resetGame(room);
    room.phase = 'lobby';
    room.maxPlayers = min(room.maxPref, roomLimit(room));
    p.back = true;
  }

  /// After anything that can change the phase: score tournament games and
  /// mark everyone as "still on the results" when a game has just ended.
  void _afterUpdate(Room room) {
    _startIfDue(room); // e.g. the last player just tapped "Go now"
    if (room.phase == 'over' && !room.overMarked) {
      room.overMarked = true;
      for (final q in room.players) {
        q.back = !q.handlesBack; // old clients never tap "Back to room"
      }
    } else if (room.phase != 'over') {
      room.overMarked = false;
    }
    _tourScore(room);
  }

  /// Clear the last game's boards, ranks and log.
  void _resetGame(Room room) {
    for (final q in room.players) {
      q.board = null;
      q.rank = null;
      q.wins = 0;
    }
    room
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
      '/api/tour' => _tourQueue,
      '/api/next' => _tourNext,
      '/api/ready' => _ready,
      _ => null,
    };
    if (action == null) throw GameError('Unknown endpoint.', 404);
    final room = _getRoom(d['code']);
    final p = _getPlayer(room, d['token']);
    p.seen = clock();
    _noteBuild(p, d['build']);
    if (p.pending && path != '/api/leave') {
      throw GameError('Wait for the host to let you in.', 403);
    }
    _purgeWaiting(room);
    _tick(room);
    _afterUpdate(room);
    if (action(room, p, d) == true) return {'gone': true};
    _afterUpdate(room);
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
