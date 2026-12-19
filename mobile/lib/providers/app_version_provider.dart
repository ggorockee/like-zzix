import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// 설치된 앱 버전(예: 1.2.2). Firebase 초기화를 기다리지 않아 스플래시에서 바로 쓸 수 있다.
final appVersionProvider = FutureProvider<String>(
  (ref) async => (await PackageInfo.fromPlatform()).version,
);
