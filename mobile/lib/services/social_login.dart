import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:kakao_flutter_sdk_user/kakao_flutter_sdk_user.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../core/env.dart';
import '../models/account.dart';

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

  static Future<SocialToken?> signIn(LoginMethod method) => switch (method) {
    LoginMethod.google => _google(),
    LoginMethod.apple => _apple(),
    LoginMethod.kakao => _kakao(),
    LoginMethod.email => throw ArgumentError('email is not social'),
  };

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
      return idToken == null ? null : SocialToken(idToken);
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return null;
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
      if (token == null) return null;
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
