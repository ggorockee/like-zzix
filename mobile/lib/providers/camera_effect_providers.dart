import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/camera_filter.dart';
import '../services/camera_effect_service.dart';
import '../services/telemetry_service.dart';
import 'ad_providers.dart';
import 'api_providers.dart';

/// 색감 필터 네이티브 채널. 실패는 `filter_failed`로 기록한다.
final cameraEffectProvider = Provider<CameraEffectService>((ref) {
  final service = CameraEffectService(
    onFailure: (stage) {
      debugPrint('[Effect] 실패 기록: $stage');
      ref.read(telemetryProvider)?.record(AppEvent.filterFailed);
    },
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Remote Config 끄기 스위치까지 반영한 필터 사용 여부.
final cameraFilterAvailableProvider = Provider<bool>(
  (ref) =>
      ref.watch(cameraEffectProvider).supported &&
      (ref.watch(appInitProvider).value?.cameraFilterEnabled ?? true),
);

/// 지금 고른 색감 필터. 다음 실행에도 유지한다.
final cameraFilterProvider =
    NotifierProvider<CameraFilterNotifier, CameraFilter>(
      CameraFilterNotifier.new,
    );

class CameraFilterNotifier extends Notifier<CameraFilter> {
  static const _key = 'camera_filter';

  @override
  CameraFilter build() {
    unawaited(_restore());
    return CameraFilter.original;
  }

  Future<void> _restore() async {
    try {
      final saved = CameraFilter.fromId(
        (await SharedPreferences.getInstance()).getString(_key),
      );
      if (!ref.mounted) return;
      // 고르기 전에 사용자가 이미 바꿨으면 그 값을 둔다
      if (state == CameraFilter.original && saved != state) state = saved;
      await _sync();
    } on Object catch (e) {
      debugPrint('[Effect] 저장된 필터 읽기 실패: $e');
    }
  }

  Future<void> select(CameraFilter filter) async {
    if (filter == state) return;
    state = filter;
    ref.read(telemetryProvider)?.record(AppEvent.filterSelected);
    unawaited(
      SharedPreferences.getInstance().then(
        (s) => s.setString(_key, filter.id),
        onError: (Object e) {
          debugPrint('[Effect] 필터 저장 실패: $e');
          return false;
        },
      ),
    );
    await _sync();
  }

  Future<void> _syncing = Future.value();

  /// 네이티브에 지금 값을 보낸다. 빠르게 여러 번 바꿔도 마지막 값이 남도록 순서대로 보낸다.
  Future<void> _sync() => _syncing = _syncing.then((_) async {
    if (!ref.mounted) return;
    try {
      await ref.read(cameraEffectProvider).select(state);
    } on Object catch (e) {
      // 실패해도 다음 전송은 이어지게 한다
      debugPrint('[Effect] 필터 전송 실패: $e');
    }
  });

  /// 카메라를 다시 열 때 등 네이티브 상태를 다시 맞춘다.
  Future<void> resend() => _sync();
}
