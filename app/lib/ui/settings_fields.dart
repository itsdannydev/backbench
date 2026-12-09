import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Grid size (5–10) + word inputs, with the same auto-BINGO behaviour as the
/// web page: switching away from 5 clears "BINGO", switching back refills it.
class GridWordFields extends StatelessWidget {
  final int n;
  final TextEditingController word;
  final ValueChanged<int> onN;
  final VoidCallback onWordChanged;
  final FocusNode? wordFocus;

  const GridWordFields({
    super.key,
    required this.n,
    required this.word,
    required this.onN,
    required this.onWordChanged,
    this.wordFocus,
  });

  static void applyN(int newN, TextEditingController word) {
    final w = word.text.toUpperCase();
    if (w == 'BINGO' && newN != 5) {
      word.text = '';
    } else if (w.isEmpty && newN == 5) {
      word.text = 'BINGO';
    }
  }

  @override
  Widget build(BuildContext context) {
    final len = word.text.replaceAll(RegExp(r'\s'), '').runes.length;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FieldLabel('Grid N'),
            Container(
              height: 48,
              decoration: BoxDecoration(
                color: C.panel2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: C.edge),
              ),
              child: Row(
                children: [
                  _step(Icons.remove, n > 5 ? () => onN(n - 1) : null),
                  SizedBox(
                    width: 28,
                    child: Text(
                      '$n',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  _step(Icons.add, n < 10 ? () => onN(n + 1) : null),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FieldLabel(
                'Word',
                extra: Text(
                  '$len/$n',
                  style: TextStyle(
                    fontSize: 13,
                    color: len == n ? C.muted : C.hit,
                  ),
                ),
              ),
              SizedBox(
                height: 48,
                child: TextField(
                  controller: word,
                  focusNode: wordFocus,
                  maxLength: 10,
                  buildCounter: noCounter,
                  textCapitalization: TextCapitalization.characters,
                  autocorrect: false,
                  enableSuggestions: false,
                  inputFormatters: [_UpperCase()],
                  style: const TextStyle(fontSize: 17, letterSpacing: 1.5),
                  decoration: InputDecoration(hintText: '$n-letter word'),
                  onChanged: (_) => onWordChanged(),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _step(IconData icon, VoidCallback? onTap) => IconButton(
    onPressed: onTap,
    icon: Icon(icon, size: 20),
    color: C.ink,
    disabledColor: C.edge,
    visualDensity: VisualDensity.compact,
  );
}

class _UpperCase extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) => newValue.copyWith(text: newValue.text.toUpperCase());
}

const int recommendedMaxPlayers = 10;

/// Max players stepper (2–[limit]) with the "N is recommended" hint, which
/// turns yellow when the host goes above the recommendation. The
/// recommendation is 10, or the game's limit if that is lower. Games for
/// exactly 2 players show a plain note instead.
class MaxPlayersField extends StatelessWidget {
  final int value;
  final int limit;
  final ValueChanged<int> onChanged;
  const MaxPlayersField({
    super.key,
    required this.value,
    required this.onChanged,
    this.limit = 30,
  });

  @override
  Widget build(BuildContext context) {
    if (limit <= 2) {
      return const Text(
        'This game is for exactly 2 players.',
        style: TextStyle(fontSize: 13, color: C.muted),
      );
    }
    final recommended = recommendedMaxPlayers < limit
        ? recommendedMaxPlayers
        : limit;
    final over = value > recommended;
    Widget step(IconData icon, int to, bool enabled) => GestureDetector(
      // Long-press jumps by 5 so getting to 30 isn't 20 taps.
      onLongPress: enabled
          ? () => onChanged((to + (to - value) * 4).clamp(2, limit))
          : null,
      child: IconButton(
        onPressed: enabled ? () => onChanged(to) : null,
        icon: Icon(icon, size: 20),
        color: C.ink,
        disabledColor: C.edge,
        visualDensity: VisualDensity.compact,
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FieldLabel('Max players'),
            Container(
              height: 48,
              decoration: BoxDecoration(
                color: C.panel2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: C.edge),
              ),
              child: Row(
                children: [
                  step(Icons.remove, value - 1, value > 2),
                  SizedBox(
                    width: 28,
                    child: Text(
                      '$value',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  step(Icons.add, value + 1, value < limit),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              '$recommended players max is recommended on phones for '
              'best performance over the local network.',
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: over ? C.accent : C.muted,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Seconds per turn (5–60). When it runs out the server picks a random move.
class TurnTimeField extends StatelessWidget {
  final int value;
  final ValueChanged<int> onChanged;
  final String hint;
  const TurnTimeField({
    super.key,
    required this.value,
    required this.onChanged,
    this.hint =
        "If a player doesn't pick in time, a random number is called for "
        'them.',
  });

  @override
  Widget build(BuildContext context) {
    Widget step(IconData icon, int delta) {
      // Steps of 5 seconds (an old odd value snaps to the next multiple).
      final to = ((value + delta * 5) / 5).round() * 5;
      final enabled = to >= 5 && to <= 60 && to != value;
      return IconButton(
        onPressed: enabled ? () => onChanged(to.clamp(5, 60)) : null,
        icon: Icon(icon, size: 20),
        color: C.ink,
        disabledColor: C.edge,
        visualDensity: VisualDensity.compact,
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const FieldLabel('Secs per turn'),
            Container(
              height: 48,
              decoration: BoxDecoration(
                color: C.panel2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: C.edge),
              ),
              child: Row(
                children: [
                  step(Icons.remove, -1),
                  SizedBox(
                    width: 28,
                    child: Text(
                      '$value',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  step(Icons.add, 1),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              hint,
              style: const TextStyle(
                fontSize: 12,
                height: 1.35,
                color: C.muted,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A labelled − value + box.
class NumberStepper extends StatelessWidget {
  final String label;
  final int value, min, max, step;
  final ValueChanged<int> onChanged;
  final String Function(int)? format;

  /// Fill the available width (used when steppers sit in columns).
  final bool expand;
  const NumberStepper({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.step = 1,
    this.format,
    this.expand = false,
  });

  @override
  Widget build(BuildContext context) {
    Widget btn(IconData icon, int to) => IconButton(
      onPressed: to >= min && to <= max ? () => onChanged(to) : null,
      icon: Icon(icon, size: 20),
      color: C.ink,
      disabledColor: C.edge,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 30, height: 46),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FieldLabel(label),
        Container(
          height: 48,
          decoration: BoxDecoration(
            color: C.panel2,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: C.edge),
          ),
          child: Row(
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              btn(Icons.remove, value - step),
              Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: expand ? 0 : 30),
                  // Shrinks rather than wrapping if space is very tight.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      format?.call(value) ?? '$value',
                      maxLines: 1,
                      softWrap: false,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              btn(Icons.add, value + step),
            ],
          ),
        ),
      ],
    );
  }
}

const int tttMinSize = 3, tttMaxSize = 7;
const int tttMaxRounds = 10;

int tttDefaultWin(int size) => size == 3 ? 3 : 4;

/// Tic-tac-toe settings: grid size, marks in a row to win, rounds (even).
class TttFields extends StatelessWidget {
  final int size, win, rounds;
  final void Function(int size, int win, int rounds) onChanged;
  const TttFields({
    super.key,
    required this.size,
    required this.win,
    required this.rounds,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    // Long rows on big grids almost always end in a draw.
    final warn = win > 4 || (size > 3 && win == size);
    List<Widget> steppers(bool expand) => [
      NumberStepper(
        expand: expand,
        label: 'Grid',
        value: size,
        min: tttMinSize,
        max: tttMaxSize,
        format: (v) => '$v×$v',
        // Changing the grid resets "in a row" to its usual value.
        onChanged: (v) => onChanged(v, tttDefaultWin(v), rounds),
      ),
      NumberStepper(
        expand: expand,
        label: 'In a row',
        value: win,
        min: 3,
        max: size,
        onChanged: (v) => onChanged(size, v, rounds),
      ),
      NumberStepper(
        expand: expand,
        label: 'Rounds',
        value: rounds,
        min: 2,
        max: tttMaxRounds,
        step: 2,
        onChanged: (v) => onChanged(size, win, v),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Three columns when they fit (each needs ~92px), else wrap.
        LayoutBuilder(
          builder: (context, box) => box.maxWidth >= 3 * 92 + 2 * 8
              ? Row(
                  children: [
                    for (final (i, w) in steppers(true).indexed) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(child: w),
                    ],
                  ],
                )
              : Wrap(spacing: 8, runSpacing: 10, children: steppers(false)),
        ),
        if (size > 3) ...[
          const SizedBox(height: 8),
          Text(
            'On bigger grids keep "in a row" low (3 or 4). Otherwise almost '
            'every round ends in a draw.',
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: warn ? C.accent : C.muted,
            ),
          ),
        ],
        const SizedBox(height: 4),
        const Text(
          'Rounds are even so both players start the same number of times.',
          style: TextStyle(fontSize: 12, height: 1.35, color: C.muted),
        ),
      ],
    );
  }
}
