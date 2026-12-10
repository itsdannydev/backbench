import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../host/android_bridge.dart';
import '../ui/theme.dart' show toast;
import 'api.dart';
import 'models.dart';

class Session {
  final String base, code, token;
  final bool hosted; // true if the room lives on this device's own server
  const Session(this.base, this.code, this.token, this.hosted);

  Map<String, dynamic> toJson() => {
    'base': base,
    'code': code,
    'token': token,
    'hosted': hosted,
  };
  static Session? fromJson(Object? j) {
    if (j is! Map) return null;
    final base = j['base'], code = j['code'], token = j['token'];
    if (base is! String || code is! String || token is! String) return null;
    return Session(base, code, token, j['hosted'] == true);
  }
}

enum Conn { none, on, bad }

/// The in-room client: mirrors the JS in index.html (polling every second,
/// session kept across restarts, two-tap number calling).
class RoomController extends ChangeNotifier {
  final SharedPreferences prefs;
  RoomController(this.prefs);

  Session? session;
  BingoApi? _api;
  GameState? state;
  Conn conn = Conn.none;
  int? selected;
  int? selectedCell; // tic-tac-toe cell picked but not placed yet
  bool overDismissed = false;

  /// The last finished game, as I saw it. Kept on screen until I tap "Back
  /// to room", even if others already went back (the server is in the lobby).
  GameState? results;

  /// What the room screen shows: my frozen results while I haven't gone back,
  /// otherwise the live state.
  GameState? get shown {
    final st = state, r = results;
    if (st == null || r == null || st.isWaiting) return st;
    final frozen = switch (st.phase) {
      'lobby' => !st.back,
      'starting' => !st.back || st.startFrom == 'over',
      _ => false,
    };
    return frozen ? r : st;
  }

  int buzzed = 0; // incremented each time someone buzzes me
  DateTime _lastBuzzSent = DateTime(0);
  bool busy = false;
  Timer? _timer;
  bool _inFlight = false;

  // ------------------------------------------------------------- prefs
  String get savedName => prefs.getString('bingo-name') ?? '';
  set savedName(String v) => prefs.setString('bingo-name', v);
  String get lastAddress => prefs.getString('bingo-last-addr') ?? '';
  set lastAddress(String v) => prefs.setString('bingo-last-addr', v);

  Session? loadSession() {
    try {
      return Session.fromJson(
        jsonDecode(prefs.getString('bingo-session') ?? 'null'),
      );
    } catch (_) {
      return null;
    }
  }

  void _saveSession(Session? s) => s == null
      ? prefs.remove('bingo-session')
      : prefs.setString('bingo-session', jsonEncode(s.toJson()));

  // ------------------------------------------------------------- lifecycle
  void resume(Session s) {
    _setSession(s);
    _startPolling();
  }

  void _setSession(Session s) {
    _api?.close();
    session = s;
    _api = BingoApi(s.base);
    _saveSession(s);
  }

