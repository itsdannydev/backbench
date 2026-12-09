import 'package:material_ui/material_ui.dart';

import '../ui/theme.dart';

/// A game the host can pick in the lobby. To add one: add its id and
/// player limit in server/engine.dart (and python-server/server.py, and the
/// web page's GAMES list), then add an entry here with its icon.
class GameInfo {
  final String id;
  final String name;
  final String blurb;
  final int maxPlayers;
  const GameInfo(this.id, this.name, this.blurb, this.maxPlayers);

  String get players => id == 'tournament'
      ? 'Several games'
      : id == 'championship'
      ? '2–8 players'
      : maxPlayers == 2
      ? '2 players'
      : '2–$maxPlayers players';
}

const List<GameInfo> games = [
  GameInfo(
    'bingo',
    'Bingo',
    'Take turns calling numbers. First to fill the word wins.',
    30,
  ),
  GameInfo(
    'tictactoe',
    'Tic-tac-toe',
    'Get marks in a row. Most rounds won takes the match.',
    2,
  ),
];

/// Not a game itself: a queue of games played one after another.
const GameInfo tournament = GameInfo(
  'tournament',
  'Tournament',
  'Queue up several games. Points for every place add up.',
  30,
);

/// Not a game itself: a knockout of 1v1 matches in one chosen game.
const GameInfo championship = GameInfo(
  'championship',
  'Championship',
  'Knockout 1v1 matches in one game. Last one standing wins.',
  8,
);

GameInfo? gameById(String? id) {
  if (id == tournament.id) return tournament;
  if (id == championship.id) return championship;
  for (final g in games) {
    if (g.id == id) return g;
  }
  return null;
}

/// Square icon for a game; a "?" when [id] is null or unknown.
class GameIcon extends StatelessWidget {
  final String? id;
  final double size;
  const GameIcon(this.id, {super.key, this.size = 48});

  @override
  Widget build(BuildContext context) {
    final Widget inner = switch (id) {
      'bingo' => CustomPaint(painter: _BingoIconPainter()),
      'tictactoe' => CustomPaint(painter: _TttIconPainter()),
      'tournament' => Icon(
        Icons.emoji_events,
        color: C.accent,
        size: size * 0.62,
      ),
      'championship' => CustomPaint(painter: _BracketIconPainter()),
      _ => Center(
        child: Text(
          '?',
          style: TextStyle(
            color: C.accent,
            fontSize: size * 0.55,
            fontWeight: FontWeight.w900,
            height: 1,
          ),
        ),
      ),
    };
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: C.bg,
        borderRadius: BorderRadius.circular(size * 0.22),
        border: Border.all(color: C.edge),
      ),
      child: inner,
    );
  }
}

/// Same design as the app icon: a 3×3 card with a struck diagonal.
class _BingoIconPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final card = Rect.fromLTWH(s * 0.18, s * 0.18, s * 0.64, s * 0.64);
    canvas.drawRRect(
      RRect.fromRectAndRadius(card, Radius.circular(s * 0.08)),
      Paint()..color = C.panel2,
    );
    final cell = s * 0.16, gap = s * 0.04;
    for (var r = 0; r < 3; r++) {
      for (var c = 0; c < 3; c++) {
        final color = r == c
            ? C.hit
            : (r == 0 && c == 2)
            ? C.accent
            : C.cellMyTurn;
        final rect = Rect.fromLTWH(
          card.left + gap + c * (cell + gap),
          card.top + gap + r * (cell + gap),
          cell,
          cell,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, Radius.circular(s * 0.03)),
          Paint()..color = color,
        );
      }
    }
    canvas.drawLine(
      Offset(card.left + gap, card.top + gap),
      Offset(card.right - gap, card.bottom - gap),
      Paint()
        ..color = Colors.white
        ..strokeWidth = s * 0.035
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_BingoIconPainter oldDelegate) => false;
}

