import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

/// Google Ads 설치 전환(first_open)을 위한 Firebase Analytics(GA4) 측정.
///
/// Info.plist·AndroidManifest.xml에서 수집을 꺼 두고, UMP가 "동의 불필요"
/// (EEA·영국·스위스 밖)라고 할 때만 켠다. "obtained"는 거부한 사용자도 포함하는데,
/// 거부를 Analytics에 전달하는 AdMob 동의 모드를 쓰지 않으므로 그 지역은 끈 채로 둔다.
/// (돌려받엔 InstallMeasurement와 같은 기준)
class InstallMeasurement {
  static bool allowedBy(ConsentStatus status) =>
      status == ConsentStatus.notRequired;

  /// UMP 동의 확인 뒤에 호출한다. 예외를 던지지 않는다.
  static Future<void> startIfAllowed() async {
    try {
      if (Firebase.apps.isEmpty) return;
      final allowed = allowedBy(
        await ConsentInformation.instance.getConsentStatus(),
      );
      // 동의 지역으로 옮긴 사용자는 다시 끈다.
      await FirebaseAnalytics.instance.setAnalyticsCollectionEnabled(allowed);
    } on Object catch (e) {
      debugPrint('[InstallMeasurement] 시작 안 함: $e');
    }
  }
}
