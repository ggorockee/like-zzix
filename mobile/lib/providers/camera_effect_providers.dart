import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/beauty.dart';
import '../services/camera_effect_service.dart';
import '../services/telemetry_service.dart';
import 'ad_providers.dart';
import 'api_providers.dart';

/// 뷰티·색감 필터 네이티브 채널. 실패는 `filter_failed`로 기록한다.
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

/// Remote Config 끄기 스위치까지 반영한 GL 미리보기(카메라 효과) 사용 여부.
final cameraFilterAvailableProvider = Provider<bool>(
  (ref) =>
      ref.watch(cameraEffectProvider).supported &&
      (ref.watch(appInitProvider).value?.cameraFilterEnabled ?? true),
);

/// Remote Config 끄기 스위치까지 반영한 뷰티 사용 여부.
/// 미리보기 렌더러를 쓰므로 렌더러 스위치(`camera_filter_enabled`)가 꺼지면 함께 꺼진다.
final beautyAvailableProvider = Provider<bool>(
  (ref) =>
      ref.watch(cameraFilterAvailableProvider) &&
      (ref.watch(appInitProvider).value?.cameraBeautyEnabled ?? true),
);

/// 지금 고른 뷰티 세기 0~1. 처음에는 0.5, 다음 실행에도 유지한다.
final beautyProvider = NotifierProvider<BeautyNotifier, double>(
  BeautyNotifier.new,
);

class BeautyNotifier extends Notifier<double> {
  static const _key = 'beauty_strength';

  bool _chosen = false;

  @override
  double build() {
    unawaited(_restore());
    return Beauty.initial;
  }

  /// 끄기 스위치까지 반영해 사진·미리보기에 실제로 쓸 세기
  double get effective => ref.read(beautyAvailableProvider) ? state : 0;

  Future<void> _restore() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getDouble(_key);
      if (!ref.mounted) return;
      // 읽는 동안 사용자가 이미 움직였으면 그 값을 둔다
      if (!_chosen && saved != null) state = Beauty.clamp(saved);
      await resend();
    } on Object catch (e) {
      debugPrint('[Effect] 저장된 뷰티 읽기 실패: $e');
    }
  }

  /// 슬라이더를 움직이는 중: 미리보기에만 바로 반영한다.
  void preview(double value) {
    _chosen = true;
    final next = Beauty.clamp(value);
    if (next == state) return;
    state = next;
    unawaited(resend());
  }

  /// 슬라이더에서 손을 뗐다: 저장하고 한 번 기록한다.
  Future<void> commit(double value) async {
    preview(value);
    ref.read(telemetryProvider)?.record(AppEvent.beautySelected);
    try {
      await (await SharedPreferences.getInstance()).setDouble(_key, state);
    } on Object catch (e) {
      debugPrint('[Effect] 뷰티 저장 실패: $e');
    }
  }

  bool _sending = false;
  bool _again = false;

  /// 네이티브에 지금 값을 보낸다. 카메라를 다시 열 때도 부른다.
  /// 보내는 중에 값이 또 바뀌면 끝난 뒤 마지막 값만 한 번 더 보낸다 (슬라이더가 빨리 움직여도 쌓이지 않게).
  Future<void> resend() async {
    if (_sending) {
      _again = true;
      return;
    }
    _sending = true;
    try {
      do {
        _again = false;
        if (!ref.mounted) return;
        try {
          await ref.read(cameraEffectProvider).setBeauty(effective);
        } on Object catch (e) {
          debugPrint('[Effect] 뷰티 전송 실패: $e');
        }
      } while (_again);
    } finally {
      _sending = false;
    }
  }
}
