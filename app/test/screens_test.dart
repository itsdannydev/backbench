import 'package:flutter_test/flutter_test.dart';
import 'package:backbench/client/models.dart';
import 'package:backbench/client/room_controller.dart';
import 'package:backbench/host/host_controller.dart';
import 'package:backbench/ui/home_screen.dart';
import 'package:backbench/update/updater.dart';
import 'package:backbench/ui/room_screen.dart';
import 'package:backbench/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> stateJson({
  String phase = 'lobby',
  String status = 'in',
  String me = 'a',
  double? turnLeft,
}) {
  final playing = phase != 'lobby';
  return {
    'code': '427',
    'n': 5,
    'word': 'BINGO',
    'max': 10,
    'turn_time': 10,
    'turn_left': turnLeft,
    'phase': phase,
    'me': me,
    'host': 'a',
    'players': [
      for (final (i, id) in ['a', 'b', 'c'].indexed)
        {
          'id': id,
          'name': 'Player number $id with a long name',
          'online': i != 2,
          'left': false,
          'letters': playing ? i + 1 : 0,
          'rank': phase == 'over' ? i + 1 : null,
        },
    ],
    'turn': phase == 'playing' ? 'a' : null,
    'called': playing ? [3, 7, 12] : <int>[],
    'board': playing && status == 'in' ? List.generate(25, (i) => i + 1) : null,
    'log': ['Turn order: a → b → c', "Time's up - 12 picked for b"],
    'v': 1,
    'status': status,
    'queue': status == 'waiting' ? 2 : null,
    'waiting': [
      {'id': 'w1', 'name': 'Wanda', 'online': true},
      {'id': 'w2', 'name': 'Xavier', 'online': false},
    ],
  };
}

/// A 2-player tic-tac-toe room. I'm 'a'.
Map<String, dynamic> tttJson({
  String phase = 'playing',
  String? turn = 'a',
  List<String?>? cells,
  bool pause = false,
  List<int>? line,
  int size = 3,
}) {
  final j = stateJson(phase: phase, turnLeft: turn == null ? null : 8);
  j['game'] = 'tictactoe';
  j['max'] = 2;
  j['max_limit'] = 2;
  j['waiting'] = [];
  j['players'] = [
    for (final (i, id) in ['a', 'b'].indexed)
      {
        'id': id,
        'name': id == 'a' ? 'Ann' : 'Bob',
        'online': true,
        'left': false,
        'letters': 0,
        'rank': phase == 'over' ? i + 1 : null,
        'score': phase == 'over' ? 2 - 2 * i : i,
      },
  ];
  j['turn'] = phase == 'playing' ? turn : null;
  j['board'] = null;
  j['called'] = <int>[];
  j['ttt'] = {
    'size': size,
    'win': 3,
    'rounds': 4,
    'round': phase == 'lobby' ? 0 : 2,
    'cells': phase == 'lobby'
        ? null
        : cells ?? List<String?>.filled(size * size, null),
    'x': phase == 'lobby' ? null : 'a',
    'line': line,
    'last': null,
    'draws': 0,
    'pause': pause,
  };
  return j;
}

/// A 3-player tournament. I'm 'a' (the host).
Map<String, dynamic> tourJson({
  String phase = 'lobby',
  int index = -1,
  bool done = false,
}) {
  final j = stateJson(phase: phase);
  j['game'] = phase == 'lobby' ? 'tournament' : 'bingo';
  j['waiting'] = [];
  j['tour'] = {
    'queue': [
      {'id': 'g1', 'game': 'bingo', 'n': 5, 'word': 'BINGO', 'turn_time': 10},
      {'id': 'g2', 'game': 'bingo', 'n': 6, 'word': 'GAMING', 'turn_time': 15},
    ],
    'index': index,
    'scored': index >= 0 && phase == 'over',
    'done': done,
    'standings': index < 0
        ? []
        : [
            // a won this game but is behind overall
            {
              'id': 'a',
              'name': 'Ann',
              'left': false,
              'total': 17,
              'gained': 10,
              'place': 1,
            },
            {
              'id': 'b',
              'name': 'Bob',
              'left': false,
              'total': 20,
              'gained': 7,
              'place': 2,
            },
            {
              'id': 'c',
              'name': 'Cy',
              'left': true,
              'total': 5,
              'gained': null,
              'place': null,
            },
          ],
  };
  return j;
}

