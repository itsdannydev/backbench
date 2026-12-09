import 'dart:convert';

import 'package:http/http.dart' as http;

import '../app_build.dart';

class ApiError implements Exception {
  final String message;
  final int status; // 0 = couldn't reach the server
  ApiError(this.message, this.status);
  @override
  String toString() => message;
}

/// Talks to any Bingo server (this app's, another phone's, or server.py).
class BingoApi {
  final String base; // e.g. http://192.168.1.5:8000
  final http.Client _client = http.Client();
  BingoApi(this.base);

  /// Every request carries this app's build number (see app_build.dart).
  Future<Map<String, dynamic>> get(String path) => _send(
    () => _client.get(
      Uri.parse('$base$path${path.contains('?') ? '&' : '?'}build=$appBuild'),
    ),
  );

  Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body) =>
      _send(
        () => _client.post(
          Uri.parse('$base$path'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({...body, 'build': appBuild}),
        ),
      );

  Future<Map<String, dynamic>> _send(Future<http.Response> Function() f) async {
    http.Response r;
    try {
      r = await f().timeout(const Duration(seconds: 6));
    } catch (_) {
      throw ApiError("Can't reach the server.", 0);
    }
    Map<String, dynamic> data;
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      data = d is Map<String, dynamic> ? d : {'error': 'Server error'};
    } catch (_) {
      data = {'error': 'Server error'};
    }
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw ApiError(
        (data['error'] ?? 'Error ${r.statusCode}').toString(),
        r.statusCode,
      );
    }
    return data;
  }

  void close() => _client.close();
}
