import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

const origin = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'https://star-power-salem-app-1e7559.netlify.app',
);
const device = MethodChannel('star_power_salem/device');

typedef JsonRow = Map<String, dynamic>;

class PortalError implements Exception {
  const PortalError(this.message);
  final String message;
}

String describeError(Object error) => switch (error) {
  PortalError(:final message) => message,
  PlatformException(:final message) => message ?? 'Android could not complete this action.',
  _ => 'Could not reach the service. Check your connection and try again.',
};

class Session {
  const Session({required this.token, required this.role, required this.name,
    this.refreshToken = '', this.expiresAt = 0, this.userId = ''});

  factory Session.from(JsonRow value) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return Session(
      token: value['token'] as String,
      role: value['role'] as String,
      name: value['name'] as String,
      refreshToken: value['refreshToken'] as String? ?? '',
      expiresAt: value['expiresAt'] is num ? (value['expiresAt'] as num).toInt()
          : now + ((value['expiresIn'] as num?)?.toInt() ?? 3600),
      userId: value['userId'] as String? ?? '',
    );
  }

  final String token;
  final String role;
  final String name;
  final String refreshToken;
  final int expiresAt;
  final String userId;
  bool get isAdmin => role == 'admin';

  Future<void> bind() async {
    await device.invokeMethod('session', {'origin': origin, 'token': token, 'role': role});
    await device.invokeMethod('sessionMetadata', {
      'name': name, 'refreshToken': refreshToken, 'expiresAt': expiresAt,
    });
  }
}

class PortalApi {
  PortalApi({Session? session, this.onExpired}) : _session = session;

  Session? _session;
  Session? get session => _session;
  final void Function()? onExpired;
  final http.Client _client = http.Client();
  Future<void>? _refreshing;

  void close() => _client.close();

  Future<dynamic> send(String path, {
    String method = 'GET', JsonRow? payload, Map<String, String>? query, Uint8List? file,
  }) async {
    if (path != 'session/refresh') await _refreshIfNeeded();
    final base = Uri.parse(origin);
    if (base.scheme != 'https' || base.host.isEmpty || base.userInfo.isNotEmpty ||
        base.hasQuery || base.hasFragment || (base.path.isNotEmpty && base.path != '/')) {
      throw const PortalError('This installation has an invalid backend address.');
    }
    final request = http.Request(method, base.replace(path: '/api/$path', queryParameters: query))
      ..followRedirects = false;
    if (_session != null) request.headers['Authorization'] = 'Bearer ${_session!.token}';
    if (file != null) {
      request.headers['Content-Type'] = 'application/octet-stream';
      request.bodyBytes = file;
    } else if (payload != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(payload);
    }
    final response = await _client.send(request).then(http.Response.fromStream)
        .timeout(const Duration(seconds: 30));
    dynamic data;
    try { data = jsonDecode(utf8.decode(response.bodyBytes)); } on FormatException { data = null; }
    if (response.statusCode == 401 && _session?.isAdmin == true &&
        path != 'session' && path != 'session/refresh') {
      await _refresh();
      return send(path, method: method, payload: payload, query: query, file: file);
    }
    if ([401, 403].contains(response.statusCode) && _session != null && path != 'session') onExpired?.call();
    if (response.statusCode < 200 || response.statusCode >= 300 || data == null) {
      throw PortalError(data is JsonRow && data['error'] is String
          ? data['error'] as String : 'The service is temporarily unavailable.');
    }
    return data;
  }

  Future<void> _refreshIfNeeded() async {
    final current = _session;
    if (current != null &&
        current.expiresAt <= DateTime.now().millisecondsSinceEpoch ~/ 1000 + 90) {
      await _refresh();
    }
  }

  Future<void> _refresh() async {
    if (_refreshing != null) return _refreshing!;
    final current = _session;
    if (current == null || (current.isAdmin && current.refreshToken.isEmpty)) {
      onExpired?.call();
      throw const PortalError('Your session expired. Sign in again.');
    }
    final future = () async {
      try {
        final headers = <String, String>{'Content-Type': 'application/json'};
        if (!current.isAdmin) headers['Authorization'] = 'Bearer ${current.token}';
        final response = await _client.post(Uri.parse('$origin/api/session/refresh'),
          headers: headers,
          body: jsonEncode(current.isAdmin ? {'refreshToken': current.refreshToken} : {}))
          .timeout(const Duration(seconds: 20));
        final decoded = jsonDecode(response.body);
        if (response.statusCode != 200 || decoded is! Map<String, dynamic>) {
          throw const PortalError('Your session expired. Sign in again.');
        }
        final next = Session.from(decoded);
        _session = next;
        await next.bind();
      } catch (_) {
        onExpired?.call();
        rethrow;
      }
    }();
    _refreshing = future;
    try { await future; } finally { _refreshing = null; }
  }
}

List<JsonRow> records(dynamic value) => (value as List).cast<JsonRow>();
