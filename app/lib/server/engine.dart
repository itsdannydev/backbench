// Backbench Bingo game engine: a faithful port of server.py's game logic.
//
// Pure Dart (no Flutter imports) so it can run inside the app or headless
// via `dart run tool/serve.dart`. The JSON shapes produced here are the API
// contract shared with server.py and index.html; keep them in sync.
import 'dart:math';

const int minN = 5, maxN = 10;
const int minPlayers = 2;
const int defaultMaxPlayers = 10; // recommended for phones on a local network
const int maxPlayersLimit = 30; // highest "max players" a host can choose
const int minTurnTime = 5, maxTurnTime = 60;
const int defaultTurnTime = 10; // seconds a player has to call a number
const double turnGrace = 0.5; // allowance for network delay before auto-pick
const double buzzCooldown = 3; // seconds between buzzes from the same player
const double buzzBonus = 5; // extra seconds the first buzz of a turn gives
const int maxWaiting = 12; // join requests waiting for the host at once
const double offlineAfter = 20; // seconds without a poll -> offline
const double waitingDropAfter = 60; // stale join requests are dropped
const double roomIdleTtl = 3 * 3600; // idle rooms are deleted after 3 hours

/// Ids of the games a host can pick; more to come.
const List<String> gameIds = ['bingo'];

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

  Room(this.code, this.n, this.word, this.maxPlayers, Player first)
    : host = first.id,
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

int cleanMax(Object? raw, [int currentPlayers = 0]) {
  final v = _pyInt(raw);
  if (v == null) throw GameError('Max players must be a number.');
  if (v < minPlayers || v > maxPlayersLimit) {
    throw GameError(
      'Max players must be between $minPlayers and $maxPlayersLimit.',
    );
  }
  if (v < currentPlayers) {
    throw GameError('There are already $currentPlayers players in the room.');
  }
  return v;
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
    final stuck =
        cur.left ||
        cur.rank != null ||
        (!cur.online && clock() - room.turnSince > offlineAfter);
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

  /// Time-based rules; run on every request since there's no timer thread.
  void _tick(Room room) {
    _skipStuckTurn(room);
    _autoCallIfTimedOut(room);
  }

  Json _view(Room room, Player me) {
    final playing = room.phase != 'lobby';
    final called = playing ? room.calledSet : <int>{};
    final n = room.n;
    final src = playing ? room.order : room.players;
    return {
      'code': room.code,
      'game': room.game,
      'n': n,
      'word': room.word,
      'max': room.maxPlayers,
      'turn_time': room.turnTime,
      'turn_left': room.phase == 'playing'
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
          },
      ],
      'turn': room.phase == 'playing' ? room.order[room.turn].id : null,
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
    };
  }

  // -------------------------------------------------------------- API

  Json create(Json d) {
    final name = cleanName(d['name']);
    final (n, word) = cleanSettings(d.containsKey('n') ? d['n'] : 5, d['word']);
    final maxPlayers = cleanMax(
      d.containsKey('max') ? d['max'] : defaultMaxPlayers,
    );
    final turnTime = cleanTurnTime(
      d.containsKey('turn_time') ? d['turn_time'] : defaultTurnTime,
    );
    final game = cleanGame(d['game']);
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
    final (n, word) = cleanSettings(d['n'], d['word']);
    // Optional, so older clients can still change settings.
    if (d.containsKey('max')) {
      room.maxPlayers = cleanMax(d['max'], room.activePlayers.length);
    }
    if (d.containsKey('turn_time')) {
      room.turnTime = cleanTurnTime(d['turn_time']);
    }
    room.n = n;
    room.word = word;
  }

  /// Host picks which game the room plays (lobby only).
  void _game(Room room, Player p, Json d) {
    _requireHost(room, p);
    if (room.phase != 'lobby') {
      throw GameError('The game can only change in the lobby.');
    }
    room.game = cleanGame(d['game']);
  }

  void _start(Room room, Player p, Json d) {
    _requireHost(room, p);
    if (room.phase != 'lobby') throw GameError('Game already started.');
    if (room.game == null) throw GameError('Choose a game first.');
    final players = room.players.where((q) => !q.left).toList();
    if (players.length < minPlayers) {
      throw GameError('Need at least $minPlayers players.');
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
    if (room.phase != 'playing') throw GameError('The game is not running.');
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

  /// "Teacher's coming!": vibrate the current player's phone to hurry them.
  void _buzz(Room room, Player p, Json d) {
    if (room.phase != 'playing') throw GameError('The game is not running.');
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

  void _restart(Room room, Player p, Json d) {
    _requireHost(room, p);
    if (room.phase != 'over') throw GameError('The game is still running.');
    room.players = room.players.where((q) => !q.left).toList();
    for (final q in room.players) {
      q.board = null;
      q.rank = null;
    }
    room
      ..phase = 'lobby'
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
        },
    ];
  }
}
