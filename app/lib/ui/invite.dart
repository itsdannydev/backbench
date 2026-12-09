import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import 'theme.dart';

/// The invite message sent with the QR image. [game] is the game's name,
/// or null if the host hasn't picked one yet.
String inviteText(String roomUrl, String code, [String? game]) =>
    '''🎉 Join my ${game == null ? '' : '$game '}game on Backbench!

1. Connect to the same Wi-Fi or hotspot as me
2. Open this link: $roomUrl
   (or scan the QR code with the Backbench app)

Room code: $code''';

/// Shares a QR image + link + invite text (WhatsApp, Telegram, SMS…).
/// On Linux, where files can't be shared, copies the text instead.
Future<void> shareInvite(String baseUrl, String code, [String? game]) async {
  final roomUrl = '$baseUrl/?room=$code';
  final text = inviteText(roomUrl, code, game);
  if (!Platform.isAndroid && !Platform.isIOS) {
    await Clipboard.setData(ClipboardData(text: text));
    toast('Invite copied. Paste it into any chat.');
    return;
  }
  try {
    final png = await inviteImage(roomUrl, code, game);
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/bingo_room_$code.png');
    await file.writeAsBytes(png, flush: true);
    await SharePlus.instance.share(
      ShareParams(
        text: text,
        subject: 'Join my ${game == null ? '' : '$game '}game',
        files: [XFile(file.path, mimeType: 'image/png')],
      ),
    );
  } on MissingPluginException {
    // The share plugin's native code isn't in the running app (happens after
    // adding the plugin and only hot-restarting).
    await Clipboard.setData(ClipboardData(text: text));
    toast('Sharing needs a full app restart. Invite copied instead.');
  } catch (e) {
    debugPrint('share with image failed: $e');
    // Fall back to text only if the image can't be made or shared.
    try {
      await SharePlus.instance.share(ShareParams(text: text));
    } catch (e2) {
      debugPrint('text share failed: $e2');
      await Clipboard.setData(ClipboardData(text: text));
      toast("Couldn't open the share menu. Invite copied instead.");
    }
  }
}

/// A shareable card: title, QR code, room code and address, on white so it
/// scans well from another phone's screen.
Future<Uint8List> inviteImage(
  String roomUrl,
  String code, [
  String? game,
]) async {
  const w = 720.0, qr = 560.0, h = 980.0;
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, const Rect.fromLTWH(0, 0, w, h));
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, w, h),
    Paint()..color = Colors.white,
  );

  void text(
    String s,
    double y,
    double size, {
    Color color = const Color(0xFF14121F),
    FontWeight weight = FontWeight.w700,
  }) {
    // Shrink to fit on one line rather than wrapping into the QR code.
    TextPainter layout(double fontSize) => TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          fontWeight: weight,
          letterSpacing: fontSize > 60 ? 10 : 1,
        ),
      ),
      maxLines: 1,
      textDirection: TextDirection.ltr,
    )..layout();
    var tp = layout(size);
    const maxWidth = w - 60;
    if (tp.width > maxWidth) tp = layout(size * maxWidth / tp.width);
    tp.paint(canvas, Offset((w - tp.width) / 2, y));
  }

  text(
    game == null ? 'Join my game!' : 'Join my ${game.toUpperCase()} game!',
    50,
    44,
    weight: FontWeight.w900,
  );
  canvas.save();
  canvas.translate((w - qr) / 2, 130);
  QrPainter(
    data: roomUrl,
    version: QrVersions.auto,
    errorCorrectionLevel: QrErrorCorrectLevel.M,
    eyeStyle: const QrEyeStyle(
      eyeShape: QrEyeShape.square,
      color: Color(0xFF000000),
    ),
    dataModuleStyle: const QrDataModuleStyle(
      dataModuleShape: QrDataModuleShape.square,
      color: Color(0xFF000000),
    ),
  ).paint(canvas, const Size(qr, qr));
  canvas.restore();
  text('ROOM', 715, 26, color: const Color(0xFF6B6785));
  text(code, 745, 96, color: const Color(0xFFE0A800), weight: FontWeight.w900);
  text(
    roomUrl.replaceFirst('http://', ''),
    870,
    28,
    color: const Color(0xFF3A3555),
    weight: FontWeight.w600,
  );
  text(
    'Connect to my Wi-Fi / hotspot first',
    916,
    22,
    color: const Color(0xFF6B6785),
    weight: FontWeight.w400,
  );

  final img = await rec.endRecording().toImage(w.toInt(), h.toInt());
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}
