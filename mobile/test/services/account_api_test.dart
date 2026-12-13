import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:likezzix/models/account.dart';
import 'package:likezzix/models/ad_flags.dart';
import 'package:likezzix/providers/account_providers.dart';
import 'package:likezzix/providers/ad_providers.dart';
import 'package:likezzix/services/account_api.dart';

const _me = {
  'id': 7,
  'email': 'a@example.com',
  'display_name': '',
  'role': 'staff',
  'providers': ['google', 'naver'],
  'has_password': true,
  'ad_free': true,
  'ad_free_reason': 'staff',
};

void main() {
  test('Me: 모르는 로그인 방법은 무시, 비밀번호가 있으면 이메일 추가', () {
    final me = Me.fromJson(_me);
    expect(me.methods, [LoginMethod.google, LoginMethod.email]);
    expect(me.isStaff, isTrue);
    expect(me.title, 'a');
    expect(me.adFreeLabel, contains('스태프'));
  });

  test('API: 토큰·헤더를 보내고 서버 오류 문구를 그대로 전달', () async {
    late http.Request seen;
    final api = AccountApi(
      baseUrl: 'https://x',
      appVersion: '1.0.1',
      platform: 'android',
      client: MockClient((req) async {
        seen = req;
        if (req.url.path == '/v1/me') {
          return http.Response(jsonEncode(_me), 200);
        }
        return http.Response(
          jsonEncode({
            'error': 'invalid_code',
            'message': '코드가 맞지 않거나 시간이 지났어요.',
          }),
          400,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final me = await api.me('tok');
    expect(me.adFree, isTrue);
    expect(seen.headers['Authorization'], 'Bearer tok');
    expect(seen.headers['X-App-Version'], '1.0.1');

    await expectLater(
      api.verifyCode('a@example.com', '000000'),
      throwsA(
        isA<AccountException>()
            .having((e) => e.code, 'code', 'invalid_code')
            .having((e) => e.message, 'message', contains('코드')),
      ),
    );
  });

  test('광고 없음 회원이면 Remote Config가 켜져 있어도 광고 플래그를 모두 끈다', () {
    const on = AdFlags(
      showNativeAd: true,
      showInterstitialAd: true,
      showRewardedAd: true,
      interstitialAdInterval: 3,
    );
    ProviderContainer make(bool adFree) => ProviderContainer(
      overrides: [
        remoteAdFlagsProvider.overrideWithValue(on),
        adFreeProvider.overrideWithValue(adFree),
      ],
    );
    final free = make(true);
    addTearDown(free.dispose);
    expect(free.read(adFlagsProvider), AdFlags.defaults);
    final member = make(false);
    addTearDown(member.dispose);
    expect(member.read(adFlagsProvider), on);
  });
}
