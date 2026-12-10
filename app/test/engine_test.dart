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
    final c = e.create({'build': 1, 'name': 'P0'});
    final toks = [c['token'] as String];
    e.runAction('/api/game', {
      'code': c['code'],
      'token': toks[0],
      'game': 'bingo',
    });
    for (var i = 1; i < players; i++) {
      final tok =
          e.join({'build': 1, 'code': c['code'], 'name': 'P$i'})['token']
              as String;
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

  test('names lose control characters and text-direction marks', () {
    expect(cleanName('\u0000\u0007<b>x</b>'), '<b>x</b>');
    expect(cleanName('\u202eevil'), 'evil');
    expect(cleanName('Ann\u200e'), 'Ann');
    expect(cleanName('A\u001cB'), 'A B'); // as Python's split() sees it
    expect(cleanName('A\ufeffB'), 'A B');
    expect(cleanName('👩‍🏫 Kim'), '👩‍🏫 Kim'); // emoji joiners stay
    expect(() => cleanName('\u200e\u202e'), throwsA(isA<GameError>()));
    // An invisible mark can't sneak a second "Ann" into the room.
    final r = room(1); // the host is called P0
    expect(
      () => e.join({'build': 1, 'code': r.code, 'name': 'P0\u200e'}),
      throwsA(isA<GameError>()),
    );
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
    e.join({'build': 1, 'code': b.code, 'name': 'Wanda'});
    e.runAction('/api/start', {'code': a.code, 'token': a.toks[0]});
    final s = {for (final r in e.lobbySummaries()) r['code']: r};
    expect(s[a.code]!['phase'], 'playing');
    expect(s[b.code]!['waiting'], 1);
    expect(s[b.code]!['players'], 1);
    expect(int.parse(a.code), inInclusiveRange(100, 999));
  });

  test('a room people keep checking in to is never idle', () {
    final a = room(2);
    final quiet = room(1);
    for (var i = 0; i < 4 * 60; i++) {
      t += 60; // four hours of polling, no actions
      st(a.code, a.toks[0]);
    }
    e.create({'build': 1, 'name': 'New'}); // creating a room purges idle ones
    expect(e.rooms.containsKey(a.code), isTrue);
    expect(e.rooms.containsKey(quiet.code), isFalse);
  });

  group('join approval', () {
    test('join waits until the host accepts', () {
      final r = room(1);
      final tok = e.join({
        'build': 1,
        'code': r.code,
        'name': 'Wanda',
      })['token'];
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
      final tok = e.join({
        'build': 1,
        'code': r.code,
        'name': 'Wanda',
      })['token'];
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
      final tok = e.join({'build': 1, 'code': r.code, 'name': 'Late'})['token'];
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
      final a = e.join({'build': 1, 'code': r.code, 'name': 'A'})['token'];
      e.join({'build': 1, 'code': r.code, 'name': 'B'});
      expect(e.runAction('/api/leave', {'code': r.code, 'token': a}), {
        'gone': true,
      });
      expect((st(r.code, r.toks[0])['waiting'] as List).length, 1);
      t += 61; // B stopped polling
      expect(st(r.code, r.toks[0])['waiting'], isEmpty);
    });

    test('names must be unique across players and waiting list', () {
      final r = room(1);
      e.join({'build': 1, 'code': r.code, 'name': 'Wanda'});
      expect(
        () => e.join({'build': 1, 'code': r.code, 'name': 'wanda'}),
        throwsA(isA<GameError>()),
      );
      expect(
        () => e.join({'build': 1, 'code': r.code, 'name': 'p0'}),
        throwsA(isA<GameError>()),
      );
    });

    test('room and waiting line are capped', () {
      final r = room(defaultMaxPlayers);
      expect(
        () => e.join({'build': 1, 'code': r.code, 'name': 'X'}),
        throwsA(
          isA<GameError>().having((x) => x.message, 'msg', 'Room is full.'),
        ),
      );
      final r2 = room(1);
      for (var i = 0; i < maxWaiting; i++) {
        e.join({'build': 1, 'code': r2.code, 'name': 'W$i'});
      }
      expect(
        () => e.join({'build': 1, 'code': r2.code, 'name': 'X'}),
        throwsA(isA<GameError>()),
      );
    });
  });

  group('max players', () {
    test('defaults to 10, host can pick 2–30', () {
      final r = room(1);
      expect(st(r.code, r.toks[0])['max'], 10);
      final c = e.create({'build': 1, 'name': 'H', 'max': 30});
      expect(st(c['code'], c['token'])['max'], 30);
      for (final bad in [1, 31, 'x']) {
        expect(
          () => e.create({'build': 1, 'name': 'H', 'max': bad}),
          throwsA(isA<GameError>()),
        );
      }
    });

    test('room fills at the host\'s limit', () {
      final c = e.create({'build': 1, 'name': 'H', 'max': 3});
      final code = c['code'] as String, host = c['token'] as String;
      for (final name in ['A', 'B']) {
        final tok = e.join({'build': 1, 'code': code, 'name': name})['token'];
        e.runAction('/api/accept', {
          'code': code,
          'token': host,
          'id': st(code, tok)['me'],
        });
      }
      expect(
        () => e.join({'build': 1, 'code': code, 'name': 'C'}),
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
      final c = e.create({'build': 1, 'name': 'H', 'turn_time': 30});
      expect(st(c['code'], c['token'])['turn_time'], 30);
      for (final bad in [4, 61, 'x']) {
        expect(
          () => e.create({'build': 1, 'name': 'H', 'turn_time': bad}),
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
      final c = e.create({'build': 1, 'name': 'H'});
      final code = c['code'] as String, host = c['token'] as String;
      final tok = e.join({'build': 1, 'code': code, 'name': 'A'})['token'];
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

  group('tournament', () {
    Map<String, dynamic> act(
      String code,
      String tok,
      String path, [
      Map<String, dynamic> extra = const {},
    ]) => e.runAction(path, {'code': code, 'token': tok, ...extra});

    test('points by place: 10 7 5 2, then 2 except joint last gets 0', () {
      List<int> pts(List<int> places) {
        final last = places.reduce((a, b) => a > b ? a : b);
        return [for (final p in places) tourPoints(p, last)];
      }

      expect(pts([1, 2]), [10, 7]);
      expect(pts([1, 1]), [10, 10]);
      expect(pts([1, 2, 3]), [10, 7, 5]);
      expect(pts([1, 2, 3, 4]), [10, 7, 5, 2]);
      expect(pts([1, 1, 3, 4, 4]), [10, 10, 5, 2, 2]);
      expect(pts([1, 1, 3, 4, 5, 5]), [10, 10, 5, 2, 0, 0]);
      expect(pts([1, 2, 3, 4, 5, 6, 7]), [10, 7, 5, 2, 2, 2, 0]);
      expect(
        placesFor([
          [1, 0],
          [1, 0],
          [1 << 20, -3],
          [1 << 20, -3],
          [1 << 20, -1],
        ]),
        [1, 1, 3, 3, 5],
      );
    });

    test('queue limits follow the room size', () {
      final r = room(3);
      act(r.code, r.toks[0], '/api/game', {'game': 'tournament'});
      expect(
        () => act(r.code, r.toks[0], '/api/tour', {
          'queue': [
            {'game': 'tictactoe'},
          ],
        }),
        throwsA(isA<GameError>()),
      );
      expect(
        () => act(r.code, r.toks[0], '/api/start'),
        throwsA(
          isA<GameError>().having((x) => x.message, 'msg', 'Add a game first.'),
        ),
      );
      final s = act(r.code, r.toks[0], '/api/tour', {
        'queue': [
          {'game': 'bingo', 'n': 6, 'word': 'GAMING'},
          {'game': 'bingo'},
        ],
      });
      final q = s['tour']['queue'] as List;
      expect(q.length, 2);
      expect(q[0]['word'], 'GAMING');
      expect(q[1]['turn_time'], 10);
      expect(s['max_limit'], 30);
    });

    test('ttt in the queue caps the room at 2', () {
      final r = room(2);
      act(r.code, r.toks[0], '/api/game', {'game': 'tournament'});
      final s = act(r.code, r.toks[0], '/api/tour', {
        'queue': [
          {'game': 'tictactoe', 'size': 4},
          {'game': 'bingo'},
        ],
      });
      expect(s['max_limit'], 2);
      expect(s['max'], 2);
      expect(s['tour']['queue'][0]['win'], 4);
      expect(s['tour']['queue'][0]['turn_time'], 20);
    });

    test('a full tournament: games in order, points add up, back to room', () {
      final r = room(2);
      final host = r.toks[0];
      act(r.code, host, '/api/game', {'game': 'tournament'});
      act(r.code, host, '/api/tour', {
        'queue': [
          {'game': 'tictactoe', 'turn_time': 5},
          {'game': 'bingo', 'turn_time': 5},
        ],
      });
      var s = act(r.code, host, '/api/start');
      expect(s['game'], 'tictactoe');
      expect(s['tour']['index'], 0);
      // Let the timer play every move until the match ends.
      var guard = 0;
      while (st(r.code, host)['phase'] == 'playing' && guard++ < 200) {
        t += 6;
        for (final tk in r.toks) {
          st(r.code, tk);
        }
      }
      s = st(r.code, host);
      expect(s['phase'], 'over');
      expect(s['tour']['scored'], true);
      final standings = s['tour']['standings'] as List;
      final totals = standings.map((x) => x['total']).toList()..sort();
      expect(totals, anyOf(equals([7, 10]), equals([10, 10])));
      expect(s['tour']['done'], false);
      expect(
        () => act(r.code, r.toks[1], '/api/next'),
        throwsA(isA<GameError>()),
      );
      // Only the host can end it early.
      expect(
        () => act(r.code, r.toks[1], '/api/restart'),
        throwsA(isA<GameError>()),
      );
      s = act(r.code, host, '/api/next');
      // The other player is still on the results: a short countdown.
      expect(s['phase'], 'starting');
      expect(s['back'], true);
      expect(st(r.code, r.toks[1])['back'], false);
      s = act(r.code, r.toks[1], '/api/ready'); // "Go now"
      expect(s['phase'], 'playing');
      expect(s['game'], 'bingo');
      expect(s['turn_time'], 5);
      guard = 0;
      while (st(r.code, host)['phase'] == 'playing' && guard++ < 200) {
        t += 6;
        for (final tk in r.toks) {
          st(r.code, tk);
        }
      }
      s = st(r.code, host);
      expect(s['tour']['done'], true);
      final sum = (s['tour']['standings'] as List).fold<int>(
        0,
        (a, x) => a + (x['total'] as int),
      );
      expect(sum, inInclusiveRange(34, 40)); // two games of 10+7 or 10+10
      s = act(r.code, r.toks[1], '/api/restart'); // anyone, once it's done
      expect(s['phase'], 'lobby');
      expect(s['game'], 'tournament');
      expect(s['tour']['index'], -1);
      expect((s['tour']['queue'] as List).length, 2);
    });

    test('bingo leftovers are placed by letters crossed', () {
      final r = room(5);
      final host = r.toks[0];
      act(r.code, host, '/api/game', {'game': 'tournament'});
      act(r.code, host, '/api/tour', {
        'queue': [
          {'game': 'bingo'},
        ],
      });
      act(r.code, host, '/api/start');
      final rm = e.rooms[r.code]!;
      // Fake the end: P0..P2 finished, P3 crossed 2 letters, P4 none.
      final ps = rm.order;
      ps[0].rank = 1;
      ps[1].rank = 1;
      ps[2].rank = 3;
      rm.calledSet = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10};
      ps[3].board = [for (var i = 1; i <= 25; i++) i]; // rows 1-2 done
      // P4: two called numbers per row and column, off both diagonals.
      final b = List<int>.filled(25, 0);
      var called = 1, other = 11;
      for (var row = 0; row < 5; row++) {
        for (var col = 0; col < 5; col++) {
          final c = (col - row + 5) % 5;
          b[row * 5 + col] = c == 1 || c == 2 ? called++ : other++;
        }
      }
      ps[4].board = b;
      rm.phase = 'over';
      final s = st(r.code, host);
      final by = {for (final x in s['tour']['standings'] as List) x['id']: x};
      expect([for (final p in ps) by[p.id]['gained']], [10, 10, 5, 2, 0]);
      expect([for (final p in ps) by[p.id]['place']], [1, 1, 3, 4, 5]);
      expect(s['tour']['done'], true);
    });

    test('nobody can be let in until the tournament ends', () {
      final r = room(2);
      final host = r.toks[0];
      act(r.code, host, '/api/game', {'game': 'tournament'});
      act(r.code, host, '/api/settings', {'max': 5});
      act(r.code, host, '/api/tour', {
        'queue': [
          {'game': 'bingo'},
          {'game': 'bingo'},
        ],
      });
      act(r.code, host, '/api/start');
      final w = e.join({'build': 1, 'code': r.code, 'name': 'Late'})['token'];
      final id = st(r.code, w)['me'];
      expect(
        () => act(r.code, host, '/api/accept', {'id': id}),
        throwsA(
          isA<GameError>().having(
            (x) => x.message,
            'msg',
            'You can let people in after the tournament.',
          ),
        ),
      );
    });
  });

  group('old clients (no build number)', () {
    // A room with a current host and a 1.0.0 guest that sends no build.
    ({String code, String host, String old}) mixed() {
      final c = e.create({'build': 2, 'name': 'Host'});
      final code = c['code'] as String, host = c['token'] as String;
      e.runAction('/api/game', {'code': code, 'token': host, 'game': 'bingo'});
      final old = e.join({'code': code, 'name': 'Old'})['token'] as String;
      final id = e.state(code, old)['me'];
      e.runAction('/api/accept', {'code': code, 'token': host, 'id': id});
      return (code: code, host: host, old: old);
    }

    test('never waited for, and never see the countdown', () {
      final r = mixed();
      e.runAction('/api/start', {'code': r.code, 'token': r.host});
      e.rooms[r.code]!.phase = 'over';
      e.state(r.code, r.host); // game over is noticed
      // Host goes back and starts again: no countdown for an old client.
      e.runAction('/api/restart', {'code': r.code, 'token': r.host});
      expect(e.state(r.code, r.old)['phase'], 'lobby'); // follows the room
      final s = e.runAction('/api/start', {'code': r.code, 'token': r.host});
      expect(s['phase'], 'playing');
    });

    test('see the lobby while current clients count down', () {
      final r = mixed();
      final bob = e.join({'build': 2, 'code': r.code, 'name': 'Bob'})['token'];
      final id = e.state(r.code, bob)['me'];
      e.runAction('/api/accept', {'code': r.code, 'token': r.host, 'id': id});
      e.runAction('/api/start', {'code': r.code, 'token': r.host});
      e.rooms[r.code]!.phase = 'over';
      e.state(r.code, r.host);
      e.runAction('/api/restart', {'code': r.code, 'token': r.host});
      // Bob (current) is still on his results, so the host gets a countdown.
      final s = e.runAction('/api/start', {'code': r.code, 'token': r.host});
      expect(s['phase'], 'starting');
      final o = e.state(r.code, r.old);
      expect(o['phase'], 'lobby');
      expect(o['start_left'], isNull);
      expect(e.state(r.code, bob)['phase'], 'starting');
      t += 3.1;
      expect(e.state(r.code, r.old)['phase'], 'playing');
    });

    test('the build number is remembered from any request', () {
      final r = mixed();
      expect(e.rooms[r.code]!.players[1].build, 0);
      e.state(r.code, r.old, '5');
      expect(e.rooms[r.code]!.players[1].build, 5);
      e.state(r.code, r.old, 'junk'); // ignored
      expect(e.rooms[r.code]!.players[1].build, 5);
    });
  });

  group('back to room is per player', () {
    Map<String, dynamic> act(
      String code,
      String tok,
      String path, [
      Map<String, dynamic> extra = const {},
    ]) => e.runAction(path, {'code': code, 'token': tok, ...extra});

    ({String code, List<String> toks}) finished(int k) {
      final r = room(k);
      act(r.code, r.toks[0], '/api/start');
      e.rooms[r.code]!.phase = 'over';
      for (final tk in r.toks) {
        st(r.code, tk); // everyone sees the results
      }
      return r;
    }

    test('only the player who taps it goes back', () {
      final r = finished(3);
      expect(
        [for (final tk in r.toks) st(r.code, tk)['back']],
        [false, false, false],
      );
      var s = act(r.code, r.toks[1], '/api/restart');
      expect(s['phase'], 'lobby');
      expect(s['back'], true);
      expect(st(r.code, r.toks[0])['back'], false); // host still on results
      s = act(r.code, r.toks[0], '/api/restart');
      expect(s['back'], true);
      expect(st(r.code, r.toks[2])['back'], false);
    });

    test('host starts: laggards get 3s, or start as soon as all are in', () {
      final r = finished(3);
      act(r.code, r.toks[0], '/api/restart');
      var s = act(r.code, r.toks[0], '/api/start');
      expect(s['phase'], 'starting');
      expect(s['start_left'], 3);
      expect(s['start_from'], 'lobby');
      t += 1;
      expect(st(r.code, r.toks[1])['phase'], 'starting');
      act(r.code, r.toks[1], '/api/ready');
      expect(st(r.code, r.toks[0])['phase'], 'starting'); // P2 still out
      t += 2.1;
      s = st(r.code, r.toks[2]);
      expect(s['phase'], 'playing');
      expect(s['board'], isNotNull);
      expect(s['back'], true);
    });

    test('everyone back: the game starts right away', () {
      final r = finished(2);
      act(r.code, r.toks[1], '/api/restart');
      act(r.code, r.toks[0], '/api/restart');
      expect(act(r.code, r.toks[0], '/api/start')['phase'], 'playing');
    });

    test('everyone else leaves during the countdown', () {
      final r = finished(2);
      act(r.code, r.toks[0], '/api/restart');
      act(r.code, r.toks[0], '/api/start');
      act(r.code, r.toks[1], '/api/leave');
      final s = st(r.code, r.toks[0]);
      expect(s['phase'], 'lobby');
      expect((s['players'] as List).length, 1);
    });
  });

  group('championship', () {
    // A room of [k] players with Championship chosen, playing [game].
    ({String code, List<String> toks, List<String> ids}) champ(
      int k, {
      String game = 'tictactoe',
    }) {
      final r = room(k);
      Map<String, dynamic> host(String path, [Map<String, dynamic>? x]) =>
          e.runAction(path, {'code': r.code, 'token': r.toks[0], ...?x});
      host('/api/game', {'game': 'championship'});
      host('/api/champ', {'game': game});
      host('/api/settings', {'size': 3, 'win': 3, 'rounds': 2});
      final ids = [for (final t in r.toks) st(r.code, t)['me'] as String];
      return (code: r.code, toks: r.toks, ids: ids);
    }

    /// Everyone still in checks in (so nobody counts as disconnected) and
    /// the first one's view is returned.
    Map<String, dynamic> pollAll(String code, Iterable<String> toks) {
      Map<String, dynamic>? first;
      for (final tk in toks) {
        final room = e.rooms[code];
        if (room == null) break;
        if (room.players.any((q) => q.token == tk && !q.left)) {
          final v = e.state(code, tk);
          first ??= v;
        }
      }
      return first!;
    }

    // Wait out a match countdown while everyone keeps polling.
    void countdown(String code, Iterable<String> toks) {
      for (var i = 0; i < champCountdown ~/ 3; i++) {
        t += 3;
        pollAll(code, toks);
      }
    }

    Map<String, dynamic> champOf(String code, String tok) =>
        st(code, tok)['champ'] as Map<String, dynamic>;

    List<Map<String, dynamic>> matches(String code, String tok) => [
      for (final m in champOf(code, tok)['matches'] as List)
        m as Map<String, dynamic>,
    ];

    /// Play [m]'s tic-tac-toe match so that [winnerId] wins both rounds.
    void winTtt(
      String code,
      Map<String, String> tokOf,
      Room g,
      String winnerId,
    ) {
      while (g.phase == 'playing') {
        if (g.tPauseSince != null) {
          t += 3.1;
          pollAll(code, tokOf.values);
          continue;
        }
        final p = g.order[g.turn];
        // The winner fills the top row; the loser scatters (3, 7, 5 never
        // make a line), so the winner takes every round.
        final mine = p.id == winnerId ? const [0, 1, 2] : const [3, 7, 5, 6, 8];
        final cell = mine.firstWhere((x) => g.tCells[x] == null);
        e.runAction('/api/place', {
          'code': code,
          'token': tokOf[p.id],
          'cell': cell,
        });
        pollAll(code, tokOf.values);
      }
    }

    test('bracket: byes spread, 3rd place from 4 players', () {
      expect(byeOrder(4), [0, 2, 1, 3]);
      for (final (k, total, third) in [
        (2, 1, false),
        (3, 3, false),
        (4, 4, true),
        (5, 8, true),
        (8, 8, true),
      ]) {
        e = BingoEngine();
        final r = champ(k);
        e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
        final ms = matches(r.code, r.toks[0]);
        expect(ms.length, total, reason: '$k players');
        expect(ms.any((m) => m['third'] == true), third, reason: '$k players');
        // Every player is placed exactly once in round 1.
        final placed = [
          for (final m in ms.where((m) => m['round'] == 0)) ...[m['a'], m['b']],
        ].whereType<String>().toSet();
        expect(placed, r.ids.toSet(), reason: '$k players');
        final byes = ms.where((m) => m['how'] == 'bye').length;
        var size = 2;
        while (size < k) {
          size *= 2;
        }
        expect(byes, size - k, reason: '$k players');
      }
    });

    test('limits: max 8, a game must be chosen, no late joins', () {
      final r = room(9);
      expect(
        () => e.runAction('/api/game', {
          'code': r.code,
          'token': r.toks[0],
          'game': 'championship',
        }),
        throwsA(isA<GameError>()),
      );
      e = BingoEngine();
      final c = room(3);
      e.runAction('/api/game', {
        'code': c.code,
        'token': c.toks[0],
        'game': 'championship',
      });
      expect(st(c.code, c.toks[0])['max_limit'], 8);
      expect(
        () => e.runAction('/api/start', {'code': c.code, 'token': c.toks[0]}),
        throwsA(
          isA<GameError>().having((x) => x.message, 'msg', contains('game')),
        ),
      );
    });

    test('a 4-player championship: countdown, matches, final, 3rd place', () {
      final r = champ(4);
      final tokOf = {for (var i = 0; i < 4; i++) r.ids[i]: r.toks[i]};
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      var ms = matches(r.code, r.toks[0]);
      expect(ms.where((m) => m['state'] == 'ready').length, 2);
      expect(ms.first['start_left'], champCountdown);
      // Nobody can move during the countdown.
      expect(
        () => e.runAction('/api/place', {
          'code': r.code,
          'token': r.toks[0],
          'cell': 0,
        }),
        throwsA(isA<GameError>()),
      );
      countdown(r.code, r.toks);
      ms = matches(r.code, r.toks[0]);
      expect(ms.where((m) => m['state'] == 'playing').length, 2);
      // Both semi-finals run at the same time; each player sees their own.
      final c = e.rooms[r.code]!.champ!;
      for (final m in c.matches.where((m) => m.round == 0)) {
        final mine = st(r.code, tokOf[m.a]!);
        expect(mine['match'], isNotNull);
        expect(mine['match']['game'], 'tictactoe');
        winTtt(r.code, tokOf, m.room!, m.a!);
        expect(m.state, 'done');
        expect(m.winner, m.a);
        expect(m.score, '2–0');
      }
      pollAll(r.code, r.toks);
      final f = c.finalMatch, third = c.third!;
      expect([f.a, f.b], [c.at(0, 0)!.a, c.at(0, 1)!.a]);
      expect([third.a, third.b], [c.at(0, 0)!.b, c.at(0, 1)!.b]);
      expect(f.state, 'ready');
      countdown(r.code, r.toks);
      winTtt(r.code, tokOf, f.room!, f.b!);
      winTtt(r.code, tokOf, third.room!, third.a!);
      final s = pollAll(r.code, r.toks);
      expect(s['phase'], 'over');
      expect(s['champ']['done'], true);
      expect(f.winner, c.at(0, 1)!.a);
      expect(s['log'].last, contains('is the champion'));
    });

    test('the log puts the winner\'s score first, the bracket keeps a–b', () {
      final r = champ(2);
      final tokOf = {for (var i = 0; i < 2; i++) r.ids[i]: r.toks[i]};
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      countdown(r.code, r.toks);
      final c = e.rooms[r.code]!.champ!;
      final f = c.finalMatch;
      winTtt(r.code, tokOf, f.room!, f.b!); // the bottom player wins 2–0
      final s = pollAll(r.code, r.toks);
      final names = {for (final p in s['players'] as List) p['id']: p['name']};
      expect(f.score, '0–2');
      expect(s['log'], contains('${names[f.b]} beat ${names[f.a]} 2–0'));
    });

    test('a match won by a lost connection has no score in the log', () {
      final r = champ(2);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      countdown(r.code, r.toks);
      final f = e.rooms[r.code]!.champ!.finalMatch;
      expect(f.state, 'playing');
      // Only the first player keeps checking in.
      for (var i = 0; i < 15; i++) {
        t += 1;
        pollAll(r.code, [r.toks[0]]);
      }
      final s = st(r.code, r.toks[0]);
      final names = {for (final p in s['players'] as List) p['id']: p['name']};
      expect(f.state, 'done');
      expect(f.winner, r.ids[0]);
      expect(f.score, '');
      expect(
        s['log'],
        contains(
          '${names[r.ids[0]]} beat ${names[r.ids[1]]} '
          '(${names[r.ids[1]]} lost connection)',
        ),
      );
    });

    test('Start now: a match begins once both its players tap it', () {
      final r = champ(4);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      final c = e.rooms[r.code]!.champ!;
      final m = c.at(0, 0)!, other = c.at(0, 1)!;
      final tokOf = {for (var i = 0; i < 4; i++) r.ids[i]: r.toks[i]};
      e.runAction('/api/go', {'code': r.code, 'token': tokOf[m.a]!});
      expect(m.state, 'ready');
      expect(matches(r.code, r.toks[0])[m.id]['go'], [m.a]);
      e.runAction('/api/go', {'code': r.code, 'token': tokOf[m.b]!});
      expect(m.state, 'playing');
      expect(other.state, 'ready'); // the other match keeps its countdown
      expect(
        () => e.runAction('/api/go', {'code': r.code, 'token': tokOf[m.a]!}),
        throwsA(isA<GameError>()),
      );
    });

    test('ending early freezes the bracket until each player goes back', () {
      final r = champ(4);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      countdown(r.code, r.toks);
      final c = e.rooms[r.code]!.champ!;
      final playing = c.matches.where((m) => m.state == 'playing').length;
      expect(
        () => e.runAction('/api/restart', {'code': r.code, 'token': r.toks[1]}),
        throwsA(isA<GameError>()),
      );
      e.runAction('/api/restart', {'code': r.code, 'token': r.toks[0]});
      final s1 = st(r.code, r.toks[1]);
      expect(s1['phase'], 'over');
      expect(s1['champ']['ended'], true);
      expect(s1['match'], isNull);
      expect(s1['back'], false);
      // Nothing moves on, and nothing can be played.
      t += 30;
      pollAll(r.code, r.toks);
      expect(c.matches.where((m) => m.state == 'playing').length, playing);
      for (final path in ['/api/place', '/api/go', '/api/guess']) {
        expect(
          () => e.runAction(path, {
            'code': r.code,
            'token': r.toks[1],
            'cell': 0,
            'guess': 5,
          }),
          throwsA(isA<GameError>()),
        );
      }
      // Back to room clears it.
      e.runAction('/api/restart', {'code': r.code, 'token': r.toks[0]});
      final s0 = st(r.code, r.toks[0]);
      expect(s0['phase'], 'lobby');
      expect(s0['champ']['matches'], isEmpty);
      expect(s0['champ']['ended'], false);
    });

    test('you can only watch someone else\'s live match', () {
      final r = champ(4);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      final c = e.rooms[r.code]!.champ!;
      final tokOf = {for (var i = 0; i < 4; i++) r.ids[i]: r.toks[i]};
      final m = c.at(0, 0)!, other = c.at(0, 1)!;
      Object? watch(Object? id) => e.runAction('/api/watch', {
        'code': r.code,
        'token': tokOf[m.a]!,
        'match': id,
      });
      expect(() => watch(other.id), throwsA(isA<GameError>())); // not live yet
      countdown(r.code, r.toks);
      expect(() => watch(m.id), throwsA(isA<GameError>())); // own match
      expect(() => watch('x'), throwsA(isA<GameError>()));
      expect(() => watch(99), throwsA(isA<GameError>()));
      watch(other.id);
      expect(c.watching[m.a], isNotNull);
      watch(null);
      expect(c.watching[m.a], isNull);
    });

    test('a level match goes to a number-guess tie-break', () {
      final r = champ(2);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      countdown(r.code, r.toks);
      final m = e.rooms[r.code]!.champ!.finalMatch;
      // Force a drawn match.
      m.room!.phase = 'over';
      for (final q in m.room!.players) {
        q.rank = 1;
      }
      pollAll(r.code, r.toks);
      expect(m.state, 'tiebreak');
      final tokOf = {r.ids[0]: r.toks[0], r.ids[1]: r.toks[1]};
      m.secret = 500;
      e.runAction('/api/guess', {
        'code': r.code,
        'token': tokOf[m.a],
        'guess': 400,
      });
      expect(
        () => e.runAction('/api/guess', {
          'code': r.code,
          'token': tokOf[m.a],
          'guess': 450,
        }),
        throwsA(isA<GameError>()),
      );
      expect(m.state, 'tiebreak'); // waits for the other guess
      // Same distance: another round.
      e.runAction('/api/guess', {
        'code': r.code,
        'token': tokOf[m.b],
        'guess': 600,
      });
      expect(m.state, 'tiebreak');
      expect(m.tbRound, 2);
      expect(m.tbLast!['secret'], 500);
      // Only one guesses in time: they win.
      e.runAction('/api/guess', {
        'code': r.code,
        'token': tokOf[m.b],
        'guess': 1,
      });
      t += guessTime + 1;
      final s = pollAll(r.code, r.toks);
      expect(m.winner, m.b);
      expect(m.how, 'tiebreak');
      expect(s['phase'], 'over');
    });

    test('both players lose connection: their next opponent goes through', () {
      final r = champ(4);
      final tokOf = {for (var i = 0; i < 4; i++) r.ids[i]: r.toks[i]};
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      countdown(r.code, r.toks);
      final c = e.rooms[r.code]!.champ!;
      // The semi-final without the host goes silent; the other keeps polling.
      final quiet = [
        c.at(0, 0)!,
        c.at(0, 1)!,
      ].firstWhere((m) => m.a != r.ids[0] && m.b != r.ids[0]);
      final other = identical(quiet, c.at(0, 0)) ? c.at(0, 1)! : c.at(0, 0)!;
      final alive = [tokOf[other.a]!, tokOf[other.b]!];
      for (var i = 0; i < 12; i++) {
        t += 1;
        pollAll(r.code, alive);
      }
      expect(quiet.state, 'done');
      expect(quiet.how, 'dropped');
      expect(quiet.winner, isNull);
      expect(
        st(r.code, alive[0])['log'],
        contains(endsWith('both lost connection')),
      );
      // The other semi-final's winner wins the final by walkover.
      winTtt(
        r.code,
        {
          for (final id in [other.a!, other.b!]) id: tokOf[id]!,
        },
        other.room!,
        other.a!,
      );
      pollAll(r.code, alive);
      expect(c.finalMatch.winner, other.a);
      expect(c.finalMatch.how, 'walkover');
      expect(c.third!.winner, other.b);
      expect(st(r.code, alive[0])['phase'], 'over');
    });

    test('tie-break: a disconnected player loses even if the other never '
        'guesses', () {
      final r = champ(2);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      countdown(r.code, r.toks);
      final m = e.rooms[r.code]!.champ!.finalMatch;
      m.room!.phase = 'over';
      for (final q in m.room!.players) {
        q.rank = 1;
      }
      pollAll(r.code, r.toks);
      expect(m.state, 'tiebreak');
      // Only the first player keeps checking in, and never guesses.
      for (var i = 0; i < 15; i++) {
        t += 1;
        pollAll(r.code, [r.toks[0]]);
      }
      expect(m.state, 'done');
      expect(m.winner, r.ids[0]);
      expect(m.score, '');
      expect(
        st(r.code, r.toks[0])['log'],
        contains(endsWith('lost connection)')),
      );
    });

    test(
      'leaving: mid-match the other wins; a winner who leaves is replaced',
      () {
        final r = champ(4);
        final tokOf = {for (var i = 0; i < 4; i++) r.ids[i]: r.toks[i]};
        e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
        countdown(r.code, r.toks);
        final c = e.rooms[r.code]!.champ!;
        final s1 = c.at(0, 0)!, s2 = c.at(0, 1)!;
        // s1: a player leaves mid-match.
        e.runAction('/api/leave', {'code': r.code, 'token': tokOf[s1.b]});
        expect(s1.state, 'done');
        expect(s1.winner, s1.a);
        expect(s1.how, 'left');
        // s2 finishes, then its winner leaves before the final: the player
        // they beat takes their place (and the 3rd-place slot empties).
        winTtt(r.code, tokOf, s2.room!, s2.a!);
        final f = c.finalMatch;
        expect(f.b, s2.a);
        final loser = s2.b;
        e.runAction('/api/leave', {'code': r.code, 'token': tokOf[s2.a]});
        expect(f.b, loser);
        expect(s2.winner, loser);
        // 3rd place: s1's leaver vs nobody -> nobody wins it.
        expect(c.third!.state, 'done');
        countdown(r.code, r.toks);
        expect(f.state, 'playing');
      },
    );

    test('spectators see a live match and can buzz', () {
      final r = champ(4);
      final tokOf = {for (var i = 0; i < 4; i++) r.ids[i]: r.toks[i]};
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      countdown(r.code, r.toks);
      final c = e.rooms[r.code]!.champ!;
      final s1 = c.at(0, 0)!, s2 = c.at(0, 1)!;
      winTtt(r.code, tokOf, s1.room!, s1.a!);
      // s1's loser watches s2.
      final w = e.runAction('/api/watch', {
        'code': r.code,
        'token': tokOf[s1.b],
        'match': s2.id,
      });
      expect(w['watch']['spectating'], true);
      expect(w['watch']['ttt'], isNotNull);
      final turnBefore = s2.room!.turnSince;
      t += 2;
      pollAll(r.code, r.toks);
      e.runAction('/api/buzz', {'code': r.code, 'token': tokOf[s1.b]});
      expect(s2.room!.turnSince, greaterThan(turnBefore));
      // Moves only work in your own match.
      expect(
        () => e.runAction('/api/place', {
          'code': r.code,
          'token': tokOf[s1.b],
          'cell': 4,
        }),
        throwsA(isA<GameError>()),
      );
    });

    test('host can end it early; back to the lobby with the same game', () {
      final r = champ(3);
      e.runAction('/api/start', {'code': r.code, 'token': r.toks[0]});
      expect(
        () => e.runAction('/api/restart', {'code': r.code, 'token': r.toks[1]}),
        throwsA(isA<GameError>()),
      );
      // First tap ends it (everyone sees it stop), the next goes back.
      final ended = e.runAction('/api/restart', {
        'code': r.code,
        'token': r.toks[0],
      });
      expect(ended['phase'], 'over');
      expect(ended['champ']['ended'], true);
      final s = e.runAction('/api/restart', {
        'code': r.code,
        'token': r.toks[0],
      });
      expect(s['phase'], 'lobby');
      expect(s['champ']['game'], 'tictactoe');
      expect(s['champ']['matches'], isEmpty);
    });

    test('old clients must update before a championship starts', () {
      final c = e.create({'build': 2, 'name': 'Host'});
      final code = c['code'] as String, host = c['token'] as String;
      final old = e.join({'code': code, 'name': 'Old'})['token'];
      e.runAction('/api/accept', {
        'code': code,
        'token': host,
        'id': e.state(code, old)['me'],
      });
      e.runAction('/api/game', {
        'code': code,
        'token': host,
        'game': 'championship',
      });
      e.runAction('/api/champ', {'code': code, 'token': host, 'game': 'bingo'});
      expect(
        () => e.runAction('/api/start', {'code': code, 'token': host}),
        throwsA(
          isA<GameError>().having((x) => x.message, 'm', contains('update')),
        ),
      );
    });
  });
}
