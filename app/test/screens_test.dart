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
    expect(
      find.textContaining('10 players max is recommended'),
      findsOneWidget,
    );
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
    await tester.tap(find.text('Choose game'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a game'), findsOneWidget);
    expect(find.text('Bingo'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    show(stateJson()..['game'] = 'bingo');
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('Bingo'), findsOneWidget);
    expect(find.text('Tap to change'), findsOneWidget);
    expect(find.text('?'), findsNothing);
  });

  testWidgets('host lobby with join requests', (tester) async {
    show(stateJson());
    await pump(tester, RoomScreen(room: room, host: host));
    expect(find.text('JOIN REQUESTS (2)'), findsOneWidget);
    expect(find.text('Accept'), findsNWidgets(2));
    final page = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('Copy invite'),
      300,
      scrollable: page,
    );
    expect(find.text('Share invite'), findsNothing); // Linux test host
    await tester.scrollUntilVisible(
      find.text('PLAYERS (3/10)'),
      300,
      scrollable: page,
    );
    expect(find.text('PLAYERS (3/10)'), findsOneWidget);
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
    expect(find.text('Play again (2 waiting to join)'), findsOneWidget);
  });
}
