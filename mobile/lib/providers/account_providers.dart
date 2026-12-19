import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/env.dart';
import '../models/account.dart';
import '../services/account_api.dart';
import '../services/account_store.dart';
import '../services/social_login.dart';
import '../services/telemetry_service.dart';
import 'ad_providers.dart';
import 'api_providers.dart';

/// 회원 API. 서버 주소가 없는 빌드(테스트 등)에서는 null.
final accountApiProvider = Provider<AccountApi?>((ref) {
  if (!Env.hasApi) return null;
  final version = ref.watch(
    appInitProvider.select((s) => s.value?.currentVersion.toString()),
  );
  final api = AccountApi(baseUrl: Env.apiBaseUrl, appVersion: version ?? '');
  ref.onDispose(api.close);
  return api;
});

/// 소셜 로그인 SDK 호출 (테스트에서 바꿔 끼움).
final socialSignInProvider =
    Provider<Future<SocialToken?> Function(LoginMethod)>(
      (ref) => SocialLogin.signIn,
    );

final accountStoreProvider = Provider<AccountStore>((ref) => AccountStore());

/// 지난 실행에서 저장한 광고 없음 여부 (서버 응답 전 광고 깜빡임 방지).
final cachedAdFreeProvider = FutureProvider<bool>(
  (ref) => AccountStore.cachedAdFree(),
);

/// 로그인 상태.
@immutable
class AccountState {
  const AccountState({this.me, this.loading = false});
  static const signedOut = AccountState();

  final Me? me;

  /// 저장된 로그인을 확인 중
  final bool loading;

  bool get signedIn => me != null;
}

final accountProvider = NotifierProvider<AccountController, AccountState>(
  AccountController.new,
);

class AccountController extends Notifier<AccountState> {
  String? _token;

  AccountApi? get _api => ref.read(accountApiProvider);
  AccountStore get _store => ref.read(accountStoreProvider);

  @override
  AccountState build() {
    unawaited(_restore());
    return const AccountState(loading: true);
  }

  /// 저장된 토큰으로 내 정보를 다시 받는다. 네트워크 오류면 캐시를 유지.
  Future<void> _restore() async {
    final api = _api;
    if (api == null) {
      state = AccountState.signedOut;
      return;
    }
    final token = await _store.readToken();
    if (token == null) {
      state = AccountState.signedOut;
      await _store.saveAdFree(false);
      return;
    }
    _token = token;
    try {
      final me = await api.me(token);
      state = AccountState(me: me);
      await _store.saveAdFree(me.adFree);
    } on AccountException catch (e) {
      if (e.unauthorized) {
        _token = null;
        await _store.clear();
        state = AccountState.signedOut;
        return;
      }
      // 잠깐 끊긴 것이면 로그인 표시를 유지한다
      state = AccountState(me: state.me);
    }
  }

  /// MY 화면을 열 때 등급 변경(스태프 지정 등)을 반영.
  Future<void> refresh() => _restore();

  Future<LoginResult> _apply(LoginResult r) async {
    _token = r.token;
    await _store.save(r.token, adFree: r.me.adFree);
    state = AccountState(me: r.me);
    return r;
  }

  AccountApi _require() =>
      _api ?? (throw const AccountException('no_api', '이 빌드에서는 로그인할 수 없어요.'));

  /// 소셜 로그인. 사용자가 취소하면 null, 휴대폰에서 실패하면 [SocialLoginFailure].
  /// 서버까지 못 간 실패·취소는 서버가 알 수 없으므로 이벤트로 남긴다.
  Future<LoginResult?> socialLogin(LoginMethod method) async {
    final api = _require();
    final SocialToken? t;
    try {
      t = await ref.read(socialSignInProvider)(method);
    } on SocialLoginFailure {
      final event = switch (method) {
        LoginMethod.google => AppEvent.loginFailedGoogle,
        LoginMethod.apple => AppEvent.loginFailedApple,
        LoginMethod.kakao => AppEvent.loginFailedKakao,
        LoginMethod.email => null,
      };
      if (event != null) ref.read(telemetryProvider)?.record(event);
      rethrow;
    }
    if (t == null) {
      ref.read(telemetryProvider)?.record(AppEvent.loginCancelled);
      return null;
    }
    return _apply(await api.social(method, t.token, name: t.name));
  }

  Future<void> sendCode(String email) => _require().sendCode(email);

  Future<EmailStatus> verifyCode(String email, String code) =>
      _require().verifyCode(email, code);

  Future<LoginResult> completeEmail(
    String email,
    String code,
    String password, {
    String? displayName,
  }) async => _apply(
    await _require().completeEmail(
      email,
      code,
      password,
      displayName: displayName,
    ),
  );

  Future<LoginResult> passwordLogin(String email, String password) async =>
      _apply(await _require().passwordLogin(email, password));

  Future<void> logout() async {
    final token = _token;
    _token = null;
    state = AccountState.signedOut;
    await _store.clear();
    await SocialLogin.signOutAll();
    if (token != null) {
      try {
        await _api?.logout(token);
      } on AccountException catch (e) {
        debugPrint('[Account] 서버 로그아웃 실패(무시): $e');
      }
    }
  }

  /// 회원 탈퇴. 실패하면 [AccountException]을 던지고 로그인 상태는 유지.
  Future<void> deleteAccount() async {
    final token = _token;
    if (token == null) return;
    await _require().deleteAccount(token);
    _token = null;
    state = AccountState.signedOut;
    await _store.clear();
    await SocialLogin.signOutAll();
  }
}

/// 광고 없이 쓰는 회원인지 (스태프·관리자, 나중에 유료).
/// 저장된 로그인을 확인하는 동안에는 지난 실행의 값을 쓴다.
final adFreeProvider = Provider<bool>((ref) {
  final account = ref.watch(accountProvider);
  if (account.loading) {
    return ref.watch(cachedAdFreeProvider).value ?? true;
  }
  return account.me?.adFree ?? false;
});