  /// Create or join a room. Returns true on success.
  Future<bool> enter(
    String base,
    String path,
    Map<String, dynamic> body, {
    bool hosted = false,
  }) async {
    if (busy) return false;
    busy = true;
    notifyListeners();
    final api = BingoApi(base);
    try {
      final r = await api.post(path, body);
      api.close();
      _setSession(Session(base, '${r['code']}', '${r['token']}', hosted));
      _startPolling();
      return true;
    } on ApiError catch (e) {
      api.close();
      toast(e.message);
      return false;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  void _startPolling() {
    _timer?.cancel();
    poll();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => poll());
    notifyListeners();
  }

  Future<void> poll() async {
    final s = session, api = _api;
    if (s == null || api == null || _inFlight) return;
    _inFlight = true;
    try {
      final j = await api.get(
        '/api/state?code=${Uri.encodeQueryComponent(s.code)}'
        '&token=${Uri.encodeQueryComponent(s.token)}',
      );
      if (session != s) return;
      conn = Conn.on;
      _render(GameState.fromJson(j));
    } on ApiError catch (e) {
      if (session != s) return;
      if (e.status == 404 || e.status == 403) {
        toast(e.message);
        leaveLocal();
      } else if (conn != Conn.bad) {
        conn = Conn.bad;
        notifyListeners();
      }
    } catch (_) {
      // Unexpected payload; treat as a connection hiccup.
      if (session == s && conn != Conn.bad) {
        conn = Conn.bad;
        notifyListeners();
      }
    } finally {
      _inFlight = false;
    }
  }

  /// Feed a state as if it came from the server (tests only).
  @visibleForTesting
  void debugApply(GameState st) => _render(st);

  /// The game being played right now: my championship match if I'm in one,
  /// otherwise the room's own game.
  GameState? get play => state?.match ?? state;

  void _render(GameState st) {
    final prev = state;
    state = st;
    if (st.phase == 'over') results = st;
    if (st.phase == 'playing') results = null;
    if (st.phase == 'playing' && prev != null && prev.phase != 'playing') {
      overDismissed = false;
    }
    // Lost my saved results (e.g. reopened the app): just go back.
    if (st.phase == 'lobby' && !st.back && results == null) {
      Future.microtask(() => act('/api/restart'));
    }
    if (st.phase == 'lobby' && st.back) {
      selected = null;
      selectedCell = null;
      overDismissed = false;
      results = null;
    }
    final g = st.match ?? st, pg = prev?.match ?? prev;
    if (selected != null && (g.called.contains(selected) || !g.myTurn)) {
      selected = null;
    }
    final cells = g.ttt?.cells;
    final cell = selectedCell;
    if (cell != null &&
        (!g.myTurn ||
            cells == null ||
            cell >= cells.length ||
            cells[cell] != null)) {
      selectedCell = null;
    }
    final wasMyTurn = pg != null && pg.phase == 'playing' && pg.turn == g.me;
    if (g.myTurn && !wasMyTurn) HapticFeedback.heavyImpact();
    _champNews(prev?.champ, st);
    if (prev != null && prev.isWaiting && !st.isWaiting) toast("You're in!");
    if (prev != null && st.buzz > prev.buzz) {
      buzzed += 1; // lets the screen shake
      AndroidBridge.vibrate();
      toast(
        "👩‍🏫 Teacher's coming! ${st.buzzFrom ?? 'Someone'} says hurry up "
        'and pick.',
      );
    }
    // Tell the host when someone new asks to join.
    if (st.isHost &&
        prev != null &&
        !prev.isWaiting &&
        st.waiting.length > prev.waiting.length) {
      HapticFeedback.mediumImpact();
    }
    notifyListeners();
  }

  /// POST an in-room action. Returns true on success.
  Future<bool> act(String path, [Map<String, dynamic> extra = const {}]) async {
    final s = session, api = _api;
    if (s == null || api == null) return false;
    try {
      final j = await api.post(path, {
        'code': s.code,
        'token': s.token,
        ...extra,
      });
      if (session != s) return false;
      if (j['gone'] == true) {
        leaveLocal();
      } else {
        conn = Conn.on;
        _render(GameState.fromJson(j));
      }
      return true;
    } on ApiError catch (e) {
      toast(e.message);
      return false;
    }
  }

  // ------------------------------------------------------------- game actions
  void tapCell(int num) {
    final st = play;
    if (st == null || st.phase != 'playing') return;
    if (st.called.contains(num)) return;
    if (!st.myTurn) {
      toast('Wait for your turn');
      return;
    }
    if (selected == num) {
      callSelected(); // second tap = call
      return;
    }
    selected = num;
    notifyListeners();
  }

  Future<void> callSelected() async {
    final n = selected;
    if (n == null) return;
    selected = null;
    notifyListeners();
    await act('/api/call', {'num': n});
  }

  /// Tic-tac-toe: first tap picks a cell, second tap (or Place) plays it.
  void tapTttCell(int cell) {
    final st = play;
    final cells = st?.ttt?.cells;
    if (st == null || st.phase != 'playing' || cells == null) return;
    if (cells[cell] != null) return;
    if (st.ttt!.pause) return;
    if (!st.myTurn) {
      toast('Wait for your turn');
      return;
    }
    if (selectedCell == cell) {
      placeSelected();
      return;
    }
    selectedCell = cell;
    notifyListeners();
  }

  Future<void> placeSelected() async {
    final c = selectedCell;
    if (c == null) return;
    selectedCell = null;
    notifyListeners();
    await act('/api/place', {'cell': c});
  }

  /// "Teacher's coming!": buzz the player whose turn it is.
  Future<void> buzzCurrent() async {
    if (DateTime.now().difference(_lastBuzzSent).inSeconds < 3) {
      toast('Easy! Wait a moment before buzzing again.');
      return;
    }
    _lastBuzzSent = DateTime.now();
    if (await act('/api/buzz')) toast("👩‍🏫 Buzzed! Teacher's coming…");
  }

  /// Championship: tell me when my match is decided or a new one is coming.
  void _champNews(ChampView? before, GameState st) {
    final c = st.champ;
    if (before == null || c == null || !c.running) return;
    if (c.ended && !before.ended) {
      toast('The host ended the championship.');
      return;
    }
    final prevMine = before.mine;
    if (prevMine != null && c.mine != prevMine) {
      final m = c.matches.where((x) => x.id == prevMine).firstOrNull;
      if (m != null && m.state == 'done') {
        final won = m.winner == st.me;
        final other = st.players
            .where((p) => p.id == m.opponentOf(st.me))
            .firstOrNull
            ?.name;
        final tb = m.how == 'tiebreak' ? ' on the tie-break' : '';
        toast(
          m.how == 'dropped'
              ? 'You both lost connection - you\'re out.'
              : won
              ? (other == null
                    ? 'You go through!'
                    : m.how == 'left' || m.how == 'walkover'
                    ? '$other is out - you go through!'
                    : 'You beat $other${m.score.isEmpty ? '' : ' ${m.winnerScore}'}$tb!')
              : '${other ?? 'Your opponent'} won this one$tb.',
        );
        if (won) HapticFeedback.mediumImpact();
      }
    }
    final mine = c.myMatch;
    if (mine != null &&
        mine.state == 'ready' &&
        before.matches.where((x) => x.id == mine.id).firstOrNull?.state !=
            'ready') {
      HapticFeedback.heavyImpact(); // your next match is about to start
    }
  }

  void dismissResults() {
    overDismissed = true;
    notifyListeners();
  }

  void showResults() {
    overDismissed = false;
    notifyListeners();
  }

  Future<void> leave() async {
    await act('/api/leave');
    leaveLocal();
  }

  void leaveLocal() {
    _timer?.cancel();
    _timer = null;
    _api?.close();
    _api = null;
    session = null;
    state = null;
    results = null;
    selected = null;
    selectedCell = null;
    overDismissed = false;
    conn = Conn.none;
    _saveSession(null);
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _api?.close();
    super.dispose();
  }
}
