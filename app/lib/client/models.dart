// Typed view of the JSON returned by /api/state and actions.

class PlayerView {
  final String id, name;
  final bool online, left;
  final int letters;
  final int? rank;
  final int score; // tic-tac-toe rounds won
  PlayerView.fromJson(Map<String, dynamic> j)
    : id = '${j['id']}',
      name = '${j['name']}',
      online = j['online'] == true,
      left = j['left'] == true,
      letters = (j['letters'] as num?)?.toInt() ?? 0,
      rank = (j['rank'] as num?)?.toInt(),
      score = (j['score'] as num?)?.toInt() ?? 0;
}

/// Tic-tac-toe part of the state (null for other games).
class TttView {
  final int size, win, rounds, round, draws;
  final List<String?>? cells; // 'X', 'O' or null; null in the lobby
  final String? x; // id of the player who is X this round
  final List<int>? line; // winning cells of the round just finished
  final int? last;
  final bool pause; // between rounds
  TttView.fromJson(Map<String, dynamic> j)
    : size = (j['size'] as num).toInt(),
      win = (j['win'] as num).toInt(),
      rounds = (j['rounds'] as num).toInt(),
      round = (j['round'] as num?)?.toInt() ?? 0,
      draws = (j['draws'] as num?)?.toInt() ?? 0,
      cells = (j['cells'] as List?)?.map((e) => e as String?).toList(),
      x = j['x'] as String?,
      line = (j['line'] as List?)?.map((e) => (e as num).toInt()).toList(),
      last = (j['last'] as num?)?.toInt(),
      pause = j['pause'] == true;

  /// My mark this round, if I'm playing.
  String markOf(String id) => id == x ? 'X' : 'O';
}

class WaitingView {
  final String id, name;
  final bool online;
  WaitingView.fromJson(Map<String, dynamic> j)
    : id = '${j['id']}',
      name = '${j['name']}',
      online = j['online'] == true;
}

class GameState {
  final String code, word, phase, me, host;

  /// Game the host picked, or null while none is chosen yet.
  final String? game;
  final int n, v;
  final int max; // max players the host allows
  final int maxLimit; // highest max the chosen game allows
  final int turnTime; // seconds per turn
  final double? turnLeft; // seconds left in the current turn (while playing)
  final List<PlayerView> players;
  final String? turn;
  final List<int> called;
  final List<int>? board;
  final List<String> log;

  /// 'in', or 'waiting' while the host hasn't accepted us yet.
  final String status;
  final int? queue; // our place in the waiting line
  final List<WaitingView> waiting;
  final int buzz; // times I've been buzzed ("teacher's coming!")
  final String? buzzFrom;
  final TttView? ttt;

  GameState.fromJson(Map<String, dynamic> j)
    : code = '${j['code']}',
      // Servers from before game choice only had Bingo.
      game = j.containsKey('game') ? j['game'] as String? : 'bingo',
      n = (j['n'] as num).toInt(),
      max = (j['max'] as num?)?.toInt() ?? 10,
      maxLimit = (j['max_limit'] as num?)?.toInt() ?? 30,
      turnTime = (j['turn_time'] as num?)?.toInt() ?? 10,
      turnLeft = (j['turn_left'] as num?)?.toDouble(),
      word = '${j['word']}',
      phase = '${j['phase']}',
      me = '${j['me']}',
      host = '${j['host']}',
      players = [
        for (final p in (j['players'] as List))
          PlayerView.fromJson(p as Map<String, dynamic>),
      ],
      turn = j['turn'] as String?,
      called = [for (final c in (j['called'] as List)) (c as num).toInt()],
      board = (j['board'] as List?)?.map((e) => (e as num).toInt()).toList(),
      log = [for (final l in (j['log'] as List)) '$l'],
      v = (j['v'] as num?)?.toInt() ?? 0,
      status = j['status'] == 'waiting' ? 'waiting' : 'in',
      buzz = (j['buzz'] as num?)?.toInt() ?? 0,
      buzzFrom = j['buzz_from'] as String?,
      queue = (j['queue'] as num?)?.toInt(),
      waiting = [
        for (final w in (j['waiting'] as List? ?? const []))
          WaitingView.fromJson(w as Map<String, dynamic>),
      ],
      ttt = j['ttt'] is Map
          ? TttView.fromJson(j['ttt'] as Map<String, dynamic>)
          : null;

  bool get isHost => host == me;
  bool get isWaiting => status == 'waiting';
  List<PlayerView> get activePlayers => players.where((p) => !p.left).toList();
  bool get myTurn => phase == 'playing' && turn == me;
  PlayerView? get mePlayer => players.where((p) => p.id == me).firstOrNull;
  PlayerView? get turnPlayer => players.where((p) => p.id == turn).firstOrNull;
  int? get last => called.isEmpty ? null : called.last;
  List<String> get letters =>
      word.runes.map((r) => String.fromCharCode(r)).toList();
}

/// Which cells are called, and which sit on a completed line.
({List<bool> hit, List<bool> inLine}) completedCells(
  List<int> board,
  Set<int> called,
  int n,
) {
  final hit = [for (final v in board) called.contains(v)];
  final inLine = List<bool>.filled(n * n, false);
  void mark(List<int> cells) {
    if (cells.every((i) => hit[i])) {
      for (final i in cells) {
        inLine[i] = true;
      }
    }
  }

  for (var r = 0; r < n; r++) {
    mark([for (var c = 0; c < n; c++) r * n + c]);
  }
  for (var c = 0; c < n; c++) {
    mark([for (var r = 0; r < n; r++) r * n + c]);
  }
  mark([for (var i = 0; i < n; i++) i * n + i]);
  mark([for (var i = 0; i < n; i++) i * n + n - 1 - i]);
  return (hit: hit, inLine: inLine);
}
