import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:kakao_flutter_sdk_user/kakao_flutter_sdk_user.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../core/env.dart';
import '../models/account.dart';

/// 서버에 가기 전에 휴대폰의 로그인 SDK에서 실패함 (앱 서명 지문 미등록 등).
class SocialLoginFailure implements Exception {
  const SocialLoginFailure(this.method, this.cause);

  final LoginMethod method;
  final Object cause;

  /// 화면에 그대로 보여 줄 안내.
  String get message =>
      '${method.label} 로그인에 실패했어요. 잠시 후 다시 시도하거나 다른 방법으로 로그인해 주세요.';

  @override
  String toString() => 'SocialLoginFailure(${method.id}): $cause';
}

/// 소셜 로그인 SDK에서 서버로 보낼 토큰을 받는다. 사용자가 취소하면 null.
class SocialToken {
  const SocialToken(this.token, {this.name});
  final String token;

  /// Apple은 이름을 처음 로그인 때만 준다 → 서버에 함께 보냄.
  final String? name;
}

abstract final class SocialLogin {
  static bool _googleReady = false;
  static bool _kakaoReady = false;

  /// 이 빌드에서 쓸 수 있는 소셜 로그인 (키가 설정되고 플랫폼이 지원하는 것만).
  static Set<LoginMethod> get available => {
    if (Env.googleServerClientId.isNotEmpty &&
        (!Platform.isIOS || Env.googleIosClientId.isNotEmpty))
      LoginMethod.google,
    if (Platform.isIOS) LoginMethod.apple,
    if (Env.kakaoNativeAppKey.isNotEmpty) LoginMethod.kakao,
  };

  /// 취소하면 null, 실패하면 [SocialLoginFailure].
  static Future<SocialToken?> signIn(LoginMethod method) async {
    try {
      return await switch (method) {
        LoginMethod.google => _google(),
        LoginMethod.apple => _apple(),
        LoginMethod.kakao => _kakao(),
        LoginMethod.email => throw ArgumentError('email is not social'),
      };
    } on Object catch (e) {
      throw SocialLoginFailure(method, e);
    }
  }

  /// Android는 앱 서명 지문이 Google에 등록돼 있지 않아도 '취소'로 알려 준다
  /// ("[16] Account reauth failed."). 2026-12-19에 이 때문에 안내도 기록도 없이 실패했다.
  @visibleForTesting
  static bool isUserCancel(GoogleSignInException e) =>
      e.code == GoogleSignInExceptionCode.canceled &&
      !(e.description ?? '').toLowerCase().contains('reauth failed');

  /// 로그아웃·탈퇴 때 SDK 쪽 로그인도 끊어 다음에 계정을 다시 고를 수 있게 한다.
  static Future<void> signOutAll() async {
    try {
      if (_googleReady) await GoogleSignIn.instance.signOut();
    } on Object catch (e) {
      debugPrint('[Social] Google 로그아웃 실패: $e');
    }
    try {
      if (_kakaoReady) await UserApi.instance.logout();
    } on Object catch (e) {
      debugPrint('[Social] 카카오 로그아웃 실패: $e');
    }
  }

  static Future<SocialToken?> _google() async {
    final g = GoogleSignIn.instance;
    if (!_googleReady) {
      await g.initialize(
        clientId: Platform.isIOS ? Env.googleIosClientId : null,
        serverClientId: Env.googleServerClientId,
      );
      _googleReady = true;
    }
    try {
      final account = await g.authenticate();
      final idToken = account.authentication.idToken;
      if (idToken == null) throw StateError('Google ID 토큰이 없음');
      return SocialToken(idToken);
    } on GoogleSignInException catch (e) {
      if (isUserCancel(e)) return null;
      rethrow;
    }
  }

  static Future<SocialToken?> _apple() async {
    try {
      final c = await SignInWithApple.getAppleIDCredential(
        scopes: [
          AppleIDAuthorizationScopes.email,
          AppleIDAuthorizationScopes.fullName,
        ],
      );
      final token = c.identityToken;
      if (token == null) throw StateError('Apple ID 토큰이 없음');
      final name = [c.familyName, c.givenName].whereType<String>().join();
      return SocialToken(token, name: name.isEmpty ? null : name);
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code == AuthorizationErrorCode.canceled) return null;
      rethrow;
    }
  }

  static Future<SocialToken?> _kakao() async {
    if (!_kakaoReady) {
      KakaoSdk.init(nativeAppKey: Env.kakaoNativeAppKey);
      _kakaoReady = true;
    }
    try {
      // 카카오톡이 있으면 앱으로, 없거나 실패하면 카카오 계정(웹)으로
      OAuthToken token;
      if (await isKakaoTalkInstalled()) {
        try {
          token = await UserApi.instance.loginWithKakaoTalk();
        } on PlatformException catch (e) {
          if (e.code == 'CANCELED') return null;
          token = await UserApi.instance.loginWithKakaoAccount();
        }
      } else {
        token = await UserApi.instance.loginWithKakaoAccount();
      }
      return SocialToken(token.accessToken);
    } on PlatformException catch (e) {
      if (e.code == 'CANCELED') return null;
      rethrow;
    } on KakaoAuthException catch (e) {
      if (e.error == AuthErrorCause.accessDenied) return null;
      rethrow;
    }
  }
}
