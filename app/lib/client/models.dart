// Typed view of the JSON returned by /api/state and actions.

class PlayerView {
  final String id, name;
  final bool online, left;
  final int letters;
  final int? rank;
  final int score; // tic-tac-toe rounds won
  final bool back; // back in the room after the last game
  PlayerView.fromJson(Map<String, dynamic> j)
    : id = '${j['id']}',
      name = '${j['name']}',
      online = j['online'] == true,
      left = j['left'] == true,
      letters = (j['letters'] as num?)?.toInt() ?? 0,
      rank = (j['rank'] as num?)?.toInt(),
      score = (j['score'] as num?)?.toInt() ?? 0,
      back = j['back'] != false;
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
  final bool back; // I'm back in the room (not still on the last results)
  final double? startLeft; // while 'starting': seconds until the game starts
  final String? startFrom; // while 'starting': 'lobby' or 'over'

  final int? queue; // our place in the waiting line
  final List<WaitingView> waiting;
  final int buzz; // times I've been buzzed ("teacher's coming!")
  final String? buzzFrom;
  final TttView? ttt;
  final TourView? tour; // set when the room's game is a tournament
  final ChampView? champ; // set when the room's game is a championship

  /// Championship: my own match while it's being played, and the match I'm
  /// watching (seen from one of its players, read-only).
  final GameState? match, watch;
  final bool spectating; // this state is a watched match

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
      back = j['back'] != false,
      startLeft = (j['start_left'] as num?)?.toDouble(),
      startFrom = j['start_from'] as String?,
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
      tour = j['tour'] is Map
          ? TourView.fromJson(j['tour'] as Map<String, dynamic>)
          : null,
      champ = j['champ'] is Map
          ? ChampView.fromJson(j['champ'] as Map<String, dynamic>)
          : null,
      // A match's room code is internal ("427:3"): show the room's own.
      match = j['match'] is Map
          ? GameState.fromJson({
              ...(j['match'] as Map<String, dynamic>),
              'code': j['code'],
            })
          : null,
      watch = j['watch'] is Map
          ? GameState.fromJson({
              ...(j['watch'] as Map<String, dynamic>),
              'code': j['code'],
            })
          : null,
      spectating = j['spectating'] == true,
      ttt = j['ttt'] is Map
          ? TttView.fromJson(j['ttt'] as Map<String, dynamic>)
          : null;

  bool get isHost => host == me;
  bool get isWaiting => status == 'waiting';
  List<PlayerView> get activePlayers => players.where((p) => !p.left).toList();
  bool get myTurn => phase == 'playing' && turn == me && !spectating;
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

/// One game in a tournament's queue, with its own settings.
class TourEntry {
  final String id, game, word;
  final int n, size, win, rounds, turnTime;
  const TourEntry({
    required this.id,
    required this.game,
    this.n = 5,
    this.word = 'BINGO',
    this.size = 3,
    this.win = 3,
    this.rounds = 2,
    this.turnTime = 10,
  });

  factory TourEntry.fromJson(Map<String, dynamic> j) => TourEntry(
    id: '${j['id']}',
    game: '${j['game']}',
    n: (j['n'] as num?)?.toInt() ?? 5,
    word: (j['word'] as String?) ?? 'BINGO',
    size: (j['size'] as num?)?.toInt() ?? 3,
    win: (j['win'] as num?)?.toInt() ?? 3,
    rounds: (j['rounds'] as num?)?.toInt() ?? 2,
    turnTime: (j['turn_time'] as num?)?.toInt() ?? 10,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'game': game,
    if (game == 'bingo') ...{'n': n, 'word': word},
    if (game == 'tictactoe') ...{'size': size, 'win': win, 'rounds': rounds},
    'turn_time': turnTime,
  };

  TourEntry copyWith({
    int? n,
    String? word,
    int? size,
    int? win,
    int? rounds,
    int? turnTime,
  }) => TourEntry(
    id: id,
    game: game,
    n: n ?? this.n,
    word: word ?? this.word,
    size: size ?? this.size,
    win: win ?? this.win,
    rounds: rounds ?? this.rounds,
    turnTime: turnTime ?? this.turnTime,
  );

  /// "6×6 · GAMING · 10s" / "3×3 · 3 in a row · 2 rounds · 20s"
  String get summary => switch (game) {
    'bingo' => '$n×$n · $word · ${turnTime}s',
    'tictactoe' =>
      '$size×$size · $win in a row · $rounds rounds · ${turnTime}s',
    _ => '${turnTime}s',
  };
}

class TourStanding {
  final String id, name;
  final bool left;
  final int total;
  final int? gained, place; // from the last finished game
  const TourStanding({
    required this.id,
    required this.name,
    required this.left,
    required this.total,
    this.gained,
    this.place,
  });
  factory TourStanding.fromJson(Map<String, dynamic> j) => TourStanding(
    id: '${j['id']}',
    name: '${j['name']}',
    left: j['left'] == true,
    total: (j['total'] as num?)?.toInt() ?? 0,
    gained: (j['gained'] as num?)?.toInt(),
    place: (j['place'] as num?)?.toInt(),
  );
}

class TourView {
  final List<TourEntry> queue;
  final int index; // game being played or just finished; -1 in the lobby
  final bool scored, done;
  final List<TourStanding> standings;
  const TourView({
    required this.queue,
    required this.index,
    required this.scored,
    required this.done,
    required this.standings,
  });
  factory TourView.fromJson(Map<String, dynamic> j) => TourView(
    queue: [
      for (final e in (j['queue'] as List? ?? const []))
        TourEntry.fromJson(e as Map<String, dynamic>),
    ],
    index: (j['index'] as num?)?.toInt() ?? -1,
    scored: j['scored'] == true,
    done: j['done'] == true,
    standings: [
      for (final x in (j['standings'] as List? ?? const []))
        TourStanding.fromJson(x as Map<String, dynamic>),
    ],
  );

