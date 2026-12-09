import 'package:material_ui/material_ui.dart';

/// Palette copied from index.html so app and browser players see the same game.
class C {
  static const bg = Color(0xFF14121F);
  static const panel = Color(0xFF1F1C30);
  static const panel2 = Color(0xFF2A2640);
  static const edge = Color(0xFF3A3555);
  static const ink = Color(0xFFF3F0FF);
  static const muted = Color(0xFF9C97B8);
  static const accent = Color(0xFFFFCF3F);
  static const accentInk = Color(0xFF1A1400);
  static const hit = Color(0xFFFF5D73);
  static const ok = Color(0xFF4ADE80);
  static const cellMyTurn = Color(0xFF3A3462);
  static const cellHit = Color(0xFF2B1F30);
  static const cellHitInk = Color(0xFFFF9FAE);
}

ThemeData buildTheme() {
  final base = ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    colorScheme: const ColorScheme.dark(
      surface: C.bg,
      primary: C.accent,
      onPrimary: C.accentInk,
      secondary: C.accent,
      error: C.hit,
      onSurface: C.ink,
    ),
    scaffoldBackgroundColor: C.bg,
  );
  OutlineInputBorder border(Color c, [double w = 1]) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: BorderSide(color: c, width: w),
  );
  return base.copyWith(
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: C.panel2,
      isDense: true,
      contentPadding: const EdgeInsets.all(12),
      hintStyle: const TextStyle(color: C.muted),
      enabledBorder: border(C.edge),
      focusedBorder: border(C.accent, 2),
      border: border(C.edge),
    ),
    textSelectionTheme: const TextSelectionThemeData(cursorColor: C.accent),
    dialogTheme: const DialogThemeData(backgroundColor: C.panel),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: Colors.white,
      contentTextStyle: TextStyle(
        color: Color(0xFF111111),
        fontWeight: FontWeight.w600,
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

// ---------------------------------------------------------------- widgets

class Section extends StatelessWidget {
  final String? title;
  final Widget child;
  final Widget? trailing;
  final CrossAxisAlignment align;
  const Section({
    super.key,
    this.title,
    required this.child,
    this.trailing,
    this.align = CrossAxisAlignment.stretch,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: C.panel,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: align,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Expanded(child: SectionTitle(title!)),
                  ?trailing,
                ],
              ),
            ),
          child,
        ],
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  final String text;
  const SectionTitle(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: const TextStyle(
      fontSize: 15,
      letterSpacing: 1.2,
      color: C.muted,
      fontWeight: FontWeight.w600,
    ),
  );
}

class FieldLabel extends StatelessWidget {
  final String text;
  final Widget? extra;
  const FieldLabel(this.text, {super.key, this.extra});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: C.muted),
          ),
        ),
        if (extra != null) ...[const SizedBox(width: 6), extra!],
      ],
    ),
  );
}

class BigButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool ghost;
  final IconData? icon;
  const BigButton(
    this.label, {
    super.key,
    this.onPressed,
    this.ghost = false,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    const pad = EdgeInsets.symmetric(vertical: 14, horizontal: 12);
    final text = Text(
      label,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontWeight: ghost ? FontWeight.w600 : FontWeight.w800,
        fontSize: 17,
      ),
    );
    final child = icon == null
        ? text
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 8),
              Flexible(child: text),
            ],
          );
    if (ghost) {
      return OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: C.ink,
          side: const BorderSide(color: C.edge),
          shape: shape,
          padding: pad,
        ),
        child: child,
      );
    }
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: C.accent,
        foregroundColor: C.accentInk,
        disabledBackgroundColor: C.accent.withValues(alpha: 0.4),
        disabledForegroundColor: C.accentInk.withValues(alpha: 0.6),
        shape: shape,
        padding: pad,
      ),
      child: child,
    );
  }
}

class Tag extends StatelessWidget {
  final String text;
  final bool bad;
  const Tag(this.text, {super.key, this.bad = false});
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(left: 6),
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: C.panel2,
      borderRadius: BorderRadius.circular(99),
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: 11, color: bad ? C.hit : C.muted),
    ),
  );
}

/// The app's name, on the home screen.
class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key});
  @override
  Widget build(BuildContext context) {
    return const Text.rich(
      TextSpan(
        style: TextStyle(
          fontWeight: FontWeight.w900,
          fontSize: 26,
          letterSpacing: 3,
        ),
        children: [
          TextSpan(text: 'BACK'),
          TextSpan(
            text: 'BENCH',
            style: TextStyle(color: C.accent),
          ),
        ],
      ),
    );
  }
}

/// The game's name, inside a Bingo room.
class Logo extends StatelessWidget {
  const Logo({super.key});
  @override
  Widget build(BuildContext context) {
    const s = TextStyle(
      fontWeight: FontWeight.w900,
      fontSize: 28,
      letterSpacing: 3.4,
    );
    return const Text.rich(
      TextSpan(
        style: s,
        children: [
          TextSpan(text: 'B'),
          TextSpan(
            text: 'I',
            style: TextStyle(color: C.accent),
          ),
          TextSpan(text: 'N'),
          TextSpan(
            text: 'G',
            style: TextStyle(color: C.accent),
          ),
          TextSpan(text: 'O'),
        ],
      ),
    );
  }
}

/// Centers content in a column no wider than the web client's 520px.
class PageBody extends StatelessWidget {
  final List<Widget> children;

  /// Pinned under the scrolling content (e.g. the lobby's Start button).
  final Widget? bottom;
  const PageBody({super.key, required this.children, this.bottom});
  @override
  Widget build(BuildContext context) {
    final list = ListView(
      padding: EdgeInsets.fromLTRB(14, 14, 14, bottom == null ? 48 : 16),
      children: children,
    );
    final b = bottom;
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: b == null
              ? list
              : Column(
                  children: [
                    Expanded(child: list),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                      decoration: const BoxDecoration(
                        color: C.bg,
                        border: Border(top: BorderSide(color: C.panel2)),
                      ),
                      child: b,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

String medal(int? r) => r == 1
    ? '🥇'
    : r == 2
    ? '🥈'
    : r == 3
    ? '🥉'
    : (r != null ? '#$r' : '–');

final scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

void toast(String msg) {
  final m = scaffoldMessengerKey.currentState;
  if (m == null) return;
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(msg, textAlign: TextAlign.center),
        duration: const Duration(milliseconds: 2600),
      ),
    );
}

Future<bool> confirm(
  BuildContext context,
  String question, {
  String ok = 'Leave',
}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      content: Text(question, style: const TextStyle(fontSize: 17)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Cancel', style: TextStyle(color: C.muted)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(c, true),
          child: Text(ok, style: const TextStyle(color: C.hit)),
        ),
      ],
    ),
  );
  return r ?? false;
}

/// TextField.buildCounter that hides the "3/16" character counter.
Widget? noCounter(
  BuildContext context, {
  required int currentLength,
  required int? maxLength,
  required bool isFocused,
}) => null;
