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

  String get players => maxPlayers == 2 ? '2 players' : '2–$maxPlayers players';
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

GameInfo? gameById(String? id) {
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
Future<String?> pickGame(
  BuildContext context,
  String? current, {
  int players = 0,
}) {
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      backgroundColor: C.panel,
      title: const Text('Choose a game'),
      content: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          for (final g in games)
            _GameTile(
              game: g,
              selected: g.id == current,
              tooMany: players > g.maxPlayers,
              onTap: () => Navigator.pop(c, g.id),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
}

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
      child: InkWell(
        onTap: tooMany ? null : onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          width: 96,
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
          decoration: BoxDecoration(
            color: C.panel2,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? C.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: Opacity(
            opacity: tooMany ? 0.4 : 1,
            child: Column(
              children: [
                GameIcon(game.id, size: 56),
                const SizedBox(height: 8),
                Text(
                  game.name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 2),
                Text(
                  game.players,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    color: tooMany ? C.hit : C.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