void main() {
  late RoomController room;
  late HostController host;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    room = RoomController(prefs);
    host = HostController(prefs);
  });

  Future<void> pump(WidgetTester tester, Widget screen) async {
    await tester.binding.setSurfaceSize(const Size(360, 780)); // small phone
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        scaffoldMessengerKey: scaffoldMessengerKey,
        home: screen,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }

  void show(Map<String, dynamic> j) {
    room.session = const Session('http://10.0.0.2:8000', '427', 't', false);
    room.state = GameState.fromJson(j);
  }

  testWidgets('home', (tester) async {
    await pump(tester, HomeScreen(room: room, host: host));
    expect(find.text('Create room'), findsOneWidget);
    expect(find.text('Max players'), findsNothing); // set in the room now
    expect(find.text('Secs per turn'), findsNothing); // set in the room now
    expect(find.textContaining('choose the game'), findsOneWidget);
    await tester.pumpWidget(const SizedBox()); // dispose discovery
  });

  testWidgets('update card', (tester) async {
    final up = Updater();
    final info = pickUpdate(
      {
        'version': '1.0.2',
        'build': 3,
        'notes': 'New app icon\nBuzz gives +5s',
        'apks': {
          'arm64-v8a': {
            'url': 'https://example.com/a.apk',
            'sha256': 'ab' * 32,
            'size': 18 * 1024 * 1024,
          },
        },
      },
      currentBuild: 2,
      abis: ['arm64-v8a'],
    )!;
    up.debugShow(info, UpdateStage.available);
    await pump(tester, HomeScreen(room: room, host: host, updater: up));
    expect(find.text('UPDATE AVAILABLE'), findsOneWidget);
    expect(find.text('v1.0.2'), findsOneWidget);
    expect(find.text('Update (18.0 MB)'), findsOneWidget);
    up.debugShow(info, UpdateStage.downloading, p: 0.42);
    await tester.pump();
    expect(find.text('42% of 18.0 MB'), findsOneWidget);
    expect(find.text('Downloading…'), findsOneWidget);
    up.debugShow(info, UpdateStage.available);
    await tester.pump();
    await tester.tap(find.text('Later'));
    await tester.pump();
    expect(find.text('UPDATE AVAILABLE'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('host picks a game', (tester) async {
    show(stateJson()..['game'] = null);
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('Choose game'), findsOneWidget);
    expect(find.text('?'), findsOneWidget);
    expect(find.text('Secs per turn'), findsNothing); // Bingo-only setting
    final start = find.ancestor(
      of: find.text('Start game'),
      matching: find.byType(FilledButton),
    );
    await tester.scrollUntilVisible(
      find.text('Start game'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
    expect(find.text('Choose a game first.'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Choose game'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Choose game'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose game'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a game'), findsOneWidget);
    expect(find.text('Bingo'), findsOneWidget);
    expect(find.text('Tic-tac-toe'), findsOneWidget);
    // 3 players in the room: tic-tac-toe (2 players) can't be picked.
    expect(
      find.byTooltip('Too many players in the room for Tic-tac-toe'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    show(stateJson()..['game'] = 'bingo');
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('Bingo'), findsOneWidget);
    expect(find.text('Tap to change · 2–30 players'), findsOneWidget);
    expect(find.text('?'), findsNothing);
  });

  testWidgets('host lobby with join requests', (tester) async {
    show(stateJson());
    await pump(tester, RoomScreen(room: room, host: host));
    // Requests live behind the bell in the header, not in the page.
    expect(find.text('Accept'), findsNothing);
    await tester.tap(find.byTooltip('2 waiting to join'));
    await tester.pumpAndSettle();
    expect(find.text('Join requests (2)'), findsOneWidget);
    expect(find.text('Accept'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(20, 700)); // close the dropdown
    await tester.pumpAndSettle();
    // Start and Leave are always on screen, without scrolling.
    expect(find.text('Start game').hitTestable(), findsOneWidget);
    expect(find.byTooltip('Leave room').hitTestable(), findsOneWidget);
    final page = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('PLAYERS (3/10)'),
      300,
      scrollable: page,
    );
    expect(find.text('PLAYERS (3/10)'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Invite'),
      -300,
      scrollable: page,
    );
    await tester.ensureVisible(find.text('Invite'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invite'));
    await tester.pumpAndSettle();
    expect(find.text('Copy invite'), findsOneWidget);
    expect(find.text('Share invite'), findsNothing); // Linux test host
  });

  testWidgets('waiting room', (tester) async {
    show(stateJson(status: 'waiting', me: 'w1'));
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.textContaining('to let you in'), findsOneWidget);
    expect(find.text('3/10'), findsOneWidget);
    expect(find.text('#2'), findsOneWidget);
  });

  testWidgets('my turn with timer', (tester) async {
    show(stateJson(phase: 'playing', turnLeft: 7.2));
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('7s left to pick'), findsOneWidget); // 7.2s - 0.3s
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('2s left to pick'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(find.textContaining("Time's up"), findsWidgets);
  });

  testWidgets('buzz button only next to the current player', (tester) async {
    show(stateJson(phase: 'playing', turnLeft: 9, me: 'b')); // a's turn
    await pump(tester, RoomScreen(room: room, host: host));
    final page = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('👩‍🏫 Buzz'),
      300,
      scrollable: page,
    );
    expect(find.text('👩‍🏫 Buzz'), findsOneWidget);
    expect(
      find.byTooltip(
        "Teacher's coming! Buzz Player number a with a long name's phone to hurry them up",
      ),
      findsOneWidget,
    );
  });

  testWidgets('no buzz button on my own turn', (tester) async {
    show(stateJson(phase: 'playing', turnLeft: 9)); // my turn
    await pump(tester, RoomScreen(room: room, host: host));
    final page = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('PLAYERS'),
      300,
      scrollable: page,
    );
    await tester.drag(page, const Offset(0, -200));
    await tester.pump();
    expect(find.text('👩‍🏫 Buzz'), findsNothing);
  });

  testWidgets('results overlay', (tester) async {
    show(stateJson(phase: 'over'));
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('Back to room (2 waiting to join)'), findsOneWidget);
  });

  testWidgets('tic-tac-toe lobby settings', (tester) async {
    final j = tttJson(phase: 'lobby')
      ..['players'] = (stateJson()['players'] as List).take(2).toList();
    show(j);
    await pump(tester, RoomScreen(room: room, host: host));
    final page = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Rounds'), 200, scrollable: page);
    expect(find.text('In a row'), findsOneWidget);
    // Small phone: the three steppers still sit side by side.
    expect(
      tester.getTopLeft(find.text('Rounds')).dy,
      tester.getTopLeft(find.text('Grid')).dy,
    );
    expect(find.text('3×3'), findsOneWidget);
    expect(find.textContaining('keep "in a row" low'), findsNothing);
    // Bigger grid -> the draw warning shows up.
    final plus = find.byIcon(Icons.add).first; // the Grid stepper
    await tester.ensureVisible(plus);
    await tester.pump();
    await tester.tap(plus);
    await tester.pump();
    expect(find.text('4×4'), findsOneWidget);
    expect(find.textContaining('keep "in a row" low'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('This game is for exactly 2 players.'),
      200,
      scrollable: page,
    );
    expect(find.textContaining('a random cell is played'), findsOneWidget);
  });

  testWidgets('tic-tac-toe my turn: pick then place', (tester) async {
    show(tttJson(cells: ['X', null, null, null, 'O', null, null, null, null]));
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('Your turn — place your X'), findsOneWidget);
    expect(find.text('Round 2 of 4 · 3 in a row'), findsOneWidget);
    expect(find.text('8s left to pick'), findsOneWidget);
    room.tapTttCell(5);
    await tester.pump();
    final page = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('Place X on C2'),
      200,
      scrollable: page,
    );
    expect(find.text('Place X on C2'), findsOneWidget);
    room.tapTttCell(0); // taken: ignored
    expect(room.selectedCell, 5);
  });

  testWidgets('tic-tac-toe round won pause', (tester) async {
    show(
      tttJson(
        turn: null,
        pause: true,
        line: [0, 1, 2],
        cells: ['X', 'X', 'X', 'O', 'O', null, null, null, null],
      ),
    );
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('You win round 2!'), findsOneWidget);
    expect(find.text('Next round starting…'), findsOneWidget);
  });

  testWidgets('tic-tac-toe results', (tester) async {
    show(tttJson(phase: 'over')..['host'] = 'b'); // not the host
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('You win 2–0!'), findsWidgets);
    expect(find.text('See board'), findsOneWidget);
    expect(find.text('Back to room'), findsOneWidget);
  });

  testWidgets('7x7 board fits a small phone', (tester) async {
    show(tttJson(size: 7));
    await pump(tester, RoomScreen(room: room, host: host));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tournament lobby: queue with settings and drag handles', (
    tester,
  ) async {
    show(tourJson());
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('Start tournament'), findsOneWidget);
    final page = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('Add game'),
      300,
      scrollable: page,
    );
    expect(find.text('6×6 · GAMING · 15s'), findsOneWidget);
    expect(find.byTooltip('Game settings'), findsNWidgets(2));
    expect(find.byIcon(Icons.drag_handle), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    // "Add game" leaves Tournament out of the list.
    await tester.tap(find.text('Add game'));
    await tester.pumpAndSettle();
    expect(find.text('Add a game'), findsOneWidget);
    expect(find.text('Tournament'), findsNothing);
    expect(find.text('Tic-tac-toe'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    // Per-game settings sheet.
    await tester.tap(find.byTooltip('Game settings').last);
    await tester.pumpAndSettle();
    expect(find.text('Game 2: Bingo'), findsOneWidget);
    expect(find.text('Remove from tournament'), findsOneWidget);
    await tester.tapAt(const Offset(180, 60)); // close the sheet
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove game'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tournament picker puts Tournament first', (tester) async {
    show(stateJson()..['game'] = null);
    await pump(tester, RoomScreen(room: room, host: host));
    final page = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('Choose game'),
      300,
      scrollable: page,
    );
    await tester.tap(find.text('Choose game'));
    await tester.pumpAndSettle();
    final first = tester.getTopLeft(find.text('Tournament'));
    final bingo = tester.getTopLeft(find.text('Bingo'));
    expect(first.dx < bingo.dx || first.dy < bingo.dy, isTrue);
  });

  testWidgets('tournament results animate into the standings', (tester) async {
    show(tourJson(phase: 'over', index: 0));
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('Bingo results'), findsOneWidget);
    expect(find.text('+10'), findsOneWidget);
    final annGame = tester
        .getTopLeft(find.textContaining('Ann', findRichText: true).first)
        .dy;
    final bobGame = tester
        .getTopLeft(find.textContaining('Bob', findRichText: true).first)
        .dy;
    expect(annGame < bobGame, isTrue); // Ann won this game
    await tester.pump(const Duration(milliseconds: 2700));
    await tester.pump(const Duration(milliseconds: 300)); // mid-animation
    final annMid = tester
        .getTopLeft(find.textContaining('Ann', findRichText: true).first)
        .dy;
    expect(annMid, greaterThan(annGame)); // sliding down…
    await tester.pumpAndSettle();
    expect(
      annMid,
      lessThan(
        tester
            .getTopLeft(find.textContaining('Ann', findRichText: true).first)
            .dy,
      ),
    ); // …and still going after that
    expect(find.text('Standings'), findsOneWidget);
    expect(find.text('20 pts'), findsOneWidget);
    expect(find.text('+7'), findsOneWidget);
    final annAll = tester
        .getTopLeft(find.textContaining('Ann', findRichText: true).first)
        .dy;
    final bobAll = tester
        .getTopLeft(find.textContaining('Bob', findRichText: true).first)
        .dy;
    expect(bobAll < annAll, isTrue); // Bob leads overall
    expect(find.text('Next game: Bingo'), findsOneWidget);
    expect(find.text('End tournament'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tournament final and leaderboard', (tester) async {
    show(tourJson(phase: 'over', index: 1, done: true)..['host'] = 'b');
    await pump(tester, RoomScreen(room: room, host: host));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Bob wins the tournament!'), findsOneWidget);
    expect(find.text('Back to room'), findsOneWidget);
    expect(find.text('End tournament'), findsNothing);
    await tester.tap(find.text('See boards'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Leaderboard'));
    await tester.pumpAndSettle();
    expect(find.text('LEADERBOARD'), findsOneWidget);
    expect(find.text('Tournament over'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('my results stay up after someone else goes back', (
    tester,
  ) async {
    final over = stateJson(phase: 'over')..['game'] = 'bingo';
    room.session = const Session('http://10.0.0.2:8000', '427', 't', false);
    room.state = GameState.fromJson(over);
    room.results = room.state;
    // Bob went back: the room is in the lobby, but I haven't.
    room.state = GameState.fromJson(
      stateJson()
        ..['game'] = 'bingo'
        ..['back'] = false,
    );
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.textContaining('Back to room'), findsOneWidget);
    expect(find.text('Start game'), findsNothing);
  });

  testWidgets('host started while I was on the results: Go now', (
    tester,
  ) async {
    room.session = const Session('http://10.0.0.2:8000', '427', 't', false);
    room.state = GameState.fromJson(stateJson(phase: 'over'));
    room.results = room.state;
    room.state = GameState.fromJson(
      stateJson()
        ..['game'] = 'bingo'
        ..['phase'] = 'starting'
        ..['start_left'] = 2.4
        ..['start_from'] = 'lobby'
        ..['back'] = false,
    );
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('The host has started the next game'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Go now'), findsOneWidget);
    await tester.pumpWidget(const SizedBox()); // stop the countdown timer
  });

  testWidgets('ready players wait for the others', (tester) async {
    final j = stateJson()
      ..['game'] = 'bingo'
      ..['phase'] = 'starting'
      ..['start_left'] = 3
      ..['start_from'] = 'lobby';
    (j['players'] as List)[2]['back'] = false;
    show(j);
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('Waiting for all players to join…'), findsOneWidget);
    expect(find.textContaining('Still on the results'), findsOneWidget);
    expect(find.text('Go now'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
