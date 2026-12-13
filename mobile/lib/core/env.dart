/// `--dart-define-from-file=env/<환경>.json`으로 주입되는 빌드 환경값.
abstract final class Env {
  /// like-zzix API 서버 (예: https://like-zzix.woohalabs.com). 비우면 서버 호출 없음.
  static const apiBaseUrl = String.fromEnvironment('API_BASE_URL');

  static bool get hasApi => apiBaseUrl.isNotEmpty;

  /// Google 로그인: 서버가 ID 토큰을 확인할 웹 클라이언트 ID (Android·iOS 공통 serverClientId).
  static const googleServerClientId = String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
  );

  /// Google 로그인 iOS 클라이언트 ID (Info.plist의 URL 스킴과 짝).
  static const googleIosClientId = String.fromEnvironment(
    'GOOGLE_IOS_CLIENT_ID',
  );

  /// 카카오 네이티브 앱 키 (AndroidManifest·Info.plist의 kakao<키> 스킴과 짝).
  static const kakaoNativeAppKey = String.fromEnvironment(
    'KAKAO_NATIVE_APP_KEY',
  );
}