/// A # grid with an X diagonal and two O's.
class _TttIconPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final grid = Paint()
      ..color = C.muted
      ..strokeWidth = s * 0.035
      ..strokeCap = StrokeCap.round;
    final a = s * 0.2, b = s * 0.8, third = (b - a) / 3;
    for (var i = 1; i < 3; i++) {
      canvas.drawLine(Offset(a + third * i, a), Offset(a + third * i, b), grid);
      canvas.drawLine(Offset(a, a + third * i), Offset(b, a + third * i), grid);
    }
    Offset mid(int r, int c) =>
        Offset(a + third * (c + 0.5), a + third * (r + 0.5));
    final xPaint = Paint()
      ..color = C.accent
      ..strokeWidth = s * 0.05
      ..strokeCap = StrokeCap.round;
    final d = third * 0.28;
    for (var i = 0; i < 3; i++) {
      final m = mid(i, i);
      canvas.drawLine(m - Offset(d, d), m + Offset(d, d), xPaint);
      canvas.drawLine(m - Offset(d, -d), m + Offset(d, -d), xPaint);
    }
    final oPaint = Paint()
      ..color = C.hit
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.045;
    canvas.drawCircle(mid(0, 2), third * 0.3, oPaint);
    canvas.drawCircle(mid(2, 0), third * 0.3, oPaint);
    canvas.drawLine(
      mid(0, 0) - Offset(d, d),
      mid(2, 2) + Offset(d, d),
      Paint()
        ..color = Colors.white
        ..strokeWidth = s * 0.03
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_TttIconPainter oldDelegate) => false;
}

/// The "Choose a game" popup. Returns the picked game's id. Games with fewer
/// seats than [players] are shown but can't be picked.
/// [withTournament] puts "Tournament" first (the lobby's game card); the
/// tournament's own "Add game" leaves it out.
Future<String?> pickGame(
  BuildContext context,
  String? current, {
  int players = 0,
  bool withTournament = true,
  String title = 'Choose a game',
}) {
  final list = [
    if (withTournament) ...[tournament, championship],
    ...games,
  ];
  return showDialog<String>(
    context: context,
    builder: (c) => Dialog(
      backgroundColor: C.panel,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 20, 18, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final g in list)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _GameTile(
                            game: g,
                            selected: g.id == current,
                            tooMany: players > g.maxPlayers,
                            onTap: () => Navigator.pop(c, g.id),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('Cancel'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// One row in the picker: icon, name, who it's for and a one-line blurb.
class _GameTile extends StatelessWidget {
  final GameInfo game;
  final bool selected, tooMany;
  final VoidCallback onTap;
  const _GameTile({
    required this.game,
    required this.selected,
    required this.tooMany,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooMany
          ? 'Too many players in the room for ${game.name}'
          : game.blurb,
      child: Material(
        color: C.panel2,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: tooMany ? null : onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? C.accent : Colors.transparent,
                width: 2,
              ),
            ),
            child: Opacity(
              opacity: tooMany ? 0.4 : 1,
              child: Row(
                children: [
                  GameIcon(game.id, size: 52),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          game.name,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          tooMany
                              ? 'Too many players for this game'
                              : game.blurb,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: tooMany ? C.hit : C.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    game.players,
                    style: const TextStyle(fontSize: 11.5, color: C.muted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A small knockout bracket: four lines joining into two, then one.
class _BracketIconPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final line = Paint()
      ..color = C.muted
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.045
      ..strokeCap = StrokeCap.round;
    final win = Paint()
      ..color = C.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.06
      ..strokeCap = StrokeCap.round;
    final x0 = s * 0.2, x1 = s * 0.42, x2 = s * 0.64, x3 = s * 0.8;
    final ys = [0.24, 0.4, 0.6, 0.76].map((f) => s * f).toList();
    for (var pair = 0; pair < 2; pair++) {
      final a = ys[pair * 2], b = ys[pair * 2 + 1], mid = (a + b) / 2;
      final p = Path()
        ..moveTo(x0, a)
        ..lineTo(x1, a)
        ..lineTo(x1, b)
        ..lineTo(x0, b)
        ..moveTo(x1, mid)
        ..lineTo(x2, mid);
      canvas.drawPath(p, pair == 0 ? win : line);
    }
    final m1 = (ys[0] + ys[1]) / 2, m2 = (ys[2] + ys[3]) / 2;
    canvas.drawPath(
      Path()
        ..moveTo(x2, m1)
        ..lineTo(x2, m2)
        ..moveTo(x2, s / 2)
        ..lineTo(x3, s / 2),
      win,
    );
    canvas.drawCircle(Offset(x3, s / 2), s * 0.06, Paint()..color = C.accent);
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}
