import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';

import '../core/remote_config_keys.dart';
import '../models/ad_flags.dart';
import '../models/app_version.dart';

/// Firebase Remote Config 래퍼.
///
/// 초기화 실패(오프라인, 타임아웃 등)는 앱 실행을 막지 않고 기본값으로 진행.
class RemoteConfigService {
  RemoteConfigService(this._remoteConfig);

  final FirebaseRemoteConfig _remoteConfig;

  Future<void> initialize() async {
    try {
      await _remoteConfig.setConfigSettings(
        RemoteConfigSettings(
          fetchTimeout: const Duration(seconds: 10),
          minimumFetchInterval: kReleaseMode
              ? const Duration(hours: 1)
              : Duration.zero,
        ),
      );
      await _remoteConfig.setDefaults(RemoteConfigKeys.defaults);
      await _remoteConfig.fetchAndActivate();
    } on Exception catch (error, stackTrace) {
      debugPrint('[RemoteConfig] 기본값으로 진행: $error');
      debugPrintStack(stackTrace: stackTrace, maxFrames: 5);
    }
  }

  AdFlags get adFlags => AdFlags(
    showNativeAd: _remoteConfig.getBool(RemoteConfigKeys.showNativeAd),
    showInterstitialAd: _remoteConfig.getBool(
      RemoteConfigKeys.showInterstitialAd,
    ),
    showRewardedAd: _remoteConfig.getBool(RemoteConfigKeys.showRewardedAd),
    interstitialAdInterval: _remoteConfig.getInt(
      RemoteConfigKeys.interstitialAdInterval,
    ),
  );

  /// 현재 플랫폼의 업데이트 정책. Android 스토어 링크가 비어 있으면 [packageName]으로 만든다.
  UpdatePolicy updatePolicy({
    required bool isIOS,
    required String packageName,
  }) {
    String get(String key) => _remoteConfig.getString(key).trim();
    final storeUrl = isIOS
        ? get(RemoteConfigKeys.iosStoreUrl)
        : get(RemoteConfigKeys.androidStoreUrl).isNotEmpty
        ? get(RemoteConfigKeys.androidStoreUrl)
        : 'https://play.google.com/store/apps/details?id=$packageName';
    return UpdatePolicy(
      minVersion: AppVersion.parse(
        get(
          isIOS
              ? RemoteConfigKeys.iosMinVersion
              : RemoteConfigKeys.androidMinVersion,
        ),
      ),
      latestVersion: AppVersion.parse(
        get(
          isIOS
              ? RemoteConfigKeys.iosLatestVersion
              : RemoteConfigKeys.androidLatestVersion,
        ),
      ),
      storeUrl: storeUrl,
      message: get(RemoteConfigKeys.updateMessage),
    );
  }

  String get releaseNoteSource =>
      _remoteConfig.getString(RemoteConfigKeys.releaseNote);

  bool get releaseNoteEnabled =>
      _remoteConfig.getBool(RemoteConfigKeys.releaseNoteEnabled);

  bool get cameraFilterEnabled =>
      _remoteConfig.getBool(RemoteConfigKeys.cameraFilterEnabled);

  bool get cameraBeautyEnabled =>
      _remoteConfig.getBool(RemoteConfigKeys.cameraBeautyEnabled);
}
