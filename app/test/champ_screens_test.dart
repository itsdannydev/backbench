import 'package:backbench/client/models.dart';
import 'package:backbench/client/room_controller.dart';
import 'package:backbench/host/host_controller.dart';
import 'package:backbench/server/engine.dart';
import 'package:backbench/ui/room_screen.dart';
import 'package:backbench/ui/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Championship screens, fed by a real championship on the engine.
void main() {
  late RoomController room;
  late HostController host;
  late BingoEngine e;
  late String code;
  late List<String> toks;
  var t = 1000.0;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    room = RoomController(prefs);
    host = HostController(prefs);
    t = 1000.0;
    clock = () => t;
    e = BingoEngine();
  });

  Map<String, dynamic> act(
    String tok,
    String path, [
    Map<String, dynamic>? x,
  ]) => e.runAction(path, {'code': code, 'token': tok, ...?x});

  void pollAll() {
    for (final tk in toks) {
      if (e.rooms[code]!.players.any((q) => q.token == tk && !q.left)) {
        e.state(code, tk);
      }
    }
  }

  // Wait out a match countdown while everyone keeps polling.
  void countdown() {
    for (var i = 0; i < champCountdown ~/ 3; i++) {
      t += 3;
      pollAll();
    }
  }

  /// [k] players (P0 hosts), Championship of [game].
  void setUpChamp(int k, String game) {
    final c = e.create({'name': 'Annabelle', 'build': 2});
    code = c['code'] as String;
    toks = [c['token'] as String];
    for (var i = 1; i < k; i++) {
      final tk =
          e.join({'code': code, 'name': 'Player $i', 'build': 2})['token']
              as String;
      act(toks[0], '/api/accept', {'id': e.state(code, tk)['me']});
      toks.add(tk);
    }
    act(toks[0], '/api/game', {'game': 'championship'});
    act(toks[0], '/api/champ', {'game': game});
  }

  Future<void> showAs(WidgetTester tester, String tok) async {
    room.session = Session('http://10.0.0.2:8000', code, tok, false);
    room.state = GameState.fromJson(e.state(code, tok));
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        scaffoldMessengerKey: scaffoldMessengerKey,
        home: RoomScreen(room: room, host: host),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  }

  String tokOf(String id) =>
      toks.firstWhere((tk) => e.state(code, tk)['me'] == id);

  testWidgets('lobby: choose the matches game; start text', (tester) async {
    setUpChamp(5, 'tictactoe');
    await showAs(tester, toks[0]);
    expect(find.text('Championship'), findsOneWidget);
    expect(find.text('Every match: Tic-tac-toe'), findsOneWidget);
    expect(find.text('Start championship'), findsOneWidget);
    expect(
      find.text('Players are drawn into a random bracket.'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('bracket + my match countdown, 8 players', (tester) async {
    setUpChamp(8, 'tictactoe');
    act(toks[0], '/api/start');
    await showAs(tester, toks[0]);
    expect(find.text('BRACKET'), findsWidgets);
    expect(find.text('Quarter-final'), findsOneWidget);
    expect(find.text('Final'), findsOneWidget);
    expect(find.text('3rd place'), findsOneWidget);
    expect(find.text('Your quarter-final'), findsOneWidget);
    expect(find.text('Start now'), findsOneWidget);
    expect(find.textContaining('Match starting in'), findsOneWidget);
    expect(find.text('End championship'), findsOneWidget); // host
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('in my match: the game screen with a match strip', (
    tester,
  ) async {
    setUpChamp(4, 'tictactoe');
    act(toks[0], '/api/start');
    countdown();
    await showAs(tester, toks[0]);
    expect(find.textContaining('Semi-final · vs'), findsOneWidget);
    expect(find.textContaining('Round 1 of'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('bingo match, then watching the other one', (tester) async {
    setUpChamp(4, 'bingo');
    act(toks[0], '/api/start');
    countdown();
    final c = e.rooms[code]!.champ!;
    final mine = c.matchOf(e.state(code, toks[0])['me'] as String)!;
    await showAs(tester, toks[0]);
    expect(find.textContaining('Semi-final · vs'), findsOneWidget);
    expect(find.textContaining('called'), findsWidgets);
    // End my match: a winner, then watch the other semi-final.
    mine.room!.phase = 'over';
    final me = e.rooms[code]!.players.firstWhere((q) => q.token == toks[0]);
    for (final q in mine.room!.players) {
      q.rank = identical(q, me) ? 2 : 1;
    }
    pollAll();
    final other = c.matches.firstWhere((m) => m.round == 0 && m != mine);
    act(toks[0], '/api/watch', {'match': other.id});
    await showAs(tester, toks[0]);
    expect(find.textContaining('Watching'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    expect(find.byTooltip(RegExp(r"^Show .*'s board$").pattern), findsNothing);
    expect(find.byIcon(Icons.swap_horiz), findsOneWidget);
    expect(find.text('Call'), findsNothing);
    // Stop watching: a semi-final loser plays for 3rd place.
    act(toks[0], '/api/watch', {'match': null});
    await showAs(tester, toks[0]);
    expect(find.text('Your 3rd-place match'), findsOneWidget);
    expect(find.textContaining('vs the loser of'), findsOneWidget);
    expect(find.text('LIVE MATCHES'), findsOneWidget);
    expect(find.text('Watch'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tie-break screen', (tester) async {
    setUpChamp(2, 'tictactoe');
    act(toks[0], '/api/start');
    countdown();
    final m = e.rooms[code]!.champ!.finalMatch;
    m.room!.phase = 'over';
    for (final q in m.room!.players) {
      q.rank = 1;
    }
    pollAll();
    await showAs(tester, toks[0]);
    expect(find.text('TIE-BREAK'), findsOneWidget);
    expect(find.text('Guess'), findsOneWidget);
    act(toks[0], '/api/guess', {'guess': 321});
    await showAs(tester, toks[0]);
    expect(find.textContaining('Your guess: 321'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('host ends it mid-match: the bracket stays up for everyone', (
    tester,
  ) async {
    setUpChamp(4, 'tictactoe');
    act(toks[0], '/api/start');
    countdown();
    // Player 1 is in a match when the host ends the championship.
    await showAs(tester, toks[1]);
    act(toks[0], '/api/restart');
    pollAll();
    await showAs(tester, toks[1]);
    expect(find.text('Championship ended'), findsOneWidget);
    expect(find.text('Back to room'), findsOneWidget);
    expect(find.text('End championship'), findsNothing);
    expect(e.state(code, toks[1])['phase'], 'over');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('champion and podium, then back to room', (tester) async {
    setUpChamp(4, 'tictactoe');
    act(toks[0], '/api/start');
    countdown();
    final c = e.rooms[code]!.champ!;
    void win(ChampMatch m, String w) {
      m.room!.phase = 'over';
      for (final q in m.room!.players) {
        q.rank = q.id == w ? 1 : 2;
      }
      pollAll();
    }

    win(c.at(0, 0)!, c.at(0, 0)!.a!);
    win(c.at(0, 1)!, c.at(0, 1)!.b!);
    countdown();
    win(c.finalMatch, c.finalMatch.a!);
    win(c.third!, c.third!.b!);
    final champId = c.finalMatch.winner!;
    await showAs(tester, tokOf(champId));
    expect(find.text('You are the champion!'), findsOneWidget);
    expect(find.textContaining('Runner-up'), findsOneWidget);
    expect(find.text('3rd place'), findsWidgets);
    expect(find.text('Back to room'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
