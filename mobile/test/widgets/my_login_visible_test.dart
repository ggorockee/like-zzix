import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:likezzix/core/app_theme.dart';
import 'package:likezzix/models/account.dart';
import 'package:likezzix/providers/account_providers.dart';
import 'package:likezzix/providers/api_providers.dart';
import 'package:likezzix/services/account_api.dart';
import 'package:likezzix/services/account_store.dart';
import 'package:likezzix/services/api_client.dart';
import 'package:likezzix/services/social_login.dart';
import 'package:likezzix/services/telemetry_service.dart';
import 'package:likezzix/widgets/account_avatar.dart';
import 'package:likezzix/widgets/my_sheet.dart';

Me _me({String role = 'member', String reason = '', String name = '우현'}) => Me(
  id: 1,
  email: 'a@example.com',
  displayName: name,
  role: role,
  providers: const [LoginMethod.google],
  hasPassword: false,
  adFree: reason.isNotEmpty,
  adFreeReason: reason,
);

LoginResult _result({bool created = false, bool linked = false}) =>
    LoginResult(token: 't', me: _me(), created: created, linked: linked);

class _FakeStore extends AccountStore {
  _FakeStore(this.token);
  String? token;

  @override
  Future<String?> readToken() async => token;
  @override
  Future<void> save(String t, {required bool adFree}) async => token = t;
  @override
  Future<void> saveAdFree(bool adFree) async {}
  @override
  Future<void> clear() async => token = null;
}

class _FakeApi extends AccountApi {
  _FakeApi(this.profile) : super(baseUrl: 'https://x', appVersion: '1.0.0');
  final Me profile;
  AccountException? meError;

  @override
  Future<({Set<LoginMethod> methods})> config() async =>
      (methods: {LoginMethod.email});
  @override
  Future<Me> me(String token) async =>
      meError == null ? profile : throw meError!;
  @override
  Future<LoginResult> passwordLogin(String email, String password) async =>
      LoginResult(token: 't', me: profile, created: false, linked: false);
}

Future<List<String?>> _open(
  WidgetTester tester,
  _FakeApi api,
  String? token,
) async {
  final results = <String?>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        accountApiProvider.overrideWithValue(api),
        accountStoreProvider.overrideWithValue(_FakeStore(token)),
      ],
      child: MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => MyButton(
              me: ref.watch(accountProvider).me,
              onPressed: () async => results.add(await showMySheet(context)),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return results;
}

void main() {
  test('인사말: 로그인·가입·연결', () {
    expect(_result().greeting, '우현님, 반가워요!');
    expect(_result(created: true).greeting, '가입했어요. 우현님, 반가워요!');
    expect(_result(linked: true).greeting, '기존 계정에 연결했어요. 우현님, 반가워요!');
  });

  test('회원 구분: 관리자 이메일 회원도 스태프', () {
    expect(_me().roleLabel, '일반 회원');
    expect(_me(role: 'staff', reason: 'staff').roleLabel, '스태프');
    expect(_me(reason: 'admin').roleLabel, '스태프');
    expect(_me(reason: 'paid').roleLabel, '일반 회원');
  });

  testWidgets('로그인하면 창이 닫히고 인사말을 돌려주며 버튼이 프로필로 바뀐다', (tester) async {
    final results = await _open(tester, _FakeApi(_me()), null);
    expect(find.byIcon(Icons.account_circle_outlined), findsOneWidget);
    expect(find.byKey(MyButton.dotKey), findsNothing);

    await tester.tap(find.byType(MyButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('이메일로 계속하기'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '로그인'));
    await tester.pumpAndSettle();

    expect(find.byType(MySheet), findsNothing);
    expect(results, ['우현님, 반가워요!']);
    expect(find.byKey(MyButton.dotKey), findsOneWidget);
    expect(find.text('우'), findsOneWidget);
  });

  for (final (me, label) in [
    (_me(), '일반 회원'),
    (
      _me(role: 'staff', reason: 'staff', name: '아주 긴 이름을 쓰는 라익찍스 스태프 회원'),
      '스태프',
    ),
  ]) {
    testWidgets('MY에 회원 구분이 보인다: $label (좁은 화면·큰 글씨)', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _open(tester, _FakeApi(me), 'tok');
      await tester.tap(find.byType(MyButton));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('인터넷이 끊겨도 로그인 표시는 유지, 로그인이 만료되면 사라진다', (tester) async {
    final api = _FakeApi(_me());
    await _open(tester, api, 'tok');
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MyButton)),
    );

    api.meError = AccountException.network;
    await container.read(accountProvider.notifier).refresh();
    await tester.pumpAndSettle();
    expect(find.byKey(MyButton.dotKey), findsOneWidget);

    api.meError = const AccountException('unauthorized', '다시 로그인해 주세요.');
    await container.read(accountProvider.notifier).refresh();
    await tester.pumpAndSettle();
    expect(find.byKey(MyButton.dotKey), findsNothing);
  });

  test('앱 서명 미등록은 취소가 아니라 실패로 본다', () {
    GoogleSignInException e(String? d) => GoogleSignInException(
      code: GoogleSignInExceptionCode.canceled,
      description: d,
    );
    expect(SocialLogin.isUserCancel(e('[16] Account reauth failed.')), isFalse);
    expect(
      SocialLogin.isUserCancel(e('activity is cancelled by the user.')),
      isTrue,
    );
    expect(SocialLogin.isUserCancel(e(null)), isTrue);
  });

  for (final (fails, text, event) in [
    (true, 'Google 로그인에 실패했어요', 'login_failed_google'),
    (false, '로그인을 마치지 않았어요', 'login_cancelled'),
  ]) {
    testWidgets('로그인하지 못하면 안내하고 기록한다: $event', (tester) async {
      final telemetry = TelemetryService(
        ApiClient(baseUrl: 'https://x', appVersion: '1.0.0'),
        flushInterval: const Duration(hours: 1),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            accountApiProvider.overrideWithValue(_FakeApi(_me())),
            accountStoreProvider.overrideWithValue(_FakeStore(null)),
            telemetryProvider.overrideWithValue(telemetry),
            loginMethodsProvider.overrideWith(
              (ref) async => {LoginMethod.google},
            ),
            socialSignInProvider.overrideWithValue(
              (m) async => fails ? throw SocialLoginFailure(m, 'x') : null,
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark,
            home: const Scaffold(body: MySheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Google로 계속하기'));
      await tester.pumpAndSettle();
      expect(find.textContaining(text), findsOneWidget);
      expect(telemetry.pending, {(event, null): 1});
      telemetry.dispose();
    });
  }
}
