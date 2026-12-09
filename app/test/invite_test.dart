import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:backbench/ui/invite.dart';

void main() {
  test('invite text has link and code', () {
    final t = inviteText('http://192.168.43.1:8000/?room=427', '427');
    expect(t, contains('http://192.168.43.1:8000/?room=427'));
    expect(t, contains('Room code: 427'));
    expect(t, startsWith('🎉 Join my game on Backbench!'));
    expect(
      inviteText('http://x/?room=1', '1', 'Tic-tac-toe'),
      startsWith('🎉 Join my Tic-tac-toe game on Backbench!'),
    );
  });

  testWidgets('invite image renders a PNG', (tester) async {
    final png = await tester.runAsync(
      () => inviteImage('http://192.168.43.1:8000/?room=427', '427'),
    );
    expect(png, isNotNull);
    expect(png!.sublist(1, 4), 'PNG'.codeUnits);
    final out = Platform.environment['INVITE_PNG_OUT'];
    if (out != null) File(out).writeAsBytesSync(png);
  });
}
