import 'package:material_ui/material_ui.dart';

import '../ui/theme.dart';

/// A game the host can pick in the lobby. To add one: add its id to
/// `gameIds` in server/engine.dart (and GAMES in python-server/server.py),
/// then add an entry here with its icon.
class GameInfo {
  final String id;
  final String name;
  final String blurb;
  const GameInfo(this.id, this.name, this.blurb);
}

const List<GameInfo> games = [
  GameInfo(
    'bingo',
    'Bingo',
    'Take turns calling numbers. First to fill the word wins.',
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

/// The "Choose a game" popup. Returns the picked game's id.
Future<String?> pickGame(BuildContext context, String? current) {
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
  final bool selected;
  final VoidCallback onTap;
  const _GameTile({
    required this.game,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: game.blurb,
      child: InkWell(
        onTap: onTap,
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
          child: Column(
            children: [
              GameIcon(game.id, size: 56),
              const SizedBox(height: 8),
              Text(
                game.name,
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
