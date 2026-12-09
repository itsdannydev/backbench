import 'package:flutter_test/flutter_test.dart';
import 'package:backbench/net/lan.dart';
import 'package:backbench/server/engine.dart';

void main() {
  late BingoEngine e;
  late double t;

  setUp(() {
    t = 1000;
    clock = () => t;
    e = BingoEngine();
  });

  Map<String, dynamic> st(String code, String tok) => e.state(code, tok);

  ({String code, List<String> toks}) room(int players) {
    final c = e.create({'name': 'P0'});
    final toks = [c['token'] as String];
    e.runAction('/api/game', {
      'code': c['code'],
      'token': toks[0],
      'game': 'bingo',
    });
    for (var i = 1; i < players; i++) {
      final tok = e.join({'code': c['code'], 'name': 'P$i'})['token'] as String;
      final id = e.state(c['code'], tok)['me'];
      e.runAction('/api/accept', {
        'code': c['code'],
        'token': toks[0],
        'id': id,
      });
      toks.add(tok);
    }
    return (code: c['code'] as String, toks: toks);
  }

  String tokenOfTurn(String code, List<String> toks) {
    final s = st(code, toks[0]);
    return toks.firstWhere((tk) => st(code, tk)['me'] == s['turn']);
  }

  test('settings validation mirrors server.py', () {
    expect(() => cleanSettings(6, null), throwsA(isA<GameError>()));
    expect(cleanSettings('5', null), (5, 'BINGO'));
    expect(cleanSettings(7, ' r a i n b o w '), (7, 'RAINBOW'));
    expect(cleanName('  a   b  '), 'a b');
    expect(cleanName('x' * 30).length, 16);
  });

  test('identical boards finish together and share the place', () {
    final r = room(3);
    e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
    final rm = e.rooms[r.code]!;
    final same = List.generate(25, (i) => i + 1);
    for (final p in rm.players) {
      p.board = List.of(same);
    }
    // Call the first row; P0..P2 all complete 1 line each but need 5 lines.
    var num = 1;
    while (rm.phase == 'playing') {
      final tok = tokenOfTurn(r.code, r.toks);
      e.runAction('/api/call', {'code': r.code, 'token': tok, 'num': num++});
    }
    expect(rm.players.map((p) => p.rank), everyElement(1));
    expect(rm.log.any((l) => l.contains('got BINGO! (place 1)')), isTrue);
  });

  test('offline player is skipped after the timeout', () {
    final r = room(3);
    e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
    final rm = e.rooms[r.code]!;
    final stuck = rm.order[rm.turn];
    t += 25; // everyone silent for 25s
    // Only the others poll now.
    for (final tk in r.toks) {
      if (tk != stuck.token) st(r.code, tk);
    }
    expect(rm.order[rm.turn], isNot(same(stuck)));
    expect(rm.log.last, '${stuck.name} is offline - turn skipped');
  });

  test('host leaving mid-game hands over host and ends 2-player game', () {
    final r = room(2);
    e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
    final res = e.runAction('/api/leave', {'code': r.code, 'token': r.toks[0]});
    expect(res, {'gone': true});
    final s = st(r.code, r.toks[1]);
    expect(s['phase'], 'over');
    expect(s['host'], s['me']);
    final me = (s['players'] as List).firstWhere((p) => p['id'] == s['me']);
    expect(me['rank'], 1); // lone remaining player takes the next place
  });

  test('last player leaving deletes the room', () {
    final r = room(1);
    expect(e.runAction('/api/leave', {'code': r.code, 'token': r.toks[0]}), {
      'gone': true,
    });
    expect(e.rooms, isEmpty);
  });

  test('lobbySummaries lists every room with phase and waiting count', () {
    final a = room(2);
    final b = room(1);
    e.join({'code': b.code, 'name': 'Wanda'});
    e.runAction('/api/start', {'code': a.code, 'token': a.toks[0]});
    final s = {for (final r in e.lobbySummaries()) r['code']: r};
    expect(s[a.code]!['phase'], 'playing');
    expect(s[b.code]!['waiting'], 1);
    expect(s[b.code]!['players'], 1);
    expect(int.parse(a.code), inInclusiveRange(100, 999));
  });

  group('join approval', () {
    test('join waits until the host accepts', () {
      final r = room(1);
      final tok = e.join({'code': r.code, 'name': 'Wanda'})['token'];
      var me = st(r.code, tok);
      expect(me['status'], 'waiting');
      expect(me['queue'], 1);
      expect(me['board'], isNull);
      expect((me['players'] as List).length, 1);
      expect(st(r.code, r.toks[0])['waiting'], [
        {'id': me['me'], 'name': 'Wanda', 'online': true},
      ]);
      // Waiting players can't act, except to cancel.
      expect(
        () => e.runAction('/api/start', {'code': r.code, 'token': tok}),
        throwsA(isA<GameError>().having((x) => x.status, 'status', 403)),
      );
      // Only the host can accept.
      e.runAction('/api/accept', {
        'code': r.code,
        'token': r.toks[0],
        'id': me['me'],
      });
      me = st(r.code, tok);
      expect(me['status'], 'in');
      expect((me['players'] as List).length, 2);
      expect(me['waiting'], isEmpty);
    });

    test('declined player is told why', () {
      final r = room(1);
      final tok = e.join({'code': r.code, 'name': 'Wanda'})['token'];
      final id = st(r.code, tok)['me'];
      e.runAction('/api/reject', {
        'code': r.code,
        'token': r.toks[0],
        'id': id,
      });
      expect(
        () => st(r.code, tok),
        throwsA(
          isA<GameError>()
              .having(
                (x) => x.message,
                'msg',
                'The host declined your request.',
              )
              .having((x) => x.status, 'status', 403),
        ),
      );
    });

    test('can request during a game; accepted only in the lobby', () {
      final r = room(2);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      final tok = e.join({'code': r.code, 'name': 'Late'})['token'];
      final id = st(r.code, tok)['me'];
      expect(
        () => e.runAction('/api/accept', {
          'code': r.code,
          'token': r.toks[0],
          'id': id,
        }),
        throwsA(
          isA<GameError>().having(
            (x) => x.message,
            'msg',
            'You can let people in once this game ends.',
          ),
        ),
      );
    });

    test('cancel removes the request; stale requests expire', () {
      final r = room(1);
      final a = e.join({'code': r.code, 'name': 'A'})['token'];
      e.join({'code': r.code, 'name': 'B'});
      expect(e.runAction('/api/leave', {'code': r.code, 'token': a}), {
        'gone': true,
      });
      expect((st(r.code, r.toks[0])['waiting'] as List).length, 1);
      t += 61; // B stopped polling
      expect(st(r.code, r.toks[0])['waiting'], isEmpty);
    });

    test('names must be unique across players and waiting list', () {
      final r = room(1);
      e.join({'code': r.code, 'name': 'Wanda'});
      expect(
        () => e.join({'code': r.code, 'name': 'wanda'}),
        throwsA(isA<GameError>()),
      );
      expect(
        () => e.join({'code': r.code, 'name': 'p0'}),
        throwsA(isA<GameError>()),
      );
    });

    test('room and waiting line are capped', () {
      final r = room(defaultMaxPlayers);
      expect(
        () => e.join({'code': r.code, 'name': 'X'}),
        throwsA(
          isA<GameError>().having((x) => x.message, 'msg', 'Room is full.'),
        ),
      );
      final r2 = room(1);
      for (var i = 0; i < maxWaiting; i++) {
        e.join({'code': r2.code, 'name': 'W$i'});
      }
      expect(
        () => e.join({'code': r2.code, 'name': 'X'}),
        throwsA(isA<GameError>()),
      );
    });
  });

  group('max players', () {
    test('defaults to 10, host can pick 2–30', () {
      final r = room(1);
      expect(st(r.code, r.toks[0])['max'], 10);
      final c = e.create({'name': 'H', 'max': 30});
      expect(st(c['code'], c['token'])['max'], 30);
      for (final bad in [1, 31, 'x']) {
        expect(
          () => e.create({'name': 'H', 'max': bad}),
          throwsA(isA<GameError>()),
        );
      }
    });

    test('room fills at the host\'s limit', () {
      final c = e.create({'name': 'H', 'max': 3});
      final code = c['code'] as String, host = c['token'] as String;
      for (final name in ['A', 'B']) {
        final tok = e.join({'code': code, 'name': name})['token'];
        e.runAction('/api/accept', {
          'code': code,
          'token': host,
          'id': st(code, tok)['me'],
        });
      }
      expect(
        () => e.join({'code': code, 'name': 'C'}),
        throwsA(
          isA<GameError>().having((x) => x.message, 'm', 'Room is full.'),
        ),
      );
    });

    test('can\'t lower the limit below the current players', () {
      final r = room(4);
      expect(
        () => e.runAction('/api/settings', {
          'code': r.code,
          'token': r.toks[0],
          'n': 5,
          'max': 3,
        }),
        throwsA(
          isA<GameError>().having(
            (x) => x.message,
            'm',
            'There are already 4 players in the room.',
          ),
        ),
      );
      final v = e.runAction('/api/settings', {
        'code': r.code,
        'token': r.toks[0],
        'n': 5,
        'max': 4,
      });
      expect(v['max'], 4);
      // Settings without "max" (older clients) keep the current limit.
      final v2 = e.runAction('/api/settings', {
        'code': r.code,
        'token': r.toks[0],
        'n': 5,
      });
      expect(v2['max'], 4);
    });
  });

  group('turn timer', () {
    test('defaults to 10s and counts down', () {
      final r = room(2);
      var v = e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      expect(v['turn_time'], 10);
      expect(v['turn_left'], 10.0);
      t += 4;
      v = st(r.code, r.toks[0]);
      expect(v['turn_left'], 6.0);
      expect(v['called'], isEmpty);
    });

    test('picks a random uncalled number when time runs out', () {
      final r = room(3);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      final rm = e.rooms[r.code]!;
      final first = rm.order[rm.turn];
      // Everyone keeps polling (online), but nobody calls.
      t += 10.4; // inside the grace period: nothing yet
      for (final tk in r.toks) {
        st(r.code, tk);
      }
      expect(rm.called, isEmpty);
      t += 0.2;
      final v = st(r.code, r.toks[0]);
      expect(rm.called.length, 1);
      expect(rm.called.single, inInclusiveRange(1, 25));
      expect(
        rm.log.last,
        "Time's up - ${rm.called.single} picked for ${first.name}",
      );
      expect(rm.order[rm.turn], isNot(same(first)));
      expect(v['turn_left'], 10.0); // next player's timer restarted
    });

    test('auto-picks never repeat and the game still ends', () {
      final r = room(2);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      final rm = e.rooms[r.code]!;
      var guard = 0;
      while (rm.phase == 'playing' && guard++ < 100) {
        t += 11;
        for (final tk in r.toks) {
          st(r.code, tk);
        }
      }
      expect(rm.phase, 'over');
      expect(rm.called.toSet().length, rm.called.length);
    });

    test('host sets turn time 5–60', () {
      final c = e.create({'name': 'H', 'turn_time': 30});
      expect(st(c['code'], c['token'])['turn_time'], 30);
      for (final bad in [4, 61, 'x']) {
        expect(
          () => e.create({'name': 'H', 'turn_time': bad}),
          throwsA(isA<GameError>()),
        );
      }
      final v = e.runAction('/api/settings', {
        'code': c['code'],
        'token': c['token'],
        'n': 5,
        'turn_time': 5,
      });
      expect(v['turn_time'], 5);
      expect(v['turn_left'], isNull); // only set while playing
    });
  });

  group('buzz', () {
    test('buzzes the current player, with a cooldown', () {
      final r = room(3);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      final cur = tokenOfTurn(r.code, r.toks);
      final other = r.toks.firstWhere((x) => x != cur);
      final otherName = st(r.code, other)['players'].firstWhere(
        (p) => p['id'] == st(r.code, other)['me'],
      )['name'];
      expect(st(r.code, cur)['buzz'], 0);
      e.runAction('/api/buzz', {'code': r.code, 'token': other});
      final v = st(r.code, cur);
      expect(v['buzz'], 1);
      expect(v['buzz_from'], otherName);
      expect(
        () => e.runAction('/api/buzz', {'code': r.code, 'token': other}),
        throwsA(isA<GameError>()),
      ); // cooldown
      t += 3.1;
      e.runAction('/api/buzz', {'code': r.code, 'token': other});
      expect(st(r.code, cur)['buzz'], 2);
      expect(st(r.code, other)['buzz'], 0); // only the target is buzzed
    });

    test('buzz adds up to 5s, never past the turn time, once per turn', () {
      final r = room(3);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      final cur = tokenOfTurn(r.code, r.toks);
      final others = r.toks.where((x) => x != cur).toList();
      // 10s turn, buzzed with 8s left: back to 10s, not 13s.
      t += 2;
      e.runAction('/api/buzz', {'code': r.code, 'token': others[0]});
      expect(st(r.code, cur)['turn_left'], 10.0);
      expect(e.rooms[r.code]!.log.last, endsWith("teacher's coming! (+2s)"));
      // A second buzz in the same turn vibrates but adds no time.
      t += 6; // 4s left
      e.runAction('/api/buzz', {'code': r.code, 'token': others[1]});
      expect(st(r.code, cur)['turn_left'], 4.0);
      expect(st(r.code, cur)['buzz'], 2);
      expect(e.rooms[r.code]!.log.last, endsWith("teacher's coming!"));
      // Next turn: buzzed with 2s left gets the full +5s.
      e.runAction('/api/call', {'code': r.code, 'token': cur, 'num': 1});
      final next = tokenOfTurn(r.code, r.toks);
      final buzzer = r.toks.firstWhere((x) => x != next);
      t += 8; // 2s left (buzzer's 3s cooldown has long passed)
      e.runAction('/api/buzz', {'code': r.code, 'token': buzzer});
      expect(st(r.code, next)['turn_left'], 7.0);
    });

    test("can't buzz yourself or outside a game", () {
      final r = room(2);
      expect(
        () => e.runAction('/api/buzz', {'code': r.code, 'token': r.toks[1]}),
        throwsA(isA<GameError>()),
      );
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      final cur = tokenOfTurn(r.code, r.toks);
      expect(
        () => e.runAction('/api/buzz', {'code': r.code, 'token': cur}),
        throwsA(
          isA<GameError>().having(
            (x) => x.message,
            'm',
            "It's your turn - you can't buzz yourself.",
          ),
        ),
      );
    });
  });

  test('parseServerAddress', () {
    expect(parseServerAddress('192.168.1.5'), (
      'http://192.168.1.5:8000',
      null,
    ));
    expect(parseServerAddress('192.168.1.5:9000'), (
      'http://192.168.1.5:9000',
      null,
    ));
    expect(parseServerAddress('http://10.0.0.2:8000/?room=427'), (
      'http://10.0.0.2:8000',
      '427',
    ));
    expect(parseServerAddress('http://10.0.0.2:8000/?room=42'), (
      'http://10.0.0.2:8000',
      null,
    ));
    expect(parseServerAddress(''), isNull);
    expect(parseServerAddress('https://x.y'), isNull);
  });

  group('game choice', () {
    test('a new room has no game and cannot start', () {
      final c = e.create({'name': 'H'});
      final code = c['code'] as String, host = c['token'] as String;
      final tok = e.join({'code': code, 'name': 'A'})['token'];
      e.runAction('/api/accept', {
        'code': code,
        'token': host,
        'id': st(code, tok)['me'],
      });
      expect(st(code, host)['game'], isNull);
      expect(
        () => e.runAction('/api/start', {'code': code, 'token': host}),
        throwsA(
          isA<GameError>().having(
            (x) => x.message,
            'message',
            'Choose a game first.',
          ),
        ),
      );
      final v = e.runAction('/api/game', {
        'code': code,
        'token': host,
        'game': 'bingo',
      });
      expect(v['game'], 'bingo');
      expect(st(code, tok)['game'], 'bingo');
      e.runAction('/api/start', {'code': code, 'token': host});
      expect(st(code, host)['phase'], 'playing');
      expect(
        () => e.runAction('/api/game', {
          'code': code,
          'token': host,
          'game': 'bingo',
        }),
        throwsA(isA<GameError>()),
      );
    });

    test('only the host picks, only known games', () {
      final r = room(2);
      expect(
        () => e.runAction('/api/game', {
          'code': r.code,
          'token': r.toks[1],
          'game': 'bingo',
        }),
        throwsA(isA<GameError>()),
      );
      expect(
        () => e.runAction('/api/game', {
          'code': r.code,
          'token': r.toks[0],
          'game': 'chess',
        }),
        throwsA(
          isA<GameError>().having((x) => x.message, 'message', 'Unknown game.'),
        ),
      );
      expect(st(r.code, r.toks[0])['game'], 'bingo');
    });

    test('the choice survives Play again', () {
      final r = room(2);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      e.rooms[r.code]!.phase = 'over';
      e.runAction('/api/restart', {'code': r.code, 'token': r.toks[0]});
      final s = st(r.code, r.toks[0]);
      expect(s['phase'], 'lobby');
      expect(s['game'], 'bingo');
    });
  });

  group('per-game player limits', () {
    Map<String, dynamic> act(
      String code,
      String tok,
      String path, [
      Map<String, dynamic> extra = const {},
    ]) => e.runAction(path, {'code': code, 'token': tok, ...extra});

    test('picking a game clamps max and restores it after', () {
      final r = room(2); // bingo, max 10
      act(r.code, r.toks[0], '/api/settings', {'max': 20});
      expect(st(r.code, r.toks[0])['max'], 20);
      var s = act(r.code, r.toks[0], '/api/game', {'game': 'tictactoe'});
      expect(s['max'], 2);
      expect(s['max_limit'], 2);
      s = act(r.code, r.toks[0], '/api/game', {'game': 'bingo'});
      expect(s['max'], 20);
      expect(s['max_limit'], 30);
    });

    test("can't switch to a game with fewer seats than players", () {
      final r = room(3);
      expect(
        () => act(r.code, r.toks[0], '/api/game', {'game': 'tictactoe'}),
        throwsA(
          isA<GameError>().having(
            (x) => x.message,
            'message',
            'Tic-tac-toe is for up to 2 players. There are 3 in the room.',
          ),
        ),
      );
    });

    test('recommended max is min(10, game max)', () {
      expect(recommendedMaxFor(null), 10);
      expect(recommendedMaxFor('bingo'), 10);
      expect(recommendedMaxFor('tictactoe'), 2);
    });
  });

  group('tic-tac-toe', () {
    Map<String, dynamic> act(
      String code,
      String tok,
      String path, [
      Map<String, dynamic> extra = const {},
    ]) => e.runAction(path, {'code': code, 'token': tok, ...extra});

    ({String code, List<String> toks}) ttt({
      int size = 3,
      int win = 3,
      int rounds = 2,
    }) {
      final r = room(2);
      act(r.code, r.toks[0], '/api/game', {'game': 'tictactoe'});
      act(r.code, r.toks[0], '/api/settings', {
        'size': size,
        'win': win,
        'rounds': rounds,
        'turn_time': 5, // shorter than the disconnect timeout
      });
      act(r.code, r.toks[0], '/api/start');
      return r;
    }

    void place(({String code, List<String> toks}) r, int cell) =>
        act(r.code, tokenOfTurn(r.code, r.toks), '/api/place', {'cell': cell});

    test('win lines in every direction, any length', () {
      List<String?> b(String s) => [
        for (final ch in s.split('')) ch == '.' ? null : ch,
      ];
      expect(tttWinLine(b('XXX......'), 3, 3, 1), [0, 1, 2]);
      expect(tttWinLine(b('X...X...X'), 3, 3, 8), [0, 4, 8]);
      expect(tttWinLine(b('..X.X.X..'), 3, 3, 4), [2, 4, 6]);
      expect(tttWinLine(b('XX.......'), 3, 3, 0), isNull);
      // 4x4 with 3 in a row, vertical in the last column
      expect(tttWinLine(b('...X...X...X....'), 4, 3, 7), [3, 7, 11]);
      expect(tttCellName(0, 3), 'A1');
      expect(tttCellName(7, 4), 'D2');
    });

    test('settings validation', () {
      expect(cleanTtt(3, 3, 2), (3, 3, 2));
      expect(() => cleanTtt(8, 3, 2), throwsA(isA<GameError>()));
      expect(() => cleanTtt(4, 5, 2), throwsA(isA<GameError>()));
      expect(() => cleanTtt(4, 2, 2), throwsA(isA<GameError>()));
      expect(() => cleanTtt(3, 3, 3), throwsA(isA<GameError>()));
      expect(() => cleanTtt(3, 3, 12), throwsA(isA<GameError>()));
    });

    test('starters alternate, X is the starter, scores add up', () {
      final r = ttt(rounds: 4);
      var s = st(r.code, r.toks[0]);
      final first = s['turn'];
      expect(s['ttt']['x'], first);
      expect(s['ttt']['round'], 1);
      // Starter wins round 1 with the top row.
      for (final c in [0, 3, 1, 4, 2]) {
        place(r, c);
      }
      s = st(r.code, r.toks[0]);
      expect(s['ttt']['line'], [0, 1, 2]);
      expect(s['ttt']['pause'], true);
      expect(s['turn'], isNull);
      expect(s['turn_left'], isNull);
      t += tttRoundPause + 0.1;
      s = st(r.code, r.toks[0]);
      expect(s['ttt']['round'], 2);
      expect(s['ttt']['pause'], false);
      expect(s['turn'], isNot(first)); // the other player starts round 2
      expect(s['ttt']['x'], s['turn']);
      expect((s['ttt']['cells'] as List).every((c) => c == null), true);
      final scores = {for (final p in s['players']) p['id']: p['score']};
      expect(scores[first], 1);
    });

    test('a full board is a draw; equal wins draw the match', () {
      final r = ttt(rounds: 2);
      // X O X / X O O / O X X -> no line
      for (final c in [0, 1, 2, 4, 3, 5, 7, 6, 8]) {
        place(r, c);
      }
      var s = st(r.code, r.toks[0]);
      expect(s['ttt']['draws'], 1);
      expect(s['log'].last, 'Round 1 is a draw');
      t += tttRoundPause + 0.1;
      st(r.code, r.toks[0]);
      for (final c in [0, 1, 2, 4, 3, 5, 7, 6, 8]) {
        place(r, c);
      }
      s = st(r.code, r.toks[0]);
      expect(s['phase'], 'over');
      expect(s['players'].map((p) => p['rank']), [1, 1]);
      expect(s['log'], contains('Match drawn 0–0'));
    });

    test('most wins takes the match', () {
      final r = ttt(rounds: 2);
      final first = st(r.code, r.toks[0])['turn'];
      for (final c in [0, 3, 1, 4, 2]) {
        place(r, c); // starter wins round 1
      }
      t += tttRoundPause + 0.1;
      st(r.code, r.toks[0]);
      for (final c in [0, 3, 1, 4, 8, 5]) {
        place(r, c); // round 2: second starter's opponent (first) wins
      }
      final s = st(r.code, r.toks[0]);
      expect(s['phase'], 'over');
      final byId = {for (final p in s['players']) p['id']: p};
      expect(byId[first]['rank'], 1);
      expect(byId[first]['score'], 2);
      expect(
        (s['log'] as List).any((l) => '$l'.contains('wins the match 2–0')),
        true,
      );
    });

    test('time out places a random mark for the player', () {
      final r = ttt();
      final s0 = st(r.code, r.toks[0]);
      t += s0['turn_time'] + turnGrace + 0.1;
      final s = st(r.code, r.toks[0]);
      expect((s['ttt']['cells'] as List).where((c) => c == 'X').length, 1);
      expect(s['turn'], isNot(s0['turn']));
      expect('${s['log'].last}', startsWith("Time's up - "));
    });

    test('bingo actions are refused in tic-tac-toe and vice versa', () {
      final r = ttt();
      expect(
        () => act(r.code, tokenOfTurn(r.code, r.toks), '/api/call', {'num': 1}),
        throwsA(isA<GameError>()),
      );
      final b = room(2);
      act(b.code, b.toks[0], '/api/start');
      expect(
        () =>
            act(b.code, tokenOfTurn(b.code, b.toks), '/api/place', {'cell': 0}),
        throwsA(isA<GameError>()),
      );
    });

    test('leaving mid-match hands the win to the other player', () {
      final r = ttt();
      act(r.code, r.toks[1], '/api/leave');
      final s = st(r.code, r.toks[0]);
      expect(s['phase'], 'over');
      final me = (s['players'] as List).firstWhere((p) => p['id'] == s['me']);
      expect(me['rank'], 1);
    });
  });

  group('disconnects', () {
    Map<String, dynamic> act(
      String code,
      String tok,
      String path, [
      Map<String, dynamic> extra = const {},
    ]) => e.runAction(path, {'code': code, 'token': tok, ...extra});

    /// Advance time while [alive] keep polling every second.
    void wait(String code, List<String> alive, double secs) {
      for (var i = 0; i < secs.ceil(); i++) {
        t += 1;
        for (final tk in alive) {
          st(code, tk);
        }
      }
    }

    test('offline player is skipped after the grace period', () {
      final r = room(3);
      act(r.code, r.toks[0], '/api/settings', {'turn_time': 60});
      act(r.code, r.toks[0], '/api/start');
      final gone = tokenOfTurn(r.code, r.toks);
      final goneId = st(r.code, gone)['me'];
      final alive = r.toks.where((tk) => tk != gone).toList();
      wait(r.code, alive, offlineAfter + offlineGrace - 2);
      expect(st(r.code, alive[0])['turn'], goneId); // still trying
      wait(r.code, alive, 3);
      final s = st(r.code, alive[0]);
      expect(s['turn'], isNot(goneId));
      expect(s['log'], contains(endsWith('is offline - turn skipped')));
      expect(s['phase'], 'playing'); // 2 still connected: game goes on
    });

    test('coming back within the grace period keeps the turn', () {
      final r = room(3);
      act(r.code, r.toks[0], '/api/settings', {'turn_time': 60});
      act(r.code, r.toks[0], '/api/start');
      final gone = tokenOfTurn(r.code, r.toks);
      final goneId = st(r.code, gone)['me'];
      final alive = r.toks.where((tk) => tk != gone).toList();
      wait(r.code, alive, offlineAfter + offlineGrace - 2);
      st(r.code, gone); // reconnected
      wait(r.code, r.toks, 3);
      expect(st(r.code, alive[0])['turn'], goneId);
    });

    test('offline players get skipped, not a random call', () {
      final r = room(3);
      act(r.code, r.toks[0], '/api/settings', {'turn_time': 5});
      act(r.code, r.toks[0], '/api/start');
      final gone = tokenOfTurn(r.code, r.toks);
      final alive = r.toks.where((tk) => tk != gone).toList();
      wait(r.code, alive, 12);
      final s = st(r.code, alive[0]);
      final goneName = (s['players'] as List).firstWhere(
        (p) => p['id'] == st(r.code, gone)['me'],
      )['name'];
      expect(
        (s['log'] as List).where((l) => '$l'.contains('picked for $goneName')),
        isEmpty,
      );
    });

    for (final game in ['bingo', 'tictactoe']) {
      test('$game with two players: the connected one wins', () {
        final r = room(2);
        act(r.code, r.toks[0], '/api/game', {'game': game});
        act(r.code, r.toks[0], '/api/settings', {'turn_time': 60});
        act(r.code, r.toks[0], '/api/start');
        wait(r.code, [r.toks[0]], offlineAfter + offlineGrace - 1);
        expect(st(r.code, r.toks[0])['phase'], 'playing');
        wait(r.code, [r.toks[0]], 2);
        final s = st(r.code, r.toks[0]);
        expect(s['phase'], 'over');
        final me = (s['players'] as List).firstWhere((p) => p['id'] == s['me']);
        expect(me['rank'], 1);
        expect(s['log'], contains('P1 lost connection - P0 wins'));
      });
    }
  });

  group('back to room and turn time', () {
    Map<String, dynamic> act(
      String code,
      String tok,
      String path, [
      Map<String, dynamic> extra = const {},
    ]) => e.runAction(path, {'code': code, 'token': tok, ...extra});

    test('any player can go back to the room after a game', () {
      final r = room(2);
      act(r.code, r.toks[0], '/api/start');
      expect(
        () => act(r.code, r.toks[1], '/api/restart'),
        throwsA(isA<GameError>()), // still running
      );
      e.rooms[r.code]!.phase = 'over';
      final s = act(r.code, r.toks[1], '/api/restart');
      expect(s['phase'], 'lobby');
    });

    test("tic-tac-toe defaults to 20s, unless the host changed it", () {
      final r = room(2); // bingo, 10s
      var s = act(r.code, r.toks[0], '/api/game', {'game': 'tictactoe'});
      expect(s['turn_time'], 20);
      s = act(r.code, r.toks[0], '/api/game', {'game': 'bingo'});
      expect(s['turn_time'], 10);
      act(r.code, r.toks[0], '/api/settings', {'turn_time': 30});
      s = act(r.code, r.toks[0], '/api/game', {'game': 'tictactoe'});
      expect(s['turn_time'], 30);
    });
  });
}
