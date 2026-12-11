import 'package:flutter_test/flutter_test.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:likezzix/services/install_measurement.dart';

void main() {
  test('동의가 필요 없는 지역에서만 GA4 수집을 켠다', () {
    expect(InstallMeasurement.allowedBy(ConsentStatus.notRequired), isTrue);
    expect(InstallMeasurement.allowedBy(ConsentStatus.obtained), isFalse);
    expect(InstallMeasurement.allowedBy(ConsentStatus.required), isFalse);
    expect(InstallMeasurement.allowedBy(ConsentStatus.unknown), isFalse);
  });
}
