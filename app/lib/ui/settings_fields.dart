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

/// Max players stepper (2–30) with the "10 is recommended" hint, which turns
/// yellow when the host goes above the recommendation.
class MaxPlayersField extends StatelessWidget {
  final int value;
  final ValueChanged<int> onChanged;
  const MaxPlayersField({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final over = value > recommendedMaxPlayers;
    Widget step(IconData icon, int to, bool enabled) => GestureDetector(
      // Long-press jumps by 5 so getting to 30 isn't 20 taps.
      onLongPress: enabled
          ? () => onChanged((to + (to - value) * 4).clamp(2, 30))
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
                  step(Icons.add, value + 1, value < 30),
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
              '$recommendedMaxPlayers players max is recommended on phones for '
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

/// Seconds per turn (5–60). When it runs out the server picks a random number.
class TurnTimeField extends StatelessWidget {
  final int value;
  final ValueChanged<int> onChanged;
  const TurnTimeField({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    Widget step(IconData icon, int delta) {
      final to = (value + delta).clamp(5, 60);
      final enabled = to != value;
      return GestureDetector(
        // Long-press jumps by 5s.
        onLongPress: enabled
            ? () => onChanged((value + delta * 5).clamp(5, 60))
            : null,
        child: IconButton(
          onPressed: enabled ? () => onChanged(to) : null,
          icon: Icon(icon, size: 20),
          color: C.ink,
          disabledColor: C.edge,
          visualDensity: VisualDensity.compact,
        ),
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
        const Expanded(
          child: Padding(
            padding: EdgeInsets.only(bottom: 2),
            child: Text(
              "If a player doesn't pick in time, a random number is called "
              'for them.',
              style: TextStyle(fontSize: 12, height: 1.35, color: C.muted),
            ),
          ),
        ),
      ],
    );
  }
}
