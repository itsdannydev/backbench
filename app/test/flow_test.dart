import 'package:backbench/client/models.dart';
import 'package:backbench/client/room_controller.dart';
import 'package:backbench/server/engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A real game on the engine, seen through the non-host player's client.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'host goes back first: my results stay; host starts: countdown',
    () async {
      var t = 1000.0;
      clock = () => t;
      final e = BingoEngine();
      final c = e.create({'build': 1, 'name': 'Host'});
      final code = c['code'] as String, host = c['token'] as String;
      final bob =
          e.join({'build': 1, 'code': code, 'name': 'Bob'})['token'] as String;
      final bobId = e.state(code, bob)['me'];
      Map<String, dynamic> act(
        String tok,
        String path, [
        Map<String, dynamic>? x,
      ]) => e.runAction(path, {'code': code, 'token': tok, ...?x});
      act(host, '/api/accept', {'id': bobId});
      act(host, '/api/game', {'game': 'bingo'});
      act(host, '/api/start');

      SharedPreferences.setMockInitialValues({});
      final room = RoomController(await SharedPreferences.getInstance());
      void poll() => room.debugApply(GameState.fromJson(e.state(code, bob)));

      poll();
      expect(room.shown!.phase, 'playing');
      e.rooms[code]!.phase = 'over'; // game ends
      poll();
      expect(room.shown!.phase, 'over');

      act(host, '/api/restart'); // host goes back
      poll();
      expect(room.state!.phase, 'lobby');
      expect(room.shown!.phase, 'over', reason: 'Bob still sees his results');

      t += 1;
      act(host, '/api/start'); // host starts while Bob is on results
      poll();
      expect(room.state!.phase, 'starting');
      expect(room.state!.back, false);
      expect(room.shown!.phase, 'over'); // results behind the "Go now" popup

      room.debugApply(GameState.fromJson(act(bob, '/api/ready')));
      expect(room.state!.phase, 'playing');
      expect(room.shown!.phase, 'playing');
      expect(room.shown!.board, isNotNull);
    },
  );
}
