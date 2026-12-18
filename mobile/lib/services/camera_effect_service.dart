import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/camera_filter.dart';
import 'photo_cropper.dart';

/// 저장할 사진 경로와 필터가 실제로 적용됐는지.
typedef FinishedPhoto = ({String path, bool filtered});

/// 카메라 색감 필터 (네이티브 채널 `likezzix/camera_effect`).
///
/// - Android: 수정 사본 camera_android_camerax 의 GL 렌더러 (`LikeZzix*.java`)
/// - iOS: 수정 사본 camera_avfoundation 의 Core Image (`LikeZzixEffect.swift`)
///
/// 미리보기는 네이티브가 그리므로 Flutter 위젯(구도 가이드 등)은 그대로다.
/// 얼굴 인식 등 분석용 프레임에는 필터가 들어가지 않는다.
class CameraEffectService {
  CameraEffectService({
    MethodChannel? channel,
    AssetBundle? bundle,
    bool? supported,
    this.onFailure,
  }) : _channel = channel ?? const MethodChannel(channelName),
       _bundle = bundle ?? rootBundle,
       supported = supported ?? (Platform.isAndroid || Platform.isIOS) {
    if (this.supported) _channel.setMethodCallHandler(_onNativeCall);
  }

  static const channelName = 'likezzix/camera_effect';

  final MethodChannel _channel;
  final AssetBundle _bundle;

  /// 이 플랫폼에 네이티브 구현이 있는지
  final bool supported;

  /// 필터 처리가 실패했을 때 (미리보기 준비·그리기, 사진). 지표 기록용.
  final void Function(String stage)? onFailure;

  bool _enabled = true;

  /// 끄기 스위치(Remote Config)까지 반영한 사용 가능 여부
  bool get enabled => supported && _enabled;

  /// 이미 네이티브에 LUT 바이트를 보낸 필터
  final Set<String> _sent = {};

  /// 끄기 스위치. Android 는 카메라를 열기 전에 불러야 미리보기 연결 방식에 반영된다.
  Future<void> setEnabled(bool value) async {
    _enabled = value;
    if (!supported) return;
    await _invoke('setEnabled', value);
  }

  /// 미리보기 필터를 바꾼다. 실패하면 false.
  Future<bool> select(CameraFilter filter) async {
    if (!supported) return false;
    final asset = filter.lutAsset;
    Uint8List? bytes;
    if (asset != null && !_sent.contains(filter.id)) {
      bytes = (await _bundle.load(asset)).buffer.asUint8List();
    }
    final ok = await _invoke('setFilter', {'id': filter.id, 'lut': bytes});
    if (ok && asset != null) _sent.add(filter.id);
    return ok;
  }

  /// 찍은 사진을 뷰파인더 비율([ratio])로 자르고, 필터가 있으면 미리보기와 같은 색감을 입힌다.
  /// 필터 처리에 실패하면 필터 없이 자르기만 한다 (사진은 항상 저장되게).
  Future<FinishedPhoto> finishPhoto(
    String path,
    double ratio,
    CameraFilter filter,
  ) async {
    if (enabled && !filter.isOriginal && _sent.contains(filter.id)) {
      try {
        final out = await _channel.invokeMethod<String>('applyToPhoto', {
          'path': path,
          'ratio': ratio,
          'id': filter.id,
        });
        if (out != null) return (path: out, filtered: true);
      } on PlatformException catch (e) {
        debugPrint('[Effect] 사진 필터 실패, 원본 색으로 저장: ${e.code} ${e.message}');
      }
      onFailure?.call('photo');
    }
    return (path: await PhotoCropper.crop(path, ratio), filtered: false);
  }

  Future<bool> _invoke(String method, Object? args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
      return true;
    } on PlatformException catch (e) {
      debugPrint('[Effect] $method 실패: ${e.code} ${e.message}');
      onFailure?.call(method);
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    if (call.method == 'failed') {
      final args = call.arguments;
      final stage = args is Map ? '${args['stage']}' : 'native';
      debugPrint('[Effect] 네이티브 실패 $stage: $args');
      onFailure?.call(stage);
    }
    return null;
  }

  void dispose() {
    if (supported) _channel.setMethodCallHandler(null);
  }
}
