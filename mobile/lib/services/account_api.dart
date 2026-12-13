import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:http/http.dart' as http;

import '../models/account.dart';

/// 회원 API (서버 like-zzix 문서 2.6). 오류는 [AccountException].
class AccountApi {
  AccountApi({
    required this.baseUrl,
    required this.appVersion,
    http.Client? client,
    String? platform,
  }) : _client = client ?? http.Client(),
       _platform = platform ?? (Platform.isIOS ? 'ios' : 'android');

  final String baseUrl;
  final String appVersion;
  final String _platform;
  final http.Client _client;

  static const timeout = Duration(seconds: 15);

  Map<String, String> _headers([String? token]) => {
    'X-App-Platform': _platform,
    'X-App-Version': appVersion,
    'Content-Type': 'application/json',
    if (token != null) 'Authorization': 'Bearer $token',
  };

  Future<Object?> _send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
  }) async {
    final req = http.Request(method, Uri.parse('$baseUrl$path'))
      ..headers.addAll(_headers(token));
    if (body != null) req.body = jsonEncode(body);
    final http.Response res;
    try {
      res = await http.Response.fromStream(
        await _client.send(req).timeout(timeout),
      );
    } on Exception {
      throw AccountException.network;
    }
    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return text.isEmpty ? null : jsonDecode(text);
    }
    try {
      final j = jsonDecode(text) as Map<String, dynamic>;
      throw AccountException(
        j['error'] as String? ?? 'error',
        j['message'] as String? ?? '잠시 후 다시 시도해 주세요.',
      );
    } on FormatException {
      throw AccountException('http_${res.statusCode}', '잠시 후 다시 시도해 주세요.');
    }
  }

  LoginResult _login(Object? j) {
    final m = j! as Map<String, dynamic>;
    return LoginResult(
      token: m['token'] as String,
      me: Me.fromJson(m['me'] as Map<String, dynamic>),
      created: m['created'] as bool? ?? false,
      linked: m['linked'] as bool? ?? false,
    );
  }

  /// 서버에서 켜진 로그인 방법 (소셜 provider 목록, 이메일 가입 가능 여부).
  Future<({Set<LoginMethod> methods})> config() async {
    final j = (await _send('GET', '/v1/auth/config'))! as Map<String, dynamic>;
    return (
      methods: {
        for (final p in (j['providers'] as List? ?? const []))
          ?LoginMethod.byId(p as String),
        if (j['email'] == true) LoginMethod.email,
      },
    );
  }

  Future<LoginResult> social(
    LoginMethod method,
    String token, {
    String? name,
  }) async => _login(
    await _send(
      'POST',
      '/v1/auth/social',
      body: {'provider': method.id, 'token': token, 'name': ?name},
    ),
  );

  Future<void> sendCode(String email) =>
      _send('POST', '/v1/auth/email/code', body: {'email': email});

  Future<EmailStatus> verifyCode(String email, String code) async =>
      EmailStatus.fromJson(
        (await _send(
              'POST',
              '/v1/auth/email/verify',
              body: {'email': email, 'code': code},
            ))!
            as Map<String, dynamic>,
      );

  Future<LoginResult> completeEmail(
    String email,
    String code,
    String password, {
    String? displayName,
  }) async => _login(
    await _send(
      'POST',
      '/v1/auth/email/complete',
      body: {
        'email': email,
        'code': code,
        'password': password,
        'display_name': ?displayName,
      },
    ),
  );

  Future<LoginResult> passwordLogin(String email, String password) async =>
      _login(
        await _send(
          'POST',
          '/v1/auth/email/login',
          body: {'email': email, 'password': password},
        ),
      );

  Future<Me> me(String token) async => Me.fromJson(
    (await _send('GET', '/v1/me', token: token))! as Map<String, dynamic>,
  );

  Future<void> logout(String token) =>
      _send('POST', '/v1/auth/logout', token: token);

  Future<void> deleteAccount(String token) =>
      _send('DELETE', '/v1/me', token: token);

  void close() => _client.close();
}
