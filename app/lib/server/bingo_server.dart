// HTTP front for BingoEngine: same routes, status codes and JSON as server.py.
// Pure dart:io, no Flutter imports.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'engine.dart';

class BingoServer {
  final BingoEngine engine;
  final List<int> indexHtml;
  HttpServer? _http;

  /// [build] is stamped into the web page (its `{{BUILD}}` placeholder), so
  /// browser players report the build of the host they loaded it from.
  BingoServer({
    required List<int> indexHtml,
    int build = 1,
    BingoEngine? engine,
  }) : indexHtml = utf8.encode(
         utf8.decode(indexHtml).replaceFirst('{{BUILD}}', '$build'),
       ),
       engine = engine ?? BingoEngine();

  int? get port => _http?.port;
  bool get running => _http != null;

  Future<void> start(int port) async {
    if (_http != null) return;
    final http = await HttpServer.bind(InternetAddress.anyIPv4, port);
    http.autoCompress = false;
    _http = http;
    http.listen(
      (req) {
        _handle(req).catchError((Object e, StackTrace st) {
          stderr.writeln('bingo: request failed: $e\n$st');
          try {
            req.response.close();
          } catch (_) {}
        });
      },
      // A failed accept (e.g. the network dropping) must not stop the server.
      onError: (Object e) => stderr.writeln('bingo: server socket error: $e'),
    );
  }

  Future<void> stop() async {
    final http = _http;
    _http = null;
    await http?.close(force: true);
  }

  Future<void> _send(
    HttpRequest req,
    int status,
    List<int> body,
    String ctype,
  ) async {
    final res = req.response
      ..statusCode = status
      ..headers.set(HttpHeaders.contentTypeHeader, ctype)
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..contentLength = body.length
      ..add(body);
    await res.close();
  }

  Future<void> _json(HttpRequest req, int status, Object obj) =>
      _send(req, status, utf8.encode(jsonEncode(obj)), 'application/json');

  Future<void> _api(HttpRequest req, Json Function() fn) {
    try {
      return _json(req, 200, fn());
    } on GameError catch (e) {
      return _json(req, e.status, {'error': e.message});
    } catch (e, st) {
      stderr.writeln('bingo: $e\n$st');
      return _json(req, 500, {'error': 'Server error.'});
    }
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    if (req.method == 'GET') {
      if (path == '/' || path == '/index.html') {
        return _send(req, 200, indexHtml, 'text/html; charset=utf-8');
      }
      if (path == '/api/state') {
        final q = req.uri.queryParameters;
        return _api(
          req,
          () => engine.state(q['code'] ?? '', q['token'] ?? '', q['build']),
        );
      }
      return _send(req, 404, utf8.encode('Not found'), 'text/plain');
    }
    if (req.method == 'POST') {
      final declared = req.contentLength;
      if (declared > 10000) return _json(req, 413, {'error': 'Too large.'});
      final bytes = <int>[];
      await for (final chunk in req) {
        bytes.addAll(chunk);
        if (bytes.length > 10000) {
          return _json(req, 413, {'error': 'Too large.'});
        }
      }
      Json data;
      try {
        final decoded = bytes.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(utf8.decode(bytes));
        if (decoded is! Map<String, dynamic>) throw const FormatException();
        data = decoded;
      } on FormatException {
        return _json(req, 400, {'error': 'Bad JSON.'});
      }
      return _api(req, () => engine.runAction(path, data));
    }
    return _send(req, 405, utf8.encode('Method not allowed'), 'text/plain');
  }
}