  bool get running => index >= 0;
  TourEntry? get current =>
      index >= 0 && index < queue.length ? queue[index] : null;

  /// Overall standings, best first, with competition places ("1, 1, 3").
  List<(int, TourStanding)> get ranked {
    final s = [...standings]..sort((a, b) => b.total.compareTo(a.total));
    return [
      for (final x in s) (1 + s.where((o) => o.total > x.total).length, x),
    ];
  }
}

// ---------------------------------------------------------------- championship

class TieBreakView {
  final int round;
  final double left; // seconds left to guess
  final List<String> guessed; // who has guessed this round
  final int? mine; // my guess this round
  final int? lastSecret; // previous round, revealed
  final Map<String, int> lastGuesses;

  TieBreakView.fromJson(Map<String, dynamic> j)
    : round = (j['round'] as num?)?.toInt() ?? 0,
      left = (j['left'] as num?)?.toDouble() ?? 0,
      guessed = [for (final g in (j['guessed'] as List? ?? const [])) '$g'],
      mine = (j['mine'] as num?)?.toInt(),
      lastSecret = ((j['last'] as Map?)?['secret'] as num?)?.toInt(),
      lastGuesses = {
        for (final e
            in ((j['last'] as Map?)?['guesses'] as Map? ?? const {}).entries)
          '${e.key}': (e.value as num).toInt(),
      };
}

class ChampMatchView {
  final int id, round, slot;
  final bool third;
  final String? a, b;
  final bool aKnown, bKnown;
  final String state; // waiting | ready | playing | tiebreak | done
  final String? winner, loser;
  final String how; // '' | bye | walkover | left | tiebreak
  final String score;
  final double? startLeft;
  final List<String> go; // while 'ready': players who tapped Start now
  final TieBreakView? tb;

  ChampMatchView.fromJson(Map<String, dynamic> j)
    : id = (j['id'] as num).toInt(),
      round = (j['round'] as num).toInt(),
      slot = (j['slot'] as num).toInt(),
      third = j['third'] == true,
      a = j['a'] as String?,
      b = j['b'] as String?,
      aKnown = j['a_known'] == true,
      bKnown = j['b_known'] == true,
      state = '${j['state']}',
      winner = j['winner'] as String?,
      loser = j['loser'] as String?,
      how = '${j['how'] ?? ''}',
      score = '${j['score'] ?? ''}',
      startLeft = (j['start_left'] as num?)?.toDouble(),
      go = [for (final x in (j['go'] as List?) ?? const []) '$x'],
      tb = j['tb'] is Map
          ? TieBreakView.fromJson(j['tb'] as Map<String, dynamic>)
          : null;

  bool get live => state == 'playing' || state == 'tiebreak';
  bool has(String id) => (aKnown && a == id) || (bKnown && b == id);
  String? opponentOf(String id) => a == id ? b : (b == id ? a : null);

  /// [score] with the winner's wins first ("2–1"), for sentences like
  /// "You beat Ann 2–1". [score] itself is in bracket order (a–b).
  String get winnerScore {
    final parts = score.split('–');
    return winner == b && parts.length == 2 ? '${parts[1]}–${parts[0]}' : score;
  }
}

class ChampView {
  final String? game;
  final int rounds;
  final bool done;
  final bool ended; // the host ended it early
  final int? mine, watching;
  final String? watchSide;
  final List<ChampMatchView> matches;

  ChampView.fromJson(Map<String, dynamic> j)
    : game = j['game'] as String?,
      rounds = (j['rounds'] as num?)?.toInt() ?? 0,
      done = j['done'] == true,
      ended = j['ended'] == true,
      mine = (j['mine'] as num?)?.toInt(),
      watching = (j['watching'] as num?)?.toInt(),
      watchSide = j['watch_side'] as String?,
      matches = [
        for (final m in (j['matches'] as List? ?? const []))
          ChampMatchView.fromJson(m as Map<String, dynamic>),
      ];

  bool get running => matches.isNotEmpty;
  ChampMatchView? get myMatch =>
      mine == null ? null : matches.where((m) => m.id == mine).firstOrNull;

  ChampMatchView? at(int round, int slot) => matches
      .where((m) => !m.third && m.round == round && m.slot == slot)
      .firstOrNull;
  ChampMatchView? get finalMatch => rounds == 0 ? null : at(rounds - 1, 0);
  ChampMatchView? get thirdMatch => matches.where((m) => m.third).firstOrNull;

  /// "Final", "Semi-final", "Quarter-final", "3rd place".
  String roundName(ChampMatchView m) {
    if (m.third) return '3rd place';
    return switch (rounds - 1 - m.round) {
      0 => 'Final',
      1 => 'Semi-final',
      2 => 'Quarter-final',
      _ => 'Round ${m.round + 1}',
    };
  }

  /// My most recent finished match (for "You beat Bob 2–0").
  ChampMatchView? lastDoneOf(String id) {
    ChampMatchView? best;
    for (final m in matches) {
      if (m.state == 'done' && m.has(id) && m.how != 'bye') {
        if (best == null || m.round > best.round || m.third) best = m;
      }
    }
    return best;
  }
}
