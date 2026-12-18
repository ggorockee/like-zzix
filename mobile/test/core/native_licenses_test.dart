import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:likezzix/core/native_licenses.dart';

void main() {
  test('MediaPipe 라이선스가 라이선스 화면 목록에 들어간다', () async {
    registerNativeLicenses();
    final entries = await LicenseRegistry.licenses.toList();
    final mediaPipe = entries.where((e) => e.packages.contains('MediaPipe'));
    expect(mediaPipe, isNotEmpty);
    final text = mediaPipe.first.paragraphs.map((p) => p.text).join('\n');
    expect(text, contains('Apache License, Version 2.0'));
  });
}
