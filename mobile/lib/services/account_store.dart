import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 로그인 토큰(보안 저장소)과 광고 없음 여부 캐시(다음 실행 때 서버 응답 전에도 광고를 띄우지 않으려고).
class AccountStore {
  AccountStore({FlutterSecureStorage? secure})
    : _secure = secure ?? const FlutterSecureStorage();

  final FlutterSecureStorage _secure;

  static const _tokenKey = 'account_token';
  static const adFreeKey = 'account_ad_free';

  Future<String?> readToken() async {
    try {
      return await _secure.read(key: _tokenKey);
    } on Object catch (e) {
      debugPrint('[Account] 토큰 읽기 실패: $e');
      return null;
    }
  }

  Future<void> save(String token, {required bool adFree}) async {
    await _secure.write(key: _tokenKey, value: token);
    await saveAdFree(adFree);
  }

  Future<void> saveAdFree(bool adFree) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(adFreeKey, adFree);
    } on Object catch (e) {
      debugPrint('[Account] 광고 없음 저장 실패: $e');
    }
  }

  static Future<bool> cachedAdFree() async {
    try {
      return (await SharedPreferences.getInstance()).getBool(adFreeKey) ??
          false;
    } on Object {
      return false;
    }
  }

  Future<void> clear() async {
    try {
      await _secure.delete(key: _tokenKey);
    } on Object catch (e) {
      debugPrint('[Account] 토큰 삭제 실패: $e');
    }
    await saveAdFree(false);
  }
}
